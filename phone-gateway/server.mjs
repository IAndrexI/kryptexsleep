import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import {
  generateRegistrationOptions,
  verifyRegistrationResponse,
  generateAuthenticationOptions,
  verifyAuthenticationResponse,
} from '@simplewebauthn/server';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const BASE_DIR = path.resolve(__dirname, '..');
const CONFIG_PATH = path.join(BASE_DIR, 'config.json');
const TUNNEL_CONFIG_PATH = path.join(BASE_DIR, 'tunnel-config.json');
const PASSKEYS_PATH = path.join(__dirname, 'passkeys.json');
const APP_HTML_PATH = path.join(__dirname, 'public', 'app.html');

const LISTEN_HOST = '127.0.0.1';
const LISTEN_PORT = 8766;
const RP_NAME = 'Kryptex Sleep';
const SESSION_TTL_MS = 5 * 60 * 1000;
const CHALLENGE_TTL_MS = 2 * 60 * 1000;
const RATE_LIMIT_WINDOW_MS = 60 * 1000;
const RATE_LIMIT_MAX = 40;
const MAX_BODY_BYTES = 64 * 1024;
const USER_ID_BYTES = new TextEncoder().encode('kryptex-sleep-owner');

function readJsonSafe(filePath, fallback) {
  try {
    if (!fs.existsSync(filePath)) return fallback;
    const raw = fs.readFileSync(filePath, 'utf8').replace(/^\uFEFF/, '');
    return JSON.parse(raw);
  } catch {
    return fallback;
  }
}

function writeJsonAtomic(filePath, obj) {
  const tmp = `${filePath}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 2), 'utf8');
  fs.renameSync(tmp, filePath);
}

function loadConfig() {
  const cfg = readJsonSafe(CONFIG_PATH, {});
  return {
    backendPort: Number(cfg.remotePort) > 0 ? Number(cfg.remotePort) : 8765,
    remoteToken: typeof cfg.remoteToken === 'string' ? cfg.remoteToken : '',
  };
}

function loadRpId() {
  const tcfg = readJsonSafe(TUNNEL_CONFIG_PATH, {});
  if (typeof tcfg.hostname === 'string' && tcfg.hostname.trim()) {
    return tcfg.hostname.trim().toLowerCase();
  }
  return 'sleep.protutech.vip';
}

const RP_ID = loadRpId();
const ALLOWED_ORIGINS = [
  `https://${RP_ID}`,
  `http://127.0.0.1:${LISTEN_PORT}`,
  `http://localhost:${LISTEN_PORT}`,
];

function loadPasskeys() {
  const data = readJsonSafe(PASSKEYS_PATH, []);
  return Array.isArray(data) ? data : [];
}

function savePasskeys(list) {
  writeJsonAtomic(PASSKEYS_PATH, list);
}

function safeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || !a || !b) return false;
  const ba = Buffer.from(a, 'utf8');
  const bb = Buffer.from(b, 'utf8');
  if (ba.length !== bb.length) return false;
  return crypto.timingSafeEqual(ba, bb);
}

function randomId(bytes = 24) {
  return crypto.randomBytes(bytes).toString('base64url');
}

function parseCookies(cookieHeader) {
  const out = {};
  if (!cookieHeader) return out;
  for (const part of cookieHeader.split(';')) {
    const idx = part.indexOf('=');
    if (idx > 0) {
      const k = part.slice(0, idx).trim();
      const v = part.slice(idx + 1).trim();
      out[k] = v;
    }
  }
  return out;
}

function isHttpsRequest(req) {
  const xf = String(req.headers['x-forwarded-proto'] || '').toLowerCase();
  return xf === 'https' || xf.startsWith('https,');
}

function getSessionCookieName(req) {
  return isHttpsRequest(req) ? '__Host-kryptex_bio' : 'kryptex_bio';
}

function getChallengeCookieName(req) {
  return isHttpsRequest(req) ? '__Host-kryptex_chal' : 'kryptex_chal';
}

function formatCookie(name, value, https, maxAgeSec = null) {
  const parts = [`${name}=${value}`, 'Path=/', 'HttpOnly', 'SameSite=Strict'];
  if (https) parts.push('Secure');
  if (maxAgeSec !== null) parts.push(`Max-Age=${maxAgeSec}`);
  return parts.join('; ');
}

