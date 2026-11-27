import process from 'node:process';
import { initializeApp, cert, getApps } from 'firebase-admin/app';
import { getMessaging } from 'firebase-admin/messaging';
import { CORS_HEADERS, handleNotify } from './_lib/notifyCore.js';

// Chat push notifications (Vercel serverless function).
// Requires `Authorization: Bearer <Supabase access token>` and a JSON body
// { match_id, message_id }. All checks live in ./_lib/notifyCore.js.

// Initialise Firebase Admin lazily, only once a request has passed every check.
function getFirebaseMessaging() {
  if (getApps().length === 0) {
    // In production (Vercel), this variable must be set in the project settings.
    if (!process.env.FIREBASE_SERVICE_ACCOUNT) {
      throw new Error('FIREBASE_SERVICE_ACCOUNT environment variable is not set');
    }
    initializeApp({
      credential: cert(JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT)),
    });
  }
  return getMessaging();
}

export default async function handler(req, res) {
  // Wildcard origin is fine here: access is controlled by the bearer token, not cookies.
  // An installed Capacitor app runs on its own WebView origin (e.g. https://localhost or
  // capacitor://localhost) and calls this endpoint cross-origin via VITE_API_BASE_URL.
  for (const [name, value] of Object.entries(CORS_HEADERS)) {
    res.setHeader(name, value);
  }

  // Vercel parses the body lazily and throws on malformed JSON; treat that as an empty body (400).
  let body;
  try {
    body = req.body;
  } catch {
    body = undefined;
  }

  const result = await handleNotify(
    { method: req.method, headers: req.headers, body },
    { sendPush: (message) => getFirebaseMessaging().send(message) },
  );

  if (result.json === undefined) {
    return res.status(result.status).end();
  }
  return res.status(result.status).json(result.json);
}
