// Apple Push to Talk pranešimai (iPhone programėlė pabunda, kai kanale kas nors pradeda kalbėti).
// Įjungiama tik kai nustatyti Railway kintamieji:
//   APNS_KEY      – .p8 rakto turinys (su -----BEGIN PRIVATE KEY----- eilutėmis arba \n)
//   APNS_KEY_ID   – rakto ID (10 simbolių)
//   APNS_TEAM_ID  – Apple Team ID (10 simbolių)
//   APNS_BUNDLE   – programėlės ID (numatyta lt.voicech311)
//   APNS_SANDBOX=1 – tik bandomosioms (Xcode/xtool) versijoms; TestFlight naudoja įprastą (production)
const http2 = require('http2');
const crypto = require('crypto');

const KEY = (process.env.APNS_KEY || '').replace(/\\n/g, '\n').trim();
const KEY_ID = process.env.APNS_KEY_ID || '';
const TEAM_ID = process.env.APNS_TEAM_ID || '';
const BUNDLE = process.env.APNS_BUNDLE || 'lt.voicech311';
const HOST = process.env.APNS_SANDBOX === '1' ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com';
const enabled = !!(KEY && KEY_ID && TEAM_ID);

let jwt = null, jwtAt = 0, session = null;
const b64u = (b) => Buffer.from(b).toString('base64').replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');

function token() {
  const now = Math.floor(Date.now() / 1000);
  if (jwt && now - jwtAt < 50 * 60) return jwt;
  const head = b64u(JSON.stringify({ alg: 'ES256', kid: KEY_ID }));
  const body = b64u(JSON.stringify({ iss: TEAM_ID, iat: now }));
  const sig = crypto.sign('sha256', Buffer.from(`${head}.${body}`), { key: KEY, dsaEncoding: 'ieee-p1363' });
  jwt = `${head}.${body}.${b64u(sig)}`; jwtAt = now;
  return jwt;
}

function conn() {
  if (session && !session.closed && !session.destroyed) return session;
  session = http2.connect(HOST);
  session.on('error', () => { session = null; });
  session.on('goaway', () => { session = null; });
  session.setTimeout(10 * 60 * 1000, () => { try { session.close(); } catch {} session = null; });
  return session;
}

// grąžina Promise<{ok, status, reason}>
function sendPtt(deviceToken, payload) {
  return new Promise((resolve) => {
    if (!enabled) return resolve({ ok: false, status: 0, reason: 'disabled' });
    let req;
    try {
      req = conn().request({
        ':method': 'POST',
        ':path': `/3/device/${deviceToken}`,
        authorization: `bearer ${token()}`,
        'apns-push-type': 'pushtotalk',
        'apns-topic': `${BUNDLE}.voip-ptt`,
        'apns-priority': '10',
        'apns-expiration': '0',
      });
    } catch (e) { session = null; return resolve({ ok: false, status: 0, reason: String(e.message || e) }); }
    let status = 0, data = '';
    req.setTimeout(8000, () => { try { req.close(); } catch {} resolve({ ok: false, status: 0, reason: 'timeout' }); });
    req.on('response', (h) => { status = h[':status']; });
    req.on('data', (c) => { data += c; });
    req.on('end', () => {
      let reason = '';
      try { reason = data ? JSON.parse(data).reason : ''; } catch {}
      resolve({ ok: status === 200, status, reason });
    });
    req.on('error', (e) => resolve({ ok: false, status: 0, reason: String(e.message || e) }));
    req.end(JSON.stringify(payload));
  });
}

module.exports = { enabled, sendPtt };