// In-memory sessions, challenges, and rate limits
const sessions = new Map();   // sid -> { expiresAt, createdAt }
const challenges = new Map(); // cid -> { challenge, expiresAt, kind, deviceName }
const rateMap = new Map();    // ip  -> number[]

function pruneExpired() {
  const now = Date.now();
  for (const [k, v] of sessions) {
    if (now > v.expiresAt) sessions.delete(k);
  }
  for (const [k, v] of challenges) {
    if (now > v.expiresAt) challenges.delete(k);
  }
  for (const [ip, times] of rateMap) {
    const kept = times.filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
    if (kept.length === 0) rateMap.delete(ip);
    else rateMap.set(ip, kept);
  }
}
setInterval(pruneExpired, 30000).unref();

function checkRateLimit(req) {
  const ip = String(req.headers['cf-connecting-ip'] || req.socket.remoteAddress || 'unknown');
  const now = Date.now();
  const prev = rateMap.get(ip) || [];
  const kept = prev.filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
  if (kept.length >= RATE_LIMIT_MAX) {
    rateMap.set(ip, kept);
    return false;
  }
  kept.push(now);
  rateMap.set(ip, kept);
  return true;
}

function getActiveSession(req) {
  const cookies = parseCookies(req.headers.cookie);
  const sid = cookies[getSessionCookieName(req)];
  if (!sid) return null;
  const s = sessions.get(sid);
  if (!s) return null;
  const now = Date.now();
  if (now > s.expiresAt) {
    sessions.delete(sid);
    return null;
  }
  s.expiresAt = now + SESSION_TTL_MS;
  return { sid, session: s };
}

function setSecurityHeaders(res, req, nonce = null) {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('Permissions-Policy', 'camera=(), geolocation=(), microphone=()');
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
  res.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
  res.setHeader('Cache-Control', 'no-store');
  if (isHttpsRequest(req)) {
    res.setHeader('Strict-Transport-Security', 'max-age=300');
  }
  if (nonce) {
    res.setHeader(
      'Content-Security-Policy',
      `default-src 'self'; script-src 'nonce-${nonce}'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'`
    );
  }
}

