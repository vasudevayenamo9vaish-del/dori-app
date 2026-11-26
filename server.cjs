// Local development server for chat push notifications (POST http://localhost:3001/notify).
// Same contract and checks as the Vercel function api/notify.js; the shared logic
// lives in api/_lib/notifyCore.js.
//
// Firebase credentials, one of:
//   FIREBASE_SERVICE_ACCOUNT_PATH  path to the service-account JSON file
//   FIREBASE_SERVICE_ACCOUNT       the service-account JSON as a string

const fs = require('node:fs');
const path = require('node:path');
const express = require('express');
const { initializeApp, cert } = require('firebase-admin/app');
const { getMessaging } = require('firebase-admin/messaging');

function loadServiceAccount() {
  try {
    if (process.env.FIREBASE_SERVICE_ACCOUNT) {
      return JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT);
    }
    if (process.env.FIREBASE_SERVICE_ACCOUNT_PATH) {
      const file = path.resolve(process.env.FIREBASE_SERVICE_ACCOUNT_PATH);
      return JSON.parse(fs.readFileSync(file, 'utf8'));
    }
  } catch (error) {
    console.error('Could not read the Firebase service account:', error.message);
    process.exit(1);
  }
  console.error(
    'Firebase service account missing. Set FIREBASE_SERVICE_ACCOUNT_PATH to the service-account ' +
      'JSON file, or FIREBASE_SERVICE_ACCOUNT to its JSON content.'
  );
  process.exit(1);
}

initializeApp({ credential: cert(loadServiceAccount()) });

// notifyCore.js is an ES module; load it once and reuse the promise.
const corePromise = import('./api/_lib/notifyCore.js');

const app = express();

app.all('/notify', express.json(), async (req, res) => {
  const { CORS_HEADERS, handleNotify } = await corePromise;
  for (const [name, value] of Object.entries(CORS_HEADERS)) {
    res.setHeader(name, value);
  }

  const result = await handleNotify(
    { method: req.method, headers: req.headers, body: req.body },
    { sendPush: (message) => getMessaging().send(message) }
  );

  if (result.json === undefined) {
    return res.status(result.status).end();
  }
  return res.status(result.status).json(result.json);
});

// Malformed JSON bodies: answer with JSON instead of Express's default error page.
// Express recognises an error handler by its four parameters, so `next` must stay.
app.use((err, req, res, next) => {
  res.setHeader('Access-Control-Allow-Origin', '*');
  const status = err && err.type === 'entity.parse.failed' ? 400 : 500;
  if (status === 500) console.error('[notify] server error:', err && err.message);
  res.status(status).json({ error: status === 400 ? 'Invalid JSON' : 'Internal error' });
});

const PORT = 3001;
// Loopback only: this dev server is not meant to be reachable from the network.
app.listen(PORT, '127.0.0.1', () => {
  console.log(`Local notification server listening on http://127.0.0.1:${PORT}`);
});
