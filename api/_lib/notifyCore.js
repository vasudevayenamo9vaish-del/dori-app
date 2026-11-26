// Shared logic for the chat push-notification endpoint.
// Used by api/notify.js (Vercel) and server.cjs (local dev server).
// Vercel does not expose files under a folder starting with "_" as routes.
//
// Contract:
//   POST, header `Authorization: Bearer <Supabase access token>`,
//   JSON body { match_id, text }. Any other body fields are ignored.
//
// Checks, in order:
//   1. a bearer token is present (no network call before this passes),
//   2. the body has a match_id and a non-empty string text,
//   3. Supabase Auth confirms the token belongs to a signed-in user,
//   4. that user is a party to the match and the match is accepted.
// Title, body and recipient are built here on the server, never taken from the request.
//
// This module does not import firebase-admin: each caller passes its own
// `sendPush(message)` so the Firebase app is initialised only by its owner.

import process from 'node:process';
import { createClient } from '@supabase/supabase-js';

// Same public project values as src/lib/supabase.js, so the server talks to the
// project the client build uses. The anon key is public by design.
const FALLBACK_SUPABASE_URL = 'https://chvsgvoynatpqqbxnwem.supabase.co';
const FALLBACK_SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNodnNndm95bmF0cHFxYnhud2VtIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzkyNDAyMzAsImV4cCI6MjA5NDgxNjIzMH0.oA4YvNEYOQ4Gzo7k8MDPocx4sZmXn0DNmfPaO7Psae0';

export const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization',
};

const SERVER_AUTH_OPTIONS = {
  persistSession: false,
  autoRefreshToken: false,
  detectSessionInUrl: false,
};

function getSupabaseConfig() {
  return {
    url: process.env.SUPABASE_URL || process.env.VITE_SUPABASE_URL || FALLBACK_SUPABASE_URL,
    anonKey: process.env.SUPABASE_ANON_KEY || process.env.VITE_SUPABASE_ANON_KEY || FALLBACK_SUPABASE_ANON_KEY,
    serviceRoleKey: process.env.SUPABASE_SERVICE_ROLE_KEY || '',
  };
}

function reply(status, json) {
  return { status, json };
}

function readBearerToken(headers) {
  let value = headers ? headers.authorization ?? headers.Authorization : undefined;
  if (Array.isArray(value)) value = value[0];
  if (typeof value !== 'string') return null;
  const match = /^Bearer\s+(\S+)\s*$/i.exec(value);
  return match ? match[1] : null;
}

function readBody(body) {
  if (typeof body === 'string') {
    try {
      body = JSON.parse(body);
    } catch {
      return {};
    }
  }
  return body && typeof body === 'object' && !Array.isArray(body) ? body : {};
}

function isValidMatchId(id) {
  if (typeof id === 'string') return id.trim().length > 0;
  if (typeof id === 'number') return Number.isFinite(id);
  return false;
}

// An auth error caused by the network or an Auth server fault is not the
// caller's fault, so it maps to 500 instead of 401.
function isAuthServiceFailure(error) {
  if (!error) return false;
  if (error.name === 'AuthRetryableFetchError') return true;
  return typeof error.status === 'number' && (error.status === 0 || error.status >= 500);
}

function logError(stage, error) {
  // Log only code and message: never the request body or a device token.
  console.error(`[notify] ${stage}:`, error && (error.code || error.name), error && error.message);
}

/**
 * @param {{ method: string, headers: object, body: unknown }} request
 * @param {{ sendPush: (message: object) => Promise<unknown> }} deps
 * @returns {Promise<{ status: number, json?: object }>} json is undefined for an empty response
 */
export async function handleNotify({ method, headers, body }, { sendPush }) {
  if (method === 'OPTIONS') return { status: 200 };
  if (method !== 'POST') return reply(405, { error: 'Method Not Allowed' });

  const jwt = readBearerToken(headers);
  if (!jwt) return reply(401, { error: 'Unauthorized' });

  const { match_id: matchId, text } = readBody(body);
  if (!isValidMatchId(matchId)) return reply(400, { error: 'Missing match_id' });
  if (typeof text !== 'string' || text.trim().length === 0) {
    return reply(400, { error: 'Missing or invalid text' });
  }

  try {
    const config = getSupabaseConfig();

    // Client that acts as the caller, so Row Level Security applies to its queries.
    const callerClient = createClient(config.url, config.anonKey, {
      global: { headers: { Authorization: `Bearer ${jwt}` } },
      auth: SERVER_AUTH_OPTIONS,
    });

    // Supabase Auth validates the token server-side and returns its user.
    const { data: userData, error: userError } = await callerClient.auth.getUser(jwt);
    if (userError || !userData || !userData.user) {
      if (isAuthServiceFailure(userError)) {
        logError('auth lookup failed', userError);
        return reply(500, { error: 'Internal error' });
      }
      return reply(401, { error: 'Unauthorized' });
    }
    const callerId = userData.user.id;

    const { data: match, error: matchError } = await callerClient
      .from('matches')
      .select('id, requester_id, receiver_id, status')
      .eq('id', matchId)
      .maybeSingle();
    if (matchError) {
      // 22P02: the id is not a valid value for the column type, i.e. no such match.
      if (matchError.code === '22P02') return reply(403, { error: 'Forbidden' });
      logError('match lookup failed', matchError);
      return reply(500, { error: 'Internal error' });
    }

    // The caller must be one of the two parties, and the match must be accepted.
    const isParty = !!match && (match.requester_id === callerId || match.receiver_id === callerId);
    if (!isParty || match.status !== 'accepted') {
      return reply(403, { error: 'Forbidden' });
    }
    const receiverId = match.requester_id === callerId ? match.receiver_id : match.requester_id;

    // The receiver's device token: read with the service role when configured
    // (needed once profiles stop exposing device_token to other users),
    // otherwise with the caller's own permissions.
    const tokenClient = config.serviceRoleKey
      ? createClient(config.url, config.serviceRoleKey, { auth: SERVER_AUTH_OPTIONS })
      : callerClient;

    const [senderResult, receiverResult] = await Promise.all([
      callerClient.from('profiles').select('first_name').eq('id', callerId).maybeSingle(),
      tokenClient.from('profiles').select('device_token').eq('id', receiverId).maybeSingle(),
    ]);

    if (receiverResult.error) {
      logError('receiver lookup failed', receiverResult.error);
      return reply(500, { error: 'Internal error' });
    }
    const deviceToken = receiverResult.data && receiverResult.data.device_token;
    if (!deviceToken) return reply(200, { success: true });

    if (senderResult.error) logError('sender name lookup failed', senderResult.error);
    const firstName = (senderResult.data && senderResult.data.first_name) || 'someone';

    await sendPush({
      notification: {
        title: `New message from ${firstName}`,
        body: text.length > 50 ? text.substring(0, 50) + '...' : text,
      },
      token: deviceToken,
      android: { priority: 'high' },
    });

    return reply(200, { success: true });
  } catch (error) {
    logError('unexpected error', error);
    return reply(500, { error: 'Internal error' });
  }
}