function sendJson(res, req, code, obj, extraHeaders = {}) {
  const body = JSON.stringify(obj);
  setSecurityHeaders(res, req);
  res.statusCode = code;
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  for (const [k, v] of Object.entries(extraHeaders)) {
    res.setHeader(k, v);
  }
  res.end(body);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > MAX_BODY_BYTES) {
        reject(new Error('PAYLOAD_TOO_LARGE'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

function getExpectedOrigin(req) {
  const reqOrigin = req.headers.origin;
  if (reqOrigin && ALLOWED_ORIGINS.includes(reqOrigin)) {
    return reqOrigin;
  }
  return `https://${RP_ID}`;
}

function proxyToOverlay(reqPath, method, bodyStr) {
  const { backendPort, remoteToken } = loadConfig();
  return new Promise((resolve, reject) => {
    const headers = {
      'X-Auth-Token': remoteToken,
    };
    let payload = null;
    if (method === 'POST') {
      payload = Buffer.from(bodyStr || '{}', 'utf8');
      headers['Content-Type'] = 'application/json';
      headers['Content-Length'] = payload.length;
    }

    const proxyReq = http.request(
      {
        host: '127.0.0.1',
        port: backendPort,
        path: reqPath,
        method,
        headers,
        timeout: 4500,
      },
      (proxyRes) => {
        const chunks = [];
        proxyRes.on('data', (c) => chunks.push(c));
        proxyRes.on('end', () => {
          resolve({
            statusCode: proxyRes.statusCode || 502,
            contentType: proxyRes.headers['content-type'] || 'application/json; charset=utf-8',
            body: Buffer.concat(chunks).toString('utf8'),
          });
        });
      }
    );

    proxyReq.on('timeout', () => {
      proxyReq.destroy(new Error('Backend timeout'));
    });
    proxyReq.on('error', reject);
    if (payload) proxyReq.write(payload);
    proxyReq.end();
  });
}

const PROTECTED_API_ROUTES = new Map([
  ['/api/status', 'GET'],
  ['/api/toggle-sleep', 'POST'],
  ['/api/sleep', 'POST'],
  ['/api/wake', 'POST'],
  ['/api/restart', 'POST'],
  ['/api/standby-mode', 'POST'],
  ['/api/toggle-autosleep', 'POST'],
  ['/api/lock-pref', 'POST'],
  ['/api/timeout', 'POST'],
]);

const server = http.createServer(async (req, res) => {
  try {
    if (!checkRateLimit(req)) {
      sendJson(res, req, 429, { error: 'Too many requests' });
      return;
    }

    const parsedUrl = new URL(req.url || '/', `http://127.0.0.1:${LISTEN_PORT}`);
    const pathname = parsedUrl.pathname;
    const method = (req.method || 'GET').toUpperCase();
    const https = isHttpsRequest(req);

    // Public PWA assets
    if (method === 'GET' && pathname === '/manifest.json') {
      const manifest = {
        name: 'Kryptex Sleep',
        short_name: 'Kryptex Sleep',
        start_url: '/',
        display: 'standalone',
        background_color: '#0d0f14',
        theme_color: '#0d0f14',
        icons: [{ src: '/icon.svg', sizes: 'any', type: 'image/svg+xml', purpose: 'any maskable' }],
      };
      setSecurityHeaders(res, req);
      res.statusCode = 200;
      res.setHeader('Content-Type', 'application/manifest+json; charset=utf-8');
      res.end(JSON.stringify(manifest));
      return;
    }

    if (method === 'GET' && pathname === '/icon.svg') {
      const svg =
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128"><rect width="128" height="128" rx="28" fill="#15171f"/><rect x="4" y="4" width="120" height="120" rx="24" fill="none" stroke="#00e676" stroke-width="6"/><path d="M79 34a31 31 0 1 0 15 58 26 26 0 1 1-15-58z" fill="#00e676"/></svg>';
      setSecurityHeaders(res, req);
      res.statusCode = 200;
      res.setHeader('Content-Type', 'image/svg+xml; charset=utf-8');
      res.end(svg);
      return;
    }

    if (method === 'GET' && pathname === '/') {
      const nonce = crypto.randomBytes(16).toString('base64');
      const html = fs.readFileSync(APP_HTML_PATH, 'utf8').replaceAll('{{NONCE}}', nonce);
      const sessionCookieName = getSessionCookieName(req);
      const cookies = parseCookies(req.headers.cookie);
      const sid = cookies[sessionCookieName];
      setSecurityHeaders(res, req, nonce);
      if (sid) {
        sessions.delete(sid);
        res.setHeader('Set-Cookie', formatCookie(sessionCookieName, '', https, 0));
      }
      res.statusCode = 200;
      res.setHeader('Content-Type', 'text/html; charset=utf-8');
      res.end(html);
      return;
    }

    // Auth state (never exposes PC status, hostname, or miner data when unverified)
    if (method === 'GET' && pathname === '/auth/state') {
      const passkeys = loadPasskeys();
      const active = getActiveSession(req);
      sendJson(res, req, 200, {
        hasPasskeys: passkeys.length > 0,
        verified: Boolean(active),
        rpId: RP_ID,
        deviceCount: passkeys.length,
        devices: active
          ? passkeys.map((p) => ({ deviceName: p.deviceName || 'Registered Phone', lastUsedAt: p.lastUsedAt || p.createdAt }))
          : [],
      });
      return;
    }

    // Passkey Registration - Options
    if (method === 'POST' && pathname === '/auth/register/options') {
      const rawBody = await readBody(req);
      const body = rawBody ? JSON.parse(rawBody) : {};
      const active = getActiveSession(req);
      const { remoteToken } = loadConfig();
      const hasValidSetup = safeEqual(String(body.setupToken || ''), remoteToken);

      if (!active && !hasValidSetup) {
        sendJson(res, req, 401, { error: 'Valid setup token or verified session required.' });
        return;
      }

      const passkeys = loadPasskeys();
      const options = await generateRegistrationOptions({
        rpName: RP_NAME,
        rpID: RP_ID,
        userID: USER_ID_BYTES,
        userName: 'owner',
        userDisplayName: 'Kryptex Owner',
        attestationType: 'none',
        excludeCredentials: passkeys.map((c) => ({
          id: c.id,
          transports: Array.isArray(c.transports) ? c.transports : undefined,
        })),
        authenticatorSelection: {
          authenticatorAttachment: 'platform',
          residentKey: 'required',
          requireResidentKey: true,
          userVerification: 'required',
        },
      });

      const cid = randomId(18);
      const deviceName = String(body.deviceName || 'My Phone').trim().slice(0, 40) || 'My Phone';
      challenges.set(cid, {
        challenge: options.challenge,
        kind: 'register',
        deviceName,
        expiresAt: Date.now() + CHALLENGE_TTL_MS,
      });

      sendJson(res, req, 200, options, {
        'Set-Cookie': formatCookie(getChallengeCookieName(req), cid, https, 120),
      });
      return;
    }

    // Passkey Registration - Verify
    if (method === 'POST' && pathname === '/auth/register/verify') {
      const rawBody = await readBody(req);
      const body = rawBody ? JSON.parse(rawBody) : {};
      const active = getActiveSession(req);
      const { remoteToken } = loadConfig();
      const hasValidSetup = safeEqual(String(body.setupToken || ''), remoteToken);

      if (!active && !hasValidSetup) {
        sendJson(res, req, 401, { error: 'Valid setup token or verified session required.' });
        return;
      }

      const cookies = parseCookies(req.headers.cookie);
      const chalCookieName = getChallengeCookieName(req);
      const cid = cookies[chalCookieName];
      const chalEntry = cid ? challenges.get(cid) : null;
      if (cid) challenges.delete(cid);

      if (!chalEntry || chalEntry.kind !== 'register' || Date.now() > chalEntry.expiresAt) {
        sendJson(res, req, 400, { error: 'Registration challenge expired. Please try again.' });
        return;
      }

      const verification = await verifyRegistrationResponse({
        response: body.credential,
        expectedChallenge: chalEntry.challenge,
        expectedOrigin: getExpectedOrigin(req),
        expectedRPID: RP_ID,
        requireUserVerification: true,
      });

      if (!verification.verified || !verification.registrationInfo) {
        sendJson(res, req, 400, { error: 'Passkey verification failed.' });
        return;
      }

      const { credential } = verification.registrationInfo;
      const passkeys = loadPasskeys();
      if (!passkeys.some((p) => p.id === credential.id)) {
        passkeys.push({
          id: credential.id,
          publicKey: Buffer.from(credential.publicKey).toString('base64url'),
          counter: credential.counter,
          transports: Array.isArray(credential.transports) ? credential.transports : ['internal'],
          deviceName: String(body.deviceName || chalEntry.deviceName || 'My Phone').trim().slice(0, 40) || 'My Phone',
          createdAt: Date.now(),
          lastUsedAt: Date.now(),
        });
        savePasskeys(passkeys);
      }

      const sid = randomId(24);
      sessions.set(sid, { createdAt: Date.now(), expiresAt: Date.now() + SESSION_TTL_MS });

      sendJson(res, req, 200, { ok: true }, {
        'Set-Cookie': [
          formatCookie(getSessionCookieName(req), sid, https, null),
          formatCookie(chalCookieName, '', https, 0),
        ],
      });
      return;
    }

    // Passkey Authentication - Options
    if (method === 'POST' && pathname === '/auth/login/options') {
      const passkeys = loadPasskeys();
      if (passkeys.length === 0) {
        sendJson(res, req, 400, { error: 'No registered phone passkey.' });
        return;
      }

      const options = await generateAuthenticationOptions({
        rpID: RP_ID,
        userVerification: 'required',
        allowCredentials: passkeys.map((c) => ({
          id: c.id,
          transports: Array.isArray(c.transports) ? c.transports : undefined,
        })),
      });

      const cid = randomId(18);
      challenges.set(cid, {
        challenge: options.challenge,
        kind: 'login',
        expiresAt: Date.now() + CHALLENGE_TTL_MS,
      });

      sendJson(res, req, 200, options, {
        'Set-Cookie': formatCookie(getChallengeCookieName(req), cid, https, 120),
      });
      return;
    }

    // Passkey Authentication - Verify
    if (method === 'POST' && pathname === '/auth/login/verify') {
      const rawBody = await readBody(req);
      const body = rawBody ? JSON.parse(rawBody) : {};

      const cookies = parseCookies(req.headers.cookie);
      const chalCookieName = getChallengeCookieName(req);
      const cid = cookies[chalCookieName];
      const chalEntry = cid ? challenges.get(cid) : null;
      if (cid) challenges.delete(cid);

      if (!chalEntry || chalEntry.kind !== 'login' || Date.now() > chalEntry.expiresAt) {
        sendJson(res, req, 400, { error: 'Verification challenge expired. Tap unlock again.' });
        return;
      }

      const credId = body?.credential?.id;
      const passkeys = loadPasskeys();
      const stored = passkeys.find((p) => p.id === credId);
      if (!stored) {
        sendJson(res, req, 404, { error: 'Unknown passkey credential.' });
        return;
      }

      const verification = await verifyAuthenticationResponse({
        response: body.credential,
        expectedChallenge: chalEntry.challenge,
        expectedOrigin: getExpectedOrigin(req),
        expectedRPID: RP_ID,
        requireUserVerification: true,
        credential: {
          id: stored.id,
          publicKey: new Uint8Array(Buffer.from(stored.publicKey, 'base64url')),
          counter: Number(stored.counter || 0),
          transports: Array.isArray(stored.transports) ? stored.transports : undefined,
        },
      });

      if (!verification.verified) {
        sendJson(res, req, 401, { error: 'Biometric verification failed.' });
        return;
      }

      stored.counter = verification.authenticationInfo.newCounter;
      stored.lastUsedAt = Date.now();
      savePasskeys(passkeys);

      const sid = randomId(24);
      sessions.set(sid, { createdAt: Date.now(), expiresAt: Date.now() + SESSION_TTL_MS });

      sendJson(res, req, 200, { ok: true }, {
        'Set-Cookie': [
          formatCookie(getSessionCookieName(req), sid, https, null),
          formatCookie(chalCookieName, '', https, 0),
        ],
      });
      return;
    }

    // Logout / Lock immediately
    if (method === 'POST' && pathname === '/auth/logout') {
      const sessionCookieName = getSessionCookieName(req);
      const sid = parseCookies(req.headers.cookie)[sessionCookieName];
      if (sid) sessions.delete(sid);
      sendJson(res, req, 200, { ok: true }, {
        'Set-Cookie': formatCookie(sessionCookieName, '', https, 0),
        'Clear-Site-Data': '"cookies", "storage", "cache"',
      });
      return;
    }

    // Protected API routes - strictly require verified biometric session
    if (PROTECTED_API_ROUTES.has(pathname)) {
      const expectedMethod = PROTECTED_API_ROUTES.get(pathname);
      const active = getActiveSession(req);
      if (!active) {
        sendJson(res, req, 401, { error: 'Biometric verification required.' });
        return;
      }
      if (method !== expectedMethod) {
        sendJson(res, req, 405, { error: 'Method Not Allowed' }, { Allow: expectedMethod });
        return;
      }

      const bodyStr = method === 'POST' ? await readBody(req) : '';
      try {
        const upstream = await proxyToOverlay(pathname, method, bodyStr);
        setSecurityHeaders(res, req);
        res.statusCode = upstream.statusCode;
        res.setHeader('Content-Type', upstream.contentType);
        res.end(upstream.body);
      } catch {
        sendJson(res, req, 502, { error: 'Kryptex companion is unreachable on PC.' });
      }
      return;
    }

    sendJson(res, req, 404, { error: 'Not Found' });
  } catch (err) {
    if (err && err.message === 'PAYLOAD_TOO_LARGE') {
      sendJson(res, req, 413, { error: 'Payload too large' });
      return;
    }
    sendJson(res, req, 400, { error: 'Bad Request' });
  }
});

server.listen(LISTEN_PORT, LISTEN_HOST, () => {
  console.log(`Kryptex Sleep biometric gateway listening on http://${LISTEN_HOST}:${LISTEN_PORT} (RP_ID=${RP_ID})`);
});
