// LOLO VPN panel: a Cloudflare Worker with a D1 database (binding DB).
//
// Shared account: the owner links one Firefox Account here once (its OAuth
// refresh token, sent from the owner's LOLO VPN app or pasted in the panel).
// The token stays in this Worker, sealed with AES-GCM; it is never sent to
// an app. Every LOLO VPN install that has no account of its own asks
// POST /api/client/pass for a short-lived Mozilla proxy pass, which this
// Worker mints from the linked account the way Firefox does (OAuth refresh
// -> access token -> Guardian /api/v1/fpn/token), and reports what it used
// to POST /api/client/usage.
//
// The panel at / is for the owner: the linked account and its monthly data,
// "open to everyone" or "access code required", the devices with their use
// (block, daily/monthly caps), rate limits, and the access codes.
//
// Secrets (optional, Worker secrets): LINK_KEY seals the linked account
// (without it a random key kept in D1 does); ADMIN_PASSWORD replaces the
// password set on first visit.

const GB = 1024 ** 3;
const MIN = 60 * 1000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;

// Firefox's own OAuth client and scope (core/internal/fxa).
export const FXA_CLIENT_ID = '5882386c6d801776';
export const FXA_SCOPE = 'profile https://identity.mozilla.com/apps/vpn';
const FXA_TOKEN_URLS = ['https://api.accounts.firefox.com/v1/oauth/token', 'https://oauth.accounts.firefox.com/v1/token'];
const GUARDIAN = 'https://vpn.mozilla.org';
const FIREFOX_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:158.0) Gecko/20100101 Firefox/158.0';

// A cached pass is handed out while it has at least this long left; the app
// renews 2 minutes before expiry and asks again.
const PASS_MIN_LEFT = 10 * MIN;
// The scheduled run mints the next pass ahead when the cached one has less.
const PASS_PREMINT_LEFT = 20 * MIN;
const SESSION_TTL = 30 * DAY;

export const DEFAULT_LIMITS = {
  device_daily_gb: 0, // 0 = no cap
  device_monthly_gb: 0,
  pass_per_device_hour: 20,
  pass_per_ip_hour: 60,
  pass_global_minute: 300,
  usage_per_device_hour: 120,
  new_devices_per_ip_day: 10,
  max_devices: 0, // 0 = no limit
};

export const SCHEMA = [
  `CREATE TABLE IF NOT EXISTS users (code TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', quota_bytes INTEGER NOT NULL DEFAULT 0, used_bytes INTEGER NOT NULL DEFAULT 0, expires_at INTEGER NOT NULL DEFAULT 0, enabled INTEGER NOT NULL DEFAULT 1, device TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL, last_seen INTEGER NOT NULL DEFAULT 0)`,
  `CREATE TABLE IF NOT EXISTS settings (k TEXT PRIMARY KEY, v TEXT NOT NULL)`,
  `CREATE TABLE IF NOT EXISTS devices (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', code TEXT NOT NULL DEFAULT '', platform TEXT NOT NULL DEFAULT '', version TEXT NOT NULL DEFAULT '', ip TEXT NOT NULL DEFAULT '', country TEXT NOT NULL DEFAULT '', first_seen INTEGER NOT NULL, last_seen INTEGER NOT NULL DEFAULT 0, last_pass INTEGER NOT NULL DEFAULT 0, passes INTEGER NOT NULL DEFAULT 0, blocked INTEGER NOT NULL DEFAULT 0, day TEXT NOT NULL DEFAULT '', day_bytes INTEGER NOT NULL DEFAULT 0, month TEXT NOT NULL DEFAULT '', month_bytes INTEGER NOT NULL DEFAULT 0, total_bytes INTEGER NOT NULL DEFAULT 0, cap_daily_bytes INTEGER NOT NULL DEFAULT -1, cap_monthly_bytes INTEGER NOT NULL DEFAULT -1)`,
  `CREATE INDEX IF NOT EXISTS devices_last_seen ON devices (last_seen)`,
  `CREATE TABLE IF NOT EXISTS sessions (token_hash TEXT PRIMARY KEY, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL)`,
  `CREATE TABLE IF NOT EXISTS ratelimit (k TEXT PRIMARY KEY, win INTEGER NOT NULL, n INTEGER NOT NULL)`,
];

// ---------------------------------------------------------------- helpers

const SECURITY_HEADERS = {
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
  'cache-control': 'no-store',
};

export const json = (data, status = 200, extra = {}) =>
  new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', ...SECURITY_HEADERS, ...extra },
  });

const b64u = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const unb64u = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4)), (c) => c.charCodeAt(0));
const randomToken = (n = 32) => b64u(crypto.getRandomValues(new Uint8Array(n)));

export async function sha256(text) {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function timingSafeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

const utcDay = (now) => new Date(now).toISOString().slice(0, 10);
const utcMonth = (now) => new Date(now).toISOString().slice(0, 7);
const clientIP = (request) => request.headers.get('cf-connecting-ip') || request.headers.get('x-real-ip') || '';
const clientCountry = (request) => (request.cf && request.cf.country) || request.headers.get('cf-ipcountry') || '';

function newCode() {
  const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  const bytes = crypto.getRandomValues(new Uint8Array(12));
  let s = '';
  for (let i = 0; i < 12; i++) {
    s += abc[bytes[i] % abc.length];
    if (i % 4 === 3 && i < 11) s += '-';
  }
  return 'LOLO-' + s;
}

async function readBody(request) {
  try {
    const text = await request.text();
    if (text.length > 16384) return null;
    return text ? JSON.parse(text) : {};
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------- storage

let schemaReady = null;
export async function ensureSchema(env) {
  if (!schemaReady) {
    schemaReady = (async () => {
      for (const s of SCHEMA) await env.DB.prepare(s).run();
    })().catch((e) => {
      schemaReady = null;
      throw e;
    });
  }
  return schemaReady;
}
export function resetSchemaCache() {
  schemaReady = null;
}

async function getSetting(env, k) {
  const r = await env.DB.prepare('SELECT v FROM settings WHERE k = ?').bind(k).first();
  return r ? r.v : null;
}
async function setSetting(env, k, v) {
  await env.DB.prepare('INSERT INTO settings (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v').bind(k, v).run();
}
async function delSetting(env, k) {
  await env.DB.prepare('DELETE FROM settings WHERE k = ?').bind(k).run();
}
async function getJSON(env, k, fallback) {
  const v = await getSetting(env, k);
  if (v === null) return fallback;
  try {
    return JSON.parse(v);
  } catch {
    return fallback;
  }
}
const setJSON = (env, k, v) => setSetting(env, k, JSON.stringify(v));

export async function getMode(env) {
  const m = await getSetting(env, 'mode');
  return m === 'code' ? 'code' : 'open';
}
export async function getLimits(env) {
  return { ...DEFAULT_LIMITS, ...(await getJSON(env, 'limits', {})) };
}
async function getPassSharing(env) {
  return (await getSetting(env, 'pass_sharing')) === 'per_device' ? 'per_device' : 'shared';
}

// Sealing: AES-GCM with LINK_KEY, or with a random key kept in D1.
async function sealKey(env) {
  let material = env.LINK_KEY;
  if (!material) {
    material = await getSetting(env, 'seal_key');
    if (!material) {
      material = randomToken(32);
      await env.DB.prepare("INSERT OR IGNORE INTO settings (k, v) VALUES ('seal_key', ?)").bind(material).run();
      material = await getSetting(env, 'seal_key');
    }
  }
  const raw = await crypto.subtle.digest('SHA-256', new TextEncoder().encode('lolo-seal:' + material));
  return crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['encrypt', 'decrypt']);
}
export async function seal(env, obj) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await sealKey(env), new TextEncoder().encode(JSON.stringify(obj)));
  return 'v1.' + b64u(iv) + '.' + b64u(new Uint8Array(ct));
}
export async function unseal(env, s) {
  if (!s || !s.startsWith('v1.')) return null;
  try {
    const [, iv, ct] = s.split('.');
    const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: unb64u(iv) }, await sealKey(env), unb64u(ct));
    return JSON.parse(new TextDecoder().decode(pt));
  } catch {
    return null;
  }
}
const getSealed = async (env, k) => unseal(env, await getSetting(env, k));
const setSealed = async (env, k, obj) => setSetting(env, k, await seal(env, obj));

// Fixed-window rate limit: true while under limit (0 = no limit).
export async function allow(env, key, limit, windowMs, now = Date.now()) {
  if (!limit || limit <= 0) return true;
  const win = Math.floor(now / windowMs);
  const r = await env.DB.prepare(
    'INSERT INTO ratelimit (k, win, n) VALUES (?, ?, 1) ON CONFLICT(k) DO UPDATE SET n = CASE WHEN ratelimit.win = excluded.win THEN ratelimit.n + 1 ELSE 1 END, win = excluded.win RETURNING n',
  )
    .bind(key, win)
    .first();
  return !r || r.n <= limit;
}

// ---------------------------------------------------------------- Mozilla

function firefoxHeaders(extra = {}) {
  return { 'user-agent': FIREFOX_UA, accept: '*/*', 'accept-encoding': 'identity', ...extra };
}

export class UpstreamError extends Error {
  constructor(reason, message, status = 0, extra = {}) {
    super(message);
    this.reason = reason;
    this.status = status;
    Object.assign(this, extra);
  }
}

export function parseQuota(headers) {
  const get = (h) => (headers.get(h) || '').trim();
  if (get('x-quota-unlimited').toLowerCase() === 'true') return { unlimited: true, limit: 0, remaining: 0, reset: 0 };
  const limit = Number(get('x-quota-limit'));
  const remaining = Number(get('x-quota-remaining'));
  const rawReset = get('x-quota-reset');
  if (!get('x-quota-limit') || !get('x-quota-remaining') || !Number.isFinite(limit) || !Number.isFinite(remaining)) return null;
  let reset = Date.parse(rawReset);
  if (!Number.isFinite(reset)) reset = /^\d+$/.test(rawReset) ? Number(rawReset) * 1000 : 0;
  return { unlimited: false, limit, remaining: Math.max(0, remaining), reset };
}

export function jwtExp(token) {
  try {
    const p = JSON.parse(new TextDecoder().decode(unb64u(token.split('.')[1])));
    return { exp: (Number(p.exp) || 0) * 1000, nbf: (Number(p.nbf || p.iat) || 0) * 1000 };
  } catch {
    return { exp: 0, nbf: 0 };
  }
}

// OAuth refresh at Firefox Accounts: a fresh access token.
export async function refreshAccess(refreshToken) {
  const body = JSON.stringify({ client_id: FXA_CLIENT_ID, grant_type: 'refresh_token', refresh_token: refreshToken, scope: FXA_SCOPE });
  let last = null;
  for (const url of FXA_TOKEN_URLS) {
    let res;
    try {
      res = await fetch(url, {
        method: 'POST',
        headers: firefoxHeaders({ 'content-type': 'application/json; charset=utf-8', accept: 'application/json;q=0.9,*/*;q=0.2', 'cache-control': 'no-cache' }),
        body,
      });
    } catch (e) {
      last = new UpstreamError('mozilla_unreachable', 'Firefox Accounts could not be reached: ' + e.message);
      continue;
    }
    const text = await res.text();
    if (res.ok) {
      let data;
      try {
        data = JSON.parse(text);
      } catch {
        throw new UpstreamError('mozilla_error', 'Firefox Accounts sent an answer that is not JSON', res.status);
      }
      if (!data.access_token) throw new UpstreamError('mozilla_error', 'Firefox Accounts sent no access token', res.status);
      return { access_token: data.access_token, expires_at: Date.now() + (Number(data.expires_in) || 3600) * 1000 - MIN };
    }
    let errno = 0;
    try {
      errno = JSON.parse(text).errno || 0;
    } catch {}
    if (res.status === 400 || res.status === 401) {
      // 110 invalid token, 108 invalid/expired: the link is gone.
      throw new UpstreamError('relink_required', 'Firefox Accounts refused the linked account (errno ' + errno + '); link it again', res.status, { errno });
    }
    last = new UpstreamError(res.status === 406 ? 'mozilla_challenge' : 'mozilla_error', 'Firefox Accounts answered HTTP ' + res.status + (errno ? ' errno ' + errno : ''), res.status);
  }
  throw last;
}

async function guardian(method, path, accessToken) {
  try {
    return await fetch(GUARDIAN + path, {
      method,
      headers: firefoxHeaders({ authorization: 'Bearer ' + accessToken, 'content-type': 'application/json', 'cache-control': 'max-age=0' }),
    });
  } catch (e) {
    throw new UpstreamError('mozilla_unreachable', 'Guardian could not be reached: ' + e.message);
  }
}

function guardianError(res, op) {
  const quota = parseQuota(res.headers);
  switch (res.status) {
    case 401:
      return new UpstreamError('token_invalid', op + ': Guardian refused the access token (401)', 401);
    case 403:
      return new UpstreamError('not_entitled', op + ': the account has no Firefox VPN entitlement (403)', 403);
    case 429:
      return new UpstreamError('quota', op + ': the shared account has used its monthly data (429)', 429, { quota });
    case 451:
      return new UpstreamError('region', op + ': Mozilla does not serve the region this panel runs in (451)', 451);
  }
  return new UpstreamError('mozilla_error', op + ': Guardian answered HTTP ' + res.status, res.status);
}

// ---------------------------------------------------------------- the shared account

async function linked(env) {
  return getSealed(env, 'link'); // {refresh_token, email, linked_at, source}
}

async function noteState(env, patch) {
  const st = await getJSON(env, 'state', {});
  await setJSON(env, 'state', { ...st, ...patch });
}

async function accessToken(env, link, force = false) {
  if (!force) {
    const cached = await getSealed(env, 'access');
    if (cached && cached.expires_at > Date.now()) return cached.access_token;
  }
  const fresh = await refreshAccess(link.refresh_token);
  await setSealed(env, 'access', fresh);
  return fresh.access_token;
}

async function saveQuota(env, quota) {
  if (quota) await setJSON(env, 'quota', { ...quota, at: Date.now() });
}
export async function getQuota(env) {
  return getJSON(env, 'quota', null);
}

// mintPass asks Guardian for a new pass with the linked account, as
// Firefox's GuardianClient does: 401 refreshes the access token, 403
// activates the account, 429 is the monthly data used up.
export async function mintPass(env) {
  const link = await linked(env);
  if (!link) throw new UpstreamError('not_linked', 'No Firefox Account is linked to this panel yet');
  const now = Date.now();
  try {
    let token = await accessToken(env, link);
    let res = await guardian('GET', '/api/v1/fpn/token', token);
    if (res.status === 401) {
      token = await accessToken(env, link, true);
      res = await guardian('GET', '/api/v1/fpn/token', token);
    }
    if (res.status === 403) {
      const act = await guardian('POST', '/api/v1/fpn/activate', token);
      if (!act.ok && act.status !== 409) throw guardianError(act, 'activate');
      res = await guardian('GET', '/api/v1/fpn/token', token);
    }
    if (!res.ok) throw guardianError(res, 'pass');
    const data = await res.json().catch(() => ({}));
    if (!data.token) throw new UpstreamError('mozilla_error', 'Guardian sent no pass');
    const { exp, nbf } = jwtExp(data.token);
    if (!exp) throw new UpstreamError('mozilla_error', 'Guardian sent a pass without an expiry');
    // The app anchors the lifetime to its own clock (guardian.NewProxyPassInfo);
    // here the signed expiry is kept as is, never extended.
    if (exp <= now) throw new UpstreamError('mozilla_error', 'Guardian sent a pass that has already expired');
    const pass = { token: data.token, expires_at: exp, not_before: nbf, minted_at: now };
    const quota = parseQuota(res.headers);
    await saveQuota(env, quota);
    const st = await getJSON(env, 'state', {});
    await setJSON(env, 'state', { ...st, last_mint_at: now, mints: (st.mints || 0) + 1, last_error: '', last_reason: '', last_error_at: st.last_error_at || 0 });
    return { pass, quota };
  } catch (e) {
    if (e.reason === 'quota' && e.quota) await saveQuota(env, e.quota);
    if (e.reason === 'quota' && !e.quota) await saveQuota(env, { unlimited: false, limit: (await getQuota(env))?.limit || 50 * GB, remaining: 0, reset: (await getQuota(env))?.reset || 0 });
    await noteState(env, { last_error: e.message, last_reason: e.reason || 'error', last_error_at: now });
    throw e;
  }
}

// sharedPass is the pass to hand out: the cached one while it has
// PASS_MIN_LEFT, else a new one. A lock keeps many apps renewing at the
// same moment from all minting.
export async function sharedPass(env, key = 'pass', minLeft = PASS_MIN_LEFT) {
  const now = Date.now();
  const cached = await getSealed(env, key);
  if (cached && cached.expires_at - now > minLeft) return { pass: cached, quota: await getQuota(env), cached: true };
  await env.DB.prepare("INSERT OR IGNORE INTO settings (k, v) VALUES ('mint_lock:' || ?, '0')").bind(key).run();
  const got = await env.DB.prepare("UPDATE settings SET v = ? WHERE k = 'mint_lock:' || ? AND CAST(v AS INTEGER) < ?")
    .bind(String(now), key, now - 20000)
    .run();
  if (!(got.meta && got.meta.changes > 0) && cached && cached.expires_at - now > 3 * MIN) {
    return { pass: cached, quota: await getQuota(env), cached: true };
  }
  try {
    const { pass, quota } = await mintPass(env);
    await setSealed(env, key, pass);
    return { pass, quota, cached: false };
  } finally {
    await env.DB.prepare("UPDATE settings SET v = '0' WHERE k = 'mint_lock:' || ?").bind(key).run();
  }
}

// readQuota reads the shared account's data with a HEAD, minting nothing.
export async function readQuota(env) {
  const link = await linked(env);
  if (!link) return null;
  let token = await accessToken(env, link);
  let res = await guardian('HEAD', '/api/v1/fpn/token', token);
  if (res.status === 401) {
    token = await accessToken(env, link, true);
    res = await guardian('HEAD', '/api/v1/fpn/token', token);
  }
  const quota = parseQuota(res.headers);
  if (quota) await saveQuota(env, quota);
  if (!res.ok && res.status !== 429) throw guardianError(res, 'quota');
  return quota;
}

const quotaView = (q) =>
  q ? { unlimited: !!q.unlimited, limit_bytes: q.limit || 0, remaining_bytes: q.remaining || 0, reset_at: q.reset || 0, checked_at: q.at || 0 } : null;

function exhausted(q, now = Date.now()) {
  return !!q && !q.unlimited && q.remaining <= 0 && (!q.reset || q.reset > now);
}

// ---------------------------------------------------------------- access codes

function codeStatus(u, now = Date.now()) {
  if (!u) return { ok: false, reason: 'code_invalid', message: 'Invalid access code' };
  const remaining = u.quota_bytes > 0 ? Math.max(0, u.quota_bytes - u.used_bytes) : -1;
  const base = { name: u.name, quota_bytes: u.quota_bytes, used_bytes: u.used_bytes, remaining_bytes: remaining, expires_at: u.expires_at };
  if (!u.enabled) return { ok: false, reason: 'code_disabled', message: 'This access code is turned off', ...base };
  if (u.expires_at > 0 && now >= u.expires_at) return { ok: false, reason: 'code_expired', message: 'This access code has expired', ...base };
  if (u.quota_bytes > 0 && u.used_bytes >= u.quota_bytes) return { ok: false, reason: 'code_quota', message: 'This access code is out of data', ...base };
  return { ok: true, ...base };
}

const userByCode = (env, code) => env.DB.prepare('SELECT * FROM users WHERE code = ?').bind(code).first();

// The first device that uses a code keeps it.
async function claimCode(env, u, device) {
  if (!device) return true;
  if (!u.device) {
    await env.DB.prepare("UPDATE users SET device = ? WHERE code = ? AND device = ''").bind(device, u.code).run();
    u = await userByCode(env, u.code);
  }
  return u.device === device;
}

// ---------------------------------------------------------------- devices

const DEVICE_RE = /^[a-f0-9]{16,64}$/;

async function device(env, id) {
  return env.DB.prepare('SELECT * FROM devices WHERE id = ?').bind(id).first();
}

// Rolls the day and month counters over.
function rolled(d, now) {
  const day = utcDay(now);
  const month = utcMonth(now);
  return {
    day_bytes: d.day === day ? d.day_bytes : 0,
    month_bytes: d.month === month ? d.month_bytes : 0,
    day,
    month,
  };
}

function caps(d, limits) {
  const daily = d.cap_daily_bytes >= 0 ? d.cap_daily_bytes : Math.round((Number(limits.device_daily_gb) || 0) * GB);
  const monthly = d.cap_monthly_bytes >= 0 ? d.cap_monthly_bytes : Math.round((Number(limits.device_monthly_gb) || 0) * GB);
  return { daily, monthly };
}

function deviceView(d, limits, now = Date.now()) {
  const r = rolled(d, now);
  const c = caps(d, limits);
  return {
    day_bytes: r.day_bytes,
    month_bytes: r.month_bytes,
    total_bytes: d.total_bytes,
    cap_daily_bytes: c.daily,
    cap_monthly_bytes: c.monthly,
    blocked: !!d.blocked,
  };
}

function deviceRefusal(d, limits, now = Date.now()) {
  if (d.blocked) return { reason: 'device_blocked', message: 'The panel owner blocked this device' };
  const r = rolled(d, now);
  const c = caps(d, limits);
  if (c.daily > 0 && r.day_bytes >= c.daily) return { reason: 'device_cap_daily', message: "This device used today's data; it can connect again tomorrow (UTC)" };
  if (c.monthly > 0 && r.month_bytes >= c.monthly) return { reason: 'device_cap_monthly', message: "This device used this month's data" };
  return null;
}

// ---------------------------------------------------------------- client API

function refuse(reason, message, status = 200, extra = {}) {
  return json({ ok: false, reason, message, ...extra }, status);
}

// client handles /api/client/pass and /api/client/usage: who asks (a
// device id, an access code in code mode), the limits, then the answer.
async function client(request, env, path, now = Date.now()) {
  const body = await readBody(request);
  if (!body) return refuse('bad_request', 'Bad request', 400);
  const id = String(body.device || '').toLowerCase();
  if (!DEVICE_RE.test(id)) return refuse('bad_request', 'Missing or invalid device id', 400);
  const ip = clientIP(request);
  const limits = await getLimits(env);
  const mode = await getMode(env);
  const isPass = path === '/api/client/pass';

  if (isPass) {
    if (!(await allow(env, 'g:pass', limits.pass_global_minute, MIN, now))) return refuse('rate_limited', 'The panel is busy; try again in a minute', 429, { retry_after: 60 });
    if (ip && !(await allow(env, 'ip:pass:' + ip, limits.pass_per_ip_hour, HOUR, now))) return refuse('rate_limited', 'Too many requests from this network; try again later', 429, { retry_after: 600 });
    if (!(await allow(env, 'd:pass:' + id, limits.pass_per_device_hour, HOUR, now))) return refuse('rate_limited', 'Too many requests from this device; try again later', 429, { retry_after: 600 });
  } else if (!(await allow(env, 'd:usage:' + id, limits.usage_per_device_hour, HOUR, now))) {
    return refuse('rate_limited', 'Too many usage reports', 429, { retry_after: 300 });
  }

  let d = await device(env, id);
  if (!d) {
    if (!isPass) return refuse('device_unknown', 'This device has not asked for a pass yet');
    if (ip && !(await allow(env, 'ip:new:' + ip, limits.new_devices_per_ip_day, DAY, now))) return refuse('rate_limited', 'Too many new installs from this network today', 429, { retry_after: 3600 });
    if (limits.max_devices > 0) {
      const n = await env.DB.prepare('SELECT COUNT(*) AS n FROM devices').first();
      if (n && n.n >= limits.max_devices) return refuse('panel_full', 'This panel takes no more devices');
    }
    await env.DB.prepare('INSERT OR IGNORE INTO devices (id, platform, version, ip, country, first_seen, last_seen) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .bind(id, String(body.platform || '').slice(0, 40), String(body.version || '').slice(0, 40), ip, clientCountry(request), now, now)
      .run();
    d = await device(env, id);
  }

  // The access code: needed in code mode; in open mode one given still counts.
  const code = String(body.code || '').trim().toUpperCase();
  let u = null;
  if (mode === 'code' || code) {
    if (!code) return refuse('code_required', 'This panel needs an access code', 200, { mode });
    u = await userByCode(env, code);
    const st = codeStatus(u, now);
    if (!u) return refuse(st.reason, st.message, 200, { mode });
    if (!(await claimCode(env, u, id))) return refuse('code_in_use', 'This access code is in use on another device', 200, { mode });
    if (!isPass) {
      // Usage still counts below; the answer says whether it may go on.
    } else if (!st.ok) {
      return refuse(st.reason, st.message, 200, { mode, code_status: st });
    }
  }

  // Count what the app reports.
  if (!isPass) {
    const bytes = Math.max(0, Math.min(Math.floor(Number(body.bytes) || 0), 5 * GB));
    const r = rolled(d, now);
    await env.DB.prepare('UPDATE devices SET day = ?, day_bytes = ?, month = ?, month_bytes = ?, total_bytes = total_bytes + ?, last_seen = ?, ip = ?, version = ? WHERE id = ?')
      .bind(r.day, r.day_bytes + bytes, r.month, r.month_bytes + bytes, bytes, now, ip || d.ip, String(body.version || d.version).slice(0, 40), id)
      .run();
    if (u) await env.DB.prepare('UPDATE users SET used_bytes = used_bytes + ?, last_seen = ? WHERE code = ?').bind(bytes, now, u.code).run();
    if (code) await env.DB.prepare('UPDATE devices SET code = ? WHERE id = ?').bind(code, id).run();
    d = await device(env, id);
    const quota = await getQuota(env);
    const answer = { mode, linked: !!(await getSetting(env, 'link')), quota: quotaView(quota), device: deviceView(d, limits, now) };
    if (u) {
      const st = codeStatus(await userByCode(env, u.code), now);
      answer.code_status = st;
      if (!st.ok) return json({ ok: false, reason: st.reason, message: st.message, ...answer });
    }
    const why = deviceRefusal(d, limits, now);
    if (why) return json({ ok: false, ...why, ...answer });
    if (exhausted(quota, now)) return json({ ok: false, reason: 'quota', message: 'The shared account has used its monthly data', ...answer });
    return json({ ok: true, ...answer });
  }

  const why = deviceRefusal(d, limits, now);
  if (why) return refuse(why.reason, why.message, 200, { mode, device: deviceView(d, limits, now) });
  const knownQuota = await getQuota(env);
  if (exhausted(knownQuota, now) && (await getSealed(env, 'pass'))?.expires_at <= now + PASS_MIN_LEFT) {
    return refuse('quota', 'The shared account has used its monthly data', 200, { mode, quota: quotaView(knownQuota) });
  }

  let got;
  try {
    const sharing = await getPassSharing(env);
    got = await sharedPass(env, sharing === 'per_device' ? 'pass:' + id : 'pass');
  } catch (e) {
    const reason = e.reason || 'error';
    const status = reason === 'not_linked' || reason === 'quota' ? 200 : 503;
    const msg =
      reason === 'not_linked'
        ? 'The panel owner has not linked a Firefox Account yet'
        : reason === 'quota'
          ? 'The shared account has used its monthly data'
          : reason === 'relink_required'
            ? 'The panel owner must link the Firefox Account again'
            : 'The panel could not get a pass from Mozilla right now';
    return refuse(reason, msg, status, { mode, quota: quotaView(await getQuota(env)), retry_after: status === 503 ? 120 : undefined });
  }
  await env.DB.prepare('UPDATE devices SET last_seen = ?, last_pass = ?, passes = passes + 1, ip = ?, country = ?, version = ?, platform = ?, code = ? WHERE id = ?')
    .bind(now, now, ip || d.ip, clientCountry(request) || d.country, String(body.version || d.version).slice(0, 40), String(body.platform || d.platform).slice(0, 40), code || d.code, id)
    .run();
  if (u) await env.DB.prepare('UPDATE users SET last_seen = ? WHERE code = ?').bind(now, u.code).run();
  return json({
    ok: true,
    mode,
    token: got.pass.token,
    expires_at: got.pass.expires_at,
    quota: quotaView(got.quota),
    device: deviceView(d, limits, now),
  });
}

// /api/client/info: what an app shows before it asks for a pass.
async function clientInfo(env) {
  return json({
    ok: true,
    service: 'lolo-vpn-panel',
    mode: await getMode(env),
    linked: !!(await getSetting(env, 'link')),
    quota: quotaView(await getQuota(env)),
  });
}

// The old access-code check (apps before the shared account).
async function legacyCheck(request, env) {
  const body = await readBody(request);
  if (!body) return json({ ok: false, reason: 'bad_request' }, 400);
  const code = String(body.code || '').trim().toUpperCase();
  const dev = String(body.device || '').slice(0, 128);
  let u = code ? await userByCode(env, code) : null;
  if (!u) return json(codeStatus(null));
  if (!(await claimCode(env, u, dev))) return json({ ok: false, reason: 'device', message: 'This code is in use on another device' });
  const now = Date.now();
  await env.DB.prepare('UPDATE users SET last_seen = ? WHERE code = ?').bind(now, code).run();
  u = await userByCode(env, code);
  return json(codeStatus(u, now));
}

// ---------------------------------------------------------------- admin

async function adminHash(env) {
  return (await getSetting(env, 'admin_hash')) || '';
}

async function passwordOK(env, given) {
  if (typeof given !== 'string' || !given) return false;
  if (env.ADMIN_PASSWORD) return timingSafeEqual(given, env.ADMIN_PASSWORD);
  const h = await adminHash(env);
  return !!h && timingSafeEqual(await sha256('lolo-panel:' + given), h);
}

async function newSession(env, now = Date.now()) {
  const token = randomToken(32);
  await env.DB.prepare('INSERT INTO sessions (token_hash, created_at, expires_at) VALUES (?, ?, ?)').bind(await sha256(token), now, now + SESSION_TTL).run();
  return token;
}

async function sessionOK(request, env, now = Date.now()) {
  const auth = request.headers.get('authorization') || '';
  const m = auth.match(/^Bearer\s+([A-Za-z0-9_-]{20,})$/);
  if (!m) return false;
  const r = await env.DB.prepare('SELECT expires_at FROM sessions WHERE token_hash = ?').bind(await sha256(m[1])).first();
  return !!r && r.expires_at > now;
}

async function linkAccount(env, b, now = Date.now()) {
  const refresh = String(b.refresh_token || '').trim();
  if (!/^[A-Za-z0-9._~+/=-]{20,4096}$/.test(refresh)) return json({ ok: false, reason: 'bad_token', error: 'That is not a Firefox Account refresh token' }, 400);
  const email = String(b.email || '').slice(0, 200);
  let check = null;
  try {
    const fresh = await refreshAccess(refresh);
    check = { access: fresh };
  } catch (e) {
    if (!b.force || e.reason === 'relink_required') {
      return json({ ok: false, reason: e.reason || 'error', error: e.message }, e.reason === 'relink_required' ? 400 : 502);
    }
  }
  await setSealed(env, 'link', { refresh_token: refresh, email, linked_at: now, source: String(b.source || 'panel').slice(0, 20) });
  await delSetting(env, 'pass');
  if (check) await setSealed(env, 'access', check.access);
  else await delSetting(env, 'access');
  await noteState(env, { last_error: '', last_reason: '', linked_at: now });
  let quota = null;
  let warning = '';
  try {
    quota = await readQuota(env);
  } catch (e) {
    warning = e.message;
  }
  return json({ ok: true, email, quota: quotaView(quota || (await getQuota(env))), warning });
}

async function overview(env, now = Date.now()) {
  const link = await linked(env);
  const st = await getJSON(env, 'state', {});
  const pass = await getSealed(env, 'pass');
  const counts = await env.DB.prepare(
    'SELECT COUNT(*) AS devices, SUM(CASE WHEN last_seen > ? THEN 1 ELSE 0 END) AS online, SUM(CASE WHEN blocked = 1 THEN 1 ELSE 0 END) AS blocked, SUM(CASE WHEN month = ? THEN month_bytes ELSE 0 END) AS month_bytes, SUM(CASE WHEN day = ? THEN day_bytes ELSE 0 END) AS day_bytes FROM devices',
  )
    .bind(now - 10 * MIN, utcMonth(now), utcDay(now))
    .first();
  return {
    linked: link ? { email: link.email || '', linked_at: link.linked_at, source: link.source || '' } : null,
    quota: quotaView(await getQuota(env)),
    pass: pass ? { expires_at: pass.expires_at, minted_at: pass.minted_at } : null,
    state: { last_mint_at: st.last_mint_at || 0, mints: st.mints || 0, last_error: st.last_error || '', last_reason: st.last_reason || '', last_error_at: st.last_error_at || 0 },
    mode: await getMode(env),
    pass_sharing: await getPassSharing(env),
    limits: await getLimits(env),
    counts: {
      devices: counts?.devices || 0,
      online: counts?.online || 0,
      blocked: counts?.blocked || 0,
      month_bytes: counts?.month_bytes || 0,
      day_bytes: counts?.day_bytes || 0,
    },
    sealed_with: env.LINK_KEY ? 'secret' : 'd1',
  };
}

async function probeMozilla() {
  const out = {};
  const probes = {
    accounts: () => fetch(FXA_TOKEN_URLS[0], { method: 'POST', headers: firefoxHeaders({ 'content-type': 'application/json' }), body: JSON.stringify({ client_id: FXA_CLIENT_ID, grant_type: 'refresh_token', refresh_token: '0'.repeat(64), scope: FXA_SCOPE }) }),
    oauth: () => fetch(FXA_TOKEN_URLS[1], { method: 'POST', headers: firefoxHeaders({ 'content-type': 'application/json' }), body: JSON.stringify({ client_id: FXA_CLIENT_ID, grant_type: 'refresh_token', refresh_token: '0'.repeat(64), scope: FXA_SCOPE }) }),
    guardian: () => fetch(GUARDIAN + '/api/v1/fpn/token', { headers: firefoxHeaders({ authorization: 'Bearer invalid' }) }),
  };
  for (const [name, f] of Object.entries(probes)) {
    const t = Date.now();
    try {
      const r = await f();
      const text = (await r.text()).slice(0, 160);
      out[name] = { status: r.status, ms: Date.now() - t, body: text };
    } catch (e) {
      out[name] = { error: e.message, ms: Date.now() - t };
    }
  }
  // Expected when reachable: accounts/oauth HTTP 400 (errno 110), guardian HTTP 401.
  return out;
}

async function admin(request, env, path, now = Date.now()) {
  const ip = clientIP(request);
  if (path === '/api/admin/setup') {
    const needed = !env.ADMIN_PASSWORD && !(await adminHash(env));
    if (request.method === 'GET') return json({ needed });
    if (request.method === 'POST') {
      if (!needed) return json({ error: 'already set' }, 409);
      const b = (await readBody(request)) || {};
      const pw = String(b.password || '');
      if (pw.length < 8) return json({ error: 'too short' }, 400);
      await env.DB.prepare("INSERT OR IGNORE INTO settings (k, v) VALUES ('admin_hash', ?)").bind(await sha256('lolo-panel:' + pw)).run();
      return json({ ok: true, session: await newSession(env, now) });
    }
  }
  if (path === '/api/admin/login' && request.method === 'POST') {
    if (!(await allow(env, 'ip:login:' + (ip || '?'), 10, 15 * MIN, now))) return json({ error: 'too many attempts; wait 15 minutes' }, 429);
    const b = (await readBody(request)) || {};
    if (!(await passwordOK(env, b.password))) return json({ error: 'wrong password' }, 401);
    return json({ ok: true, session: await newSession(env, now) });
  }
  // The owner's app links his account with the admin password itself.
  if (path === '/api/admin/link' && request.method === 'POST') {
    const b = (await readBody(request)) || {};
    if (!(await sessionOK(request, env, now))) {
      if (!(await allow(env, 'ip:login:' + (ip || '?'), 10, 15 * MIN, now))) return json({ error: 'too many attempts; wait 15 minutes' }, 429);
      if (!(await passwordOK(env, b.password))) return json({ ok: false, reason: 'unauthorized', error: 'wrong admin password' }, 401);
    }
    return linkAccount(env, b, now);
  }
  if (!(await sessionOK(request, env, now))) return json({ error: 'unauthorized' }, 401);

  if (path === '/api/admin/logout' && request.method === 'POST') {
    const auth = (request.headers.get('authorization') || '').replace(/^Bearer\s+/, '');
    await env.DB.prepare('DELETE FROM sessions WHERE token_hash = ?').bind(await sha256(auth)).run();
    return json({ ok: true });
  }
  if (path === '/api/admin/password' && request.method === 'POST') {
    if (env.ADMIN_PASSWORD) return json({ error: 'the password is a Worker secret; change it in Cloudflare' }, 409);
    const b = (await readBody(request)) || {};
    if (!(await passwordOK(env, b.old))) return json({ error: 'wrong password' }, 401);
    if (String(b.new || '').length < 8) return json({ error: 'too short' }, 400);
    await setSetting(env, 'admin_hash', await sha256('lolo-panel:' + b.new));
    await env.DB.prepare('DELETE FROM sessions').run();
    return json({ ok: true, session: await newSession(env, now) });
  }
  if (path === '/api/admin/overview' && request.method === 'GET') return json(await overview(env, now));
  if (path === '/api/admin/unlink' && request.method === 'POST') {
    for (const k of ['link', 'access', 'pass', 'quota']) await delSetting(env, k);
    await env.DB.prepare("DELETE FROM settings WHERE k LIKE 'pass:%'").run();
    return json({ ok: true });
  }
  if (path === '/api/admin/quota' && request.method === 'POST') {
    try {
      return json({ ok: true, quota: quotaView(await readQuota(env)) });
    } catch (e) {
      return json({ ok: false, reason: e.reason, error: e.message, quota: quotaView(await getQuota(env)) }, 502);
    }
  }
  if (path === '/api/admin/test-mint' && request.method === 'POST') {
    try {
      const got = await sharedPass(env, 'pass', 0);
      return json({ ok: true, expires_at: got.pass.expires_at, cached: got.cached, quota: quotaView(got.quota) });
    } catch (e) {
      return json({ ok: false, reason: e.reason, error: e.message }, 502);
    }
  }
  if (path === '/api/admin/probe' && request.method === 'POST') return json({ ok: true, probe: await probeMozilla() });
  if (path === '/api/admin/settings' && request.method === 'POST') {
    const b = (await readBody(request)) || {};
    if (b.mode !== undefined) await setSetting(env, 'mode', b.mode === 'code' ? 'code' : 'open');
    if (b.pass_sharing !== undefined) await setSetting(env, 'pass_sharing', b.pass_sharing === 'per_device' ? 'per_device' : 'shared');
    if (b.limits && typeof b.limits === 'object') {
      const cur = await getLimits(env);
      for (const k of Object.keys(DEFAULT_LIMITS)) {
        if (b.limits[k] !== undefined) {
          const n = Number(b.limits[k]);
          if (Number.isFinite(n) && n >= 0) cur[k] = n;
        }
      }
      await setJSON(env, 'limits', cur);
    }
    return json(await overview(env, now));
  }
  if (path === '/api/admin/devices' && request.method === 'GET') {
    const limits = await getLimits(env);
    const { results } = await env.DB.prepare('SELECT * FROM devices ORDER BY last_seen DESC LIMIT 1000').all();
    return json({
      devices: results.map((d) => ({
        id: d.id,
        name: d.name,
        code: d.code,
        platform: d.platform,
        version: d.version,
        ip: d.ip,
        country: d.country,
        first_seen: d.first_seen,
        last_seen: d.last_seen,
        last_pass: d.last_pass,
        passes: d.passes,
        cap_daily_custom: d.cap_daily_bytes >= 0,
        cap_monthly_custom: d.cap_monthly_bytes >= 0,
        ...deviceView(d, limits, now),
      })),
    });
  }
  const dm = path.match(/^\/api\/admin\/devices\/([a-f0-9]{16,64})$/);
  if (dm) {
    const d = await device(env, dm[1]);
    if (!d) return json({ error: 'not found' }, 404);
    if (request.method === 'DELETE') {
      await env.DB.prepare('DELETE FROM devices WHERE id = ?').bind(d.id).run();
      return json({ deleted: d.id });
    }
    if (request.method === 'PATCH') {
      const b = (await readBody(request)) || {};
      let { name, blocked, cap_daily_bytes, cap_monthly_bytes, day_bytes, month_bytes } = d;
      if (typeof b.name === 'string') name = b.name.slice(0, 80);
      if (b.blocked !== undefined) blocked = b.blocked ? 1 : 0;
      const gb = (v) => (v === null || v === '' || Number(v) < 0 ? -1 : Math.round(Number(v) * GB));
      if (b.cap_daily_gb !== undefined) cap_daily_bytes = gb(b.cap_daily_gb);
      if (b.cap_monthly_gb !== undefined) cap_monthly_bytes = gb(b.cap_monthly_gb);
      if (b.reset_usage) {
        day_bytes = 0;
        month_bytes = 0;
      }
      await env.DB.prepare('UPDATE devices SET name = ?, blocked = ?, cap_daily_bytes = ?, cap_monthly_bytes = ?, day_bytes = ?, month_bytes = ? WHERE id = ?')
        .bind(name, blocked, cap_daily_bytes, cap_monthly_bytes, day_bytes, month_bytes, d.id)
        .run();
      return json({ ok: true });
    }
  }
  if (path === '/api/admin/users' && request.method === 'GET') {
    const { results } = await env.DB.prepare('SELECT * FROM users ORDER BY created_at DESC').all();
    return json({ users: results.map((u) => ({ ...u, status: codeStatus(u, now) })) });
  }
  if (path === '/api/admin/users' && request.method === 'POST') {
    const b = (await readBody(request)) || {};
    const gb = Number(b.quota_gb) || 0;
    const days = Number(b.days) || 0;
    const code = newCode();
    await env.DB.prepare('INSERT INTO users (code, name, quota_bytes, used_bytes, expires_at, enabled, device, created_at, last_seen) VALUES (?, ?, ?, 0, ?, 1, ?, ?, 0)')
      .bind(code, String(b.name || '').slice(0, 80), Math.round(gb * GB), days > 0 ? now + days * DAY : 0, '', now)
      .run();
    return json({ user: await userByCode(env, code) });
  }
  const m = path.match(/^\/api\/admin\/users\/([A-Z0-9-]+)$/);
  if (m) {
    const code = m[1];
    const u = await userByCode(env, code);
    if (!u) return json({ error: 'not found' }, 404);
    if (request.method === 'DELETE') {
      await env.DB.prepare('DELETE FROM users WHERE code = ?').bind(code).run();
      return json({ deleted: code });
    }
    if (request.method === 'PATCH') {
      const b = (await readBody(request)) || {};
      let { name, quota_bytes, used_bytes, expires_at, enabled, device: dev } = u;
      if (typeof b.name === 'string') name = b.name.slice(0, 80);
      if (b.add_gb) quota_bytes = Math.max(0, quota_bytes + Math.round(Number(b.add_gb) * GB));
      if (b.quota_gb !== undefined) quota_bytes = Math.max(0, Math.round(Number(b.quota_gb) * GB));
      if (b.add_days) expires_at = Math.max(expires_at > now ? expires_at : now, now) + Number(b.add_days) * DAY;
      if (b.days !== undefined) expires_at = Number(b.days) > 0 ? now + Number(b.days) * DAY : 0;
      if (b.reset_usage) used_bytes = 0;
      if (b.enabled !== undefined) enabled = b.enabled ? 1 : 0;
      if (b.free_device) dev = '';
      await env.DB.prepare('UPDATE users SET name = ?, quota_bytes = ?, used_bytes = ?, expires_at = ?, enabled = ?, device = ? WHERE code = ?')
        .bind(name, quota_bytes, used_bytes, expires_at, enabled, dev, code)
        .run();
      return json({ user: await userByCode(env, code) });
    }
  }
  return json({ error: 'not found' }, 404);
}

// ---------------------------------------------------------------- entry

export async function handle(request, env) {
  const url = new URL(request.url);
  const path = url.pathname;
  if (path === '/' || path === '/index.html') {
    return new Response(PANEL_HTML, {
      headers: {
        'content-type': 'text/html; charset=utf-8',
        'content-security-policy': "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'",
        'x-frame-options': 'DENY',
        ...SECURITY_HEADERS,
      },
    });
  }
  if (path === '/api/health') return json({ ok: true, service: 'lolo-vpn-panel', version: 2, features: ['shared-account', 'access-codes'] }, 200, { 'access-control-allow-origin': '*' });
  try {
    await ensureSchema(env);
    if (path === '/api/client/info' && request.method === 'GET') return clientInfo(env);
    if (request.method === 'POST' && (path === '/api/client/pass' || path === '/api/client/usage')) {
      return client(request, env, path);
    }
    if (request.method === 'POST' && path === '/api/client/check') return legacyCheck(request, env);
    if (path.startsWith('/api/admin/')) return admin(request, env, path);
  } catch (e) {
    return json({ ok: false, reason: 'panel_error', error: String(e && e.message ? e.message : e) }, 500);
  }
  return json({ error: 'not found' }, 404);
}

export async function scheduled(env) {
  await ensureSchema(env);
  const now = Date.now();
  await env.DB.prepare('DELETE FROM ratelimit WHERE win < ?').bind(Math.floor(now / DAY) - 2).run();
  await env.DB.prepare('DELETE FROM sessions WHERE expires_at < ?').bind(now).run();
  if (!(await getSetting(env, 'link'))) return;
  // Keep a pass ready, so an app asking rarely waits on Mozilla.
  try {
    if ((await getPassSharing(env)) === 'shared') {
      const p = await getSealed(env, 'pass');
      const online = await env.DB.prepare('SELECT COUNT(*) AS n FROM devices WHERE last_seen > ?').bind(now - 30 * MIN).first();
      if (online && online.n > 0 && (!p || p.expires_at - now < PASS_PREMINT_LEFT)) await sharedPass(env, 'pass', PASS_PREMINT_LEFT);
    }
    const q = await getQuota(env);
    if (!q || now - (q.at || 0) > 30 * MIN) await readQuota(env);
  } catch {
    // noted in state by mintPass; the next request retries
  }
}

export default {
  fetch: (request, env) => handle(request, env),
  scheduled: (_event, env, ctx) => ctx.waitUntil(scheduled(env)),
};

// ---------------------------------------------------------------- the panel page

const PANEL_HTML = `<!doctype html>
<html lang="fa" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LOLO VPN · Panel</title>
<style>
:root{--g:#00e676;--g2:#00c853;--bg:#050806;--card:#0d1410;--line:#1b2a20;--t:#e8f5e9;--m:#8aa894;--bad:#ff5252;--warn:#ffb300}
*{box-sizing:border-box}
body{margin:0;background:radial-gradient(circle at 80% -10%,#0f3d22 0,transparent 45%),var(--bg);color:var(--t);font-family:Vazirmatn,Tahoma,system-ui,sans-serif;min-height:100vh}
header{display:flex;align-items:center;justify-content:space-between;padding:18px 24px;border-bottom:1px solid var(--line);gap:12px;flex-wrap:wrap}
.logo{display:flex;align-items:center;gap:10px;font-weight:800;font-size:20px;letter-spacing:.5px}
.logo b{color:var(--g);text-shadow:0 0 18px rgba(0,230,118,.6)}
main{max-width:1150px;margin:0 auto;padding:24px}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:18px;margin-bottom:18px}
h2{margin:0 0 14px;font-size:16px;color:var(--g)}
h3{margin:14px 0 8px;font-size:14px}
input,select,textarea{background:#07100a;border:1px solid var(--line);color:var(--t);border-radius:10px;padding:10px 12px;font:inherit;width:100%}
textarea{font-family:ui-monospace,Consolas,monospace;direction:ltr;min-height:70px}
input:focus,textarea:focus{outline:none;border-color:var(--g);box-shadow:0 0 0 3px rgba(0,230,118,.15)}
button{background:var(--g);color:#02140a;border:0;border-radius:10px;padding:10px 16px;font:inherit;font-weight:700;cursor:pointer}
button.ghost{background:transparent;color:var(--g);border:1px solid var(--line)}
button.danger{background:transparent;color:var(--bad);border:1px solid #3a1515}
button:hover{filter:brightness(1.1)}
.row{display:grid;grid-template-columns:2fr 1fr 1fr auto;gap:10px;align-items:end}
.grid2{display:grid;grid-template-columns:1fr 1fr;gap:18px}
.grid4{display:grid;grid-template-columns:repeat(4,1fr);gap:10px}
label{font-size:12px;color:var(--m);display:block;margin-bottom:6px}
.stats{display:grid;grid-template-columns:repeat(4,1fr);gap:12px;margin-bottom:18px}
.stat{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:14px}
.stat .n{font-size:22px;font-weight:800;color:var(--g)}
.stat .l{font-size:12px;color:var(--m)}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{padding:9px 7px;border-bottom:1px solid var(--line);vertical-align:middle;text-align:start}
th{color:var(--m);font-weight:500;font-size:12px}
.mono{font-family:ui-monospace,Consolas,monospace;direction:ltr;unicode-bidi:embed}
.code{font-family:ui-monospace,Consolas,monospace;direction:ltr;display:inline-block;background:#07100a;border:1px solid var(--line);padding:4px 8px;border-radius:8px;cursor:pointer}
.bar{height:8px;background:#132018;border-radius:6px;overflow:hidden;margin-top:6px;min-width:110px}
.bar i{display:block;height:100%;background:linear-gradient(90deg,var(--g2),var(--g))}
.bar.low i{background:linear-gradient(90deg,#ff8a00,var(--bad))}
.pill{font-size:12px;padding:3px 8px;border-radius:20px;border:1px solid var(--line);white-space:nowrap}
.ok{color:var(--g);border-color:#124d2b}.bad{color:var(--bad);border-color:#4d1212}.warn{color:var(--warn);border-color:#4d3a12}
.actions{display:flex;gap:6px;flex-wrap:wrap}
.actions button{padding:6px 10px;font-size:12px}
.seg{display:inline-flex;border:1px solid var(--line);border-radius:12px;overflow:hidden}
.seg button{background:transparent;color:var(--m);border-radius:0;padding:9px 14px}
.seg button.on{background:var(--g);color:#02140a}
#login{max-width:400px;margin:12vh auto}
.muted{color:var(--m);font-size:12px}
ol.steps{margin:6px 0 0;padding-inline-start:20px;color:var(--m);font-size:13px;line-height:1.9}
details summary{cursor:pointer;color:var(--g);font-size:13px;margin-top:10px}
.toast{position:fixed;bottom:20px;left:50%;transform:translateX(-50%);background:var(--g);color:#02140a;padding:10px 18px;border-radius:12px;font-weight:700;display:none;z-index:9}
@media(max-width:820px){.row,.grid2,.grid4{grid-template-columns:1fr}.stats{grid-template-columns:1fr 1fr}.hide-s{display:none}}
</style>
</head>
<body>
<header><div class="logo">🛡️ <span><b>LOLO</b> VPN</span> <span class="muted" data-i="panel"></span></div>
<div class="actions"><button class="ghost" onclick="setLang(lang==='fa'?'en':'fa')" id="langBtn">English</button><button class="ghost" id="outBtn" style="display:none" onclick="logout()" data-i="logout"></button></div></header>

<div id="login" class="card">
  <h2 id="ltitle" data-i="signin"></h2>
  <p id="lhint" class="muted" style="display:none" data-i="firstHint"></p>
  <label data-i="password"></label>
  <input id="pw" type="password" autocomplete="current-password" onkeydown="if(event.key==='Enter')signIn()">
  <div style="height:12px"></div>
  <button onclick="signIn()" style="width:100%" data-i="enter"></button>
  <p id="lerr" class="muted" style="color:var(--bad)"></p>
</div>

<main id="app" style="display:none">
  <div class="stats">
    <div class="stat"><div class="n" id="sLeft">—</div><div class="l" data-i="sharedLeft"></div></div>
    <div class="stat"><div class="n" id="sDevices">0</div><div class="l" data-i="devices"></div></div>
    <div class="stat"><div class="n" id="sOnline">0</div><div class="l" data-i="online"></div></div>
    <div class="stat"><div class="n" id="sToday">0</div><div class="l" data-i="today"></div></div>
  </div>

  <div class="grid2">
    <div class="card">
      <h2 data-i="account"></h2>
      <div id="acct"></div>
      <div class="bar" id="qbar" style="display:none"><i></i></div>
      <p class="muted" id="qtext"></p>
      <p class="muted" id="lastErr" style="color:var(--warn)"></p>
      <div class="actions" id="acctBtns"></div>
      <h3 data-i="howLink"></h3>
      <ol class="steps"><li data-i="step1"></li><li data-i="step2"></li><li data-i="step3"></li><li data-i="step4"></li></ol>
      <details><summary data-i="pasteTitle"></summary>
        <p class="muted" data-i="pasteHint"></p>
        <textarea id="rt" placeholder="refresh token"></textarea>
        <div style="height:8px"></div>
        <input id="rtEmail" placeholder="email (optional)">
        <div style="height:8px"></div>
        <button onclick="linkPaste()" data-i="link"></button>
      </details>
    </div>

    <div class="card">
      <h2 data-i="access"></h2>
      <div class="seg" id="modeSeg"><button data-m="open" onclick="setMode('open')" data-i="modeOpen"></button><button data-m="code" onclick="setMode('code')" data-i="modeCode"></button></div>
      <p class="muted" id="modeHint"></p>
      <h3 data-i="limits"></h3>
      <div class="grid4" id="limitsBox"></div>
      <div style="height:10px"></div>
      <label data-i="sharing"></label>
      <select id="sharing"><option value="shared" data-i="sharingShared"></option><option value="per_device" data-i="sharingPer"></option></select>
      <div style="height:10px"></div>
      <button onclick="saveLimits()" data-i="save"></button>
    </div>
  </div>

  <div class="card">
    <h2 data-i="devices"></h2>
    <input id="dq" data-ip="search" oninput="renderDevices()">
    <div style="height:10px"></div>
    <div style="overflow-x:auto"><table>
      <thead><tr><th data-i="device"></th><th data-i="todayUse"></th><th data-i="monthUse"></th><th class="hide-s" data-i="lastSeen"></th><th data-i="status"></th><th></th></tr></thead>
      <tbody id="drows"></tbody>
    </table></div>
  </div>

  <div class="card">
    <h2 data-i="codes"></h2>
    <div class="row">
      <div><label data-i="name"></label><input id="nName"></div>
      <div><label data-i="quotaGb"></label><input id="nGb" type="number" min="0" step="0.5" value="10"></div>
      <div><label data-i="days"></label><input id="nDays" type="number" min="0" value="30"></div>
      <div><button onclick="createUser()" data-i="create"></button></div>
    </div>
    <div style="height:12px"></div>
    <div style="overflow-x:auto"><table>
      <thead><tr><th data-i="name"></th><th data-i="code"></th><th data-i="use"></th><th data-i="expiry"></th><th data-i="status"></th><th></th></tr></thead>
      <tbody id="rows"></tbody>
    </table></div>
  </div>

  <div class="card">
    <h2 data-i="tools"></h2>
    <div class="actions"><button class="ghost" onclick="probe()" data-i="probe"></button><button class="ghost" onclick="changePw()" data-i="changePw"></button></div>
    <pre id="probeOut" class="mono muted" style="white-space:pre-wrap"></pre>
  </div>
</main>
<div class="toast" id="toast"></div>
<script>
const T={fa:{panel:'پنل مدیریت',logout:'خروج',signin:'ورود به پنل مدیریت',firstHint:'اولین ورود: یک رمز مدیر انتخاب کن (حداقل ۸ کاراکتر). فقط یک بار پرسیده می‌شود.',password:'رمز مدیر',enter:'ورود',makePw:'ساخت رمز مدیر',
sharedLeft:'حجم باقی‌ماندهٔ حساب مشترک',devices:'دستگاه‌ها',online:'آنلاین (۱۰ دقیقه)',today:'مصرف امروز',account:'حساب Firefox مشترک',
notLinked:'هنوز حسابی وصل نشده. تا وقتی وصل نکنی، کاربران بدون حساب نمی‌توانند وصل شوند.',linkedAs:'وصل‌شده:',linkedAt:'از',
howLink:'وصل کردن حساب (یک بار)',step1:'در اپ LOLO VPN خودت با حساب Firefox خودت وارد شو (صفحهٔ حساب‌ها).',step2:'در همان صفحه، روی کارت «اتصال LOLO» دکمهٔ «اشتراک حسابم از طریق پنل» را بزن.',step3:'حساب را انتخاب کن و رمز مدیر همین پنل را وارد کن.',step4:'این صفحه را تازه کن: باید «وصل‌شده» و حجم باقی‌مانده را ببینی.',
pasteTitle:'روش دستی (پیشرفته): چسباندن refresh token',pasteHint:'فقط اگر روش اپ کار نکرد. این توکن مثل رمز حساب است؛ جای دیگری نگذارش.',link:'وصل کردن',unlink:'قطع حساب',refreshQ:'خواندن حجم',testMint:'آزمایش ساخت پاس',
access:'دسترسی',modeOpen:'باز برای همه',modeCode:'فقط با کد دسترسی',modeOpenHint:'هر کسی اپ را نصب کند، بدون حساب و بدون کد وصل می‌شود (با محدودیت‌های پایین).',modeCodeHint:'فقط کسانی که کد دسترسی معتبر دارند وصل می‌شوند (بخش کدها).',
limits:'محدودیت‌ها (۰ = بدون محدودیت)',device_daily_gb:'سقف روزانه هر دستگاه (GB)',device_monthly_gb:'سقف ماهانه هر دستگاه (GB)',pass_per_device_hour:'درخواست پاس هر دستگاه در ساعت',pass_per_ip_hour:'درخواست پاس هر IP در ساعت',pass_global_minute:'کل درخواست‌ها در دقیقه',usage_per_device_hour:'گزارش مصرف هر دستگاه در ساعت',new_devices_per_ip_day:'دستگاه جدید از هر IP در روز',max_devices:'حداکثر تعداد دستگاه',
sharing:'پاس موزیلا',sharingShared:'یک پاس برای همه (درخواست کمتر به موزیلا)',sharingPer:'پاس جدا برای هر دستگاه',save:'ذخیره',saved:'ذخیره شد',
search:'جستجو با نام، شناسه یا IP',device:'دستگاه',todayUse:'امروز',monthUse:'این ماه',lastSeen:'آخرین بار',status:'وضعیت',active:'فعال',blocked:'مسدود',block:'مسدود کردن',unblock:'رفع مسدودی',caps:'سقف',rename:'نام',reset:'صفر مصرف',del:'حذف',
codes:'کدهای دسترسی',name:'نام',quotaGb:'حجم (GB، ۰ = نامحدود)',days:'مدت (روز، ۰ = همیشه)',create:'ساخت',code:'کد',use:'مصرف',expiry:'انقضا',never:'همیشه',expired:'منقضی',dayU:'روز',off:'غیرفعال',on:'فعال',addGb:'+حجم',addDays:'+روز',freeDev:'آزاد کردن دستگاه',noCodes:'هنوز کدی نساختی.',noDevices:'هنوز دستگاهی وصل نشده.',
tools:'ابزارها',probe:'آزمایش دسترسی به موزیلا',changePw:'تغییر رمز مدیر',wrongPw:'رمز اشتباه است',tooShort:'رمز باید حداقل ۸ کاراکتر باشد',copied:'کپی شد',unlimited:'نامحدود',of:'از',resets:'شروع دوباره:',
askDaily:'سقف روزانه این دستگاه به گیگابایت (خالی = پیش‌فرض پنل، ۰ = بدون سقف)',askMonthly:'سقف ماهانه به گیگابایت (خالی = پیش‌فرض پنل، ۰ = بدون سقف)',askName:'نام این دستگاه',sure:'مطمئنی؟',lastError:'آخرین خطا:',exhausted:'حجم ماهانهٔ حساب مشترک تمام شده؛ کاربران تا شروع دوباره وصل نمی‌شوند.'},
en:{panel:'Admin panel',logout:'Sign out',signin:'Sign in to the panel',firstHint:'First visit: choose an admin password (8+ characters). You are asked only once.',password:'Admin password',enter:'Sign in',makePw:'Create admin password',
sharedLeft:'Shared account data left',devices:'Devices',online:'Online (10 min)',today:'Used today',account:'Shared Firefox Account',
notLinked:'No account linked yet. Until you link one, people without an account cannot connect.',linkedAs:'Linked:',linkedAt:'since',
howLink:'Link your account (once)',step1:'In your own LOLO VPN app, sign in with your Firefox Account (Accounts page).',step2:'On that page, in the "LOLO connection" card, press "Share my account through the panel".',step3:'Pick the account and type this panel\\'s admin password.',step4:'Reload this page: it shows "Linked" and the data left.',
pasteTitle:'Manual (advanced): paste a refresh token',pasteHint:'Only if the app way does not work. The token is as good as the account password; keep it nowhere else.',link:'Link',unlink:'Unlink account',refreshQ:'Read data left',testMint:'Test a pass',
access:'Access',modeOpen:'Open to everyone',modeCode:'Access code required',modeOpenHint:'Anyone who installs the app connects with no account and no code (within the limits below).',modeCodeHint:'Only people with a valid access code connect (Access codes below).',
limits:'Limits (0 = none)',device_daily_gb:'Daily cap per device (GB)',device_monthly_gb:'Monthly cap per device (GB)',pass_per_device_hour:'Pass requests per device / hour',pass_per_ip_hour:'Pass requests per IP / hour',pass_global_minute:'All requests / minute',usage_per_device_hour:'Usage reports per device / hour',new_devices_per_ip_day:'New devices per IP / day',max_devices:'Maximum devices',
sharing:'Mozilla pass',sharingShared:'One pass for everyone (fewer Mozilla requests)',sharingPer:'A pass per device',save:'Save',saved:'Saved',
search:'Search by name, id or IP',device:'Device',todayUse:'Today',monthUse:'This month',lastSeen:'Last seen',status:'Status',active:'Active',blocked:'Blocked',block:'Block',unblock:'Unblock',caps:'Caps',rename:'Name',reset:'Reset use',del:'Delete',
codes:'Access codes',name:'Name',quotaGb:'Data (GB, 0 = unlimited)',days:'Days (0 = forever)',create:'Create',code:'Code',use:'Used',expiry:'Expiry',never:'Never',expired:'Expired',dayU:'days',off:'Off',on:'On',addGb:'+GB',addDays:'+days',freeDev:'Free device',noCodes:'No codes yet.',noDevices:'No device has connected yet.',
tools:'Tools',probe:'Test reaching Mozilla',changePw:'Change admin password',wrongPw:'Wrong password',tooShort:'At least 8 characters',copied:'Copied',unlimited:'unlimited',of:'of',resets:'Resets:',
askDaily:'Daily cap for this device in GB (empty = panel default, 0 = none)',askMonthly:'Monthly cap in GB (empty = panel default, 0 = none)',askName:'Name for this device',sure:'Are you sure?',lastError:'Last error:',exhausted:'The shared account used its monthly data; nobody connects until it resets.'}};
let lang=localStorage.getItem('lolo-lang')||'fa';
let session=localStorage.getItem('lolo-session')||'';
let users=[],devices=[],ov=null,setupNeeded=false;
const t=(k)=>(T[lang]&&T[lang][k])||T.en[k]||k;
const GB=1024**3;
const num=(n)=>Number(n).toLocaleString(lang==='fa'?'fa-IR':'en-US');
const size=(b)=>b>=GB?num((b/GB).toFixed(2))+' GB':num((b/1048576).toFixed(0))+' MB';
const when=(ms)=>ms?new Date(ms).toLocaleString(lang==='fa'?'fa-IR':'en-GB'):'—';
function setLang(l){lang=l;localStorage.setItem('lolo-lang',l);document.documentElement.lang=l;document.documentElement.dir=l==='fa'?'rtl':'ltr';
 document.querySelectorAll('[data-i]').forEach(e=>e.textContent=t(e.dataset.i));document.querySelectorAll('[data-ip]').forEach(e=>e.placeholder=t(e.dataset.ip));
 document.getElementById('langBtn').textContent=l==='fa'?'English':'فارسی';if(setupNeeded)document.getElementById('ltitle').textContent=t('makePw');if(ov)renderAll()}
function toast(s){const e=document.getElementById('toast');e.textContent=s;e.style.display='block';setTimeout(()=>e.style.display='none',2200)}
function esc(s){return String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))}
async function api(path,method='GET',body){
 const r=await fetch(path,{method,headers:{'content-type':'application/json','authorization':'Bearer '+session},body:body?JSON.stringify(body):undefined});
 if(r.status===401){localStorage.removeItem('lolo-session');session='';show(false);throw new Error('401')}
 const d=await r.json().catch(()=>({}));if(!r.ok&&d.error)toast(d.error);return d}
function show(on){document.getElementById('login').style.display=on?'none':'block';document.getElementById('app').style.display=on?'block':'none';document.getElementById('outBtn').style.display=on?'':'none'}
fetch('/api/admin/setup').then(r=>r.json()).then(d=>{setupNeeded=!!d.needed;if(setupNeeded){document.getElementById('ltitle').textContent=t('makePw');document.getElementById('lhint').style.display='block'}}).catch(()=>{});
async function signIn(){const pw=document.getElementById('pw').value;const err=document.getElementById('lerr');err.textContent='';
 const r=await fetch(setupNeeded?'/api/admin/setup':'/api/admin/login',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({password:pw})});
 const d=await r.json().catch(()=>({}));if(!r.ok||!d.session){err.textContent=r.status===400?t('tooShort'):(d.error||t('wrongPw'));return}
 setupNeeded=false;session=d.session;localStorage.setItem('lolo-session',session);document.getElementById('pw').value='';await load();show(true)}
async function logout(){await api('/api/admin/logout','POST').catch(()=>{});localStorage.removeItem('lolo-session');session='';show(false)}
async function load(){const [o,dv,us]=await Promise.all([api('/api/admin/overview'),api('/api/admin/devices'),api('/api/admin/users')]);ov=o;devices=dv.devices||[];users=us.users||[];renderAll()}
function renderAll(){renderAccount();renderAccess();renderDevices();renderUsers()}
function renderAccount(){const q=ov.quota;const a=document.getElementById('acct');
 a.innerHTML=ov.linked?'<span class="pill ok">'+t('linkedAs')+'</span> <b class="mono">'+esc(ov.linked.email||'Firefox Account')+'</b> <span class="muted">'+t('linkedAt')+' '+when(ov.linked.linked_at)+'</span>':'<span class="pill warn">'+t('notLinked')+'</span>';
 const bar=document.getElementById('qbar');const qt=document.getElementById('qtext');
 if(q&&!q.unlimited&&q.limit_bytes>0){const pct=Math.max(0,Math.min(100,q.remaining_bytes/q.limit_bytes*100));bar.style.display='block';bar.className='bar'+(pct<15?' low':'');bar.firstChild.style.width=pct+'%';
  qt.textContent=size(q.remaining_bytes)+' '+t('of')+' '+size(q.limit_bytes)+(q.reset_at?' · '+t('resets')+' '+when(q.reset_at):'')+(q.remaining_bytes<=0?' · '+t('exhausted'):'');
  document.getElementById('sLeft').textContent=size(q.remaining_bytes)}
 else{bar.style.display='none';qt.textContent=q&&q.unlimited?t('unlimited'):'';document.getElementById('sLeft').textContent=q&&q.unlimited?'∞':'—'}
 document.getElementById('lastErr').textContent=ov.state.last_error?t('lastError')+' '+ov.state.last_error+' ('+when(ov.state.last_error_at)+')':'';
 document.getElementById('acctBtns').innerHTML=ov.linked?'<button class="ghost" onclick="readQ()">'+t('refreshQ')+'</button><button class="ghost" onclick="testMint()">'+t('testMint')+'</button><button class="danger" onclick="unlink()">'+t('unlink')+'</button>':'';
 document.getElementById('sDevices').textContent=num(ov.counts.devices);document.getElementById('sOnline').textContent=num(ov.counts.online);document.getElementById('sToday').textContent=size(ov.counts.day_bytes)}
function renderAccess(){document.querySelectorAll('#modeSeg button').forEach(b=>b.classList.toggle('on',b.dataset.m===ov.mode));document.getElementById('modeHint').textContent=t(ov.mode==='code'?'modeCodeHint':'modeOpenHint');
 const box=document.getElementById('limitsBox');box.innerHTML=Object.keys(ov.limits).map(k=>'<div><label>'+esc(t(k))+'</label><input type="number" min="0" step="any" id="lim_'+k+'" value="'+esc(ov.limits[k])+'"></div>').join('');document.getElementById('sharing').value=ov.pass_sharing}
async function setMode(m){ov=await api('/api/admin/settings','POST',{mode:m});renderAccess();toast(t('saved'))}
async function saveLimits(){const limits={};for(const k of Object.keys(ov.limits))limits[k]=document.getElementById('lim_'+k).value;ov=await api('/api/admin/settings','POST',{limits,pass_sharing:document.getElementById('sharing').value});renderAll();toast(t('saved'))}
async function linkPaste(){const d=await api('/api/admin/link','POST',{refresh_token:document.getElementById('rt').value,email:document.getElementById('rtEmail').value,source:'panel'});if(d.ok){document.getElementById('rt').value='';toast(t('saved'));load()}}
async function unlink(){if(!confirm(t('sure')))return;await api('/api/admin/unlink','POST');load()}
async function readQ(){await api('/api/admin/quota','POST');load()}
async function testMint(){const d=await api('/api/admin/test-mint','POST');toast(d.ok?'OK · '+when(d.expires_at):(d.error||'error'));load()}
async function probe(){const d=await api('/api/admin/probe','POST');document.getElementById('probeOut').textContent=JSON.stringify(d.probe,null,1)}
async function changePw(){const o=prompt(t('password'));if(!o)return;const n=prompt(t('firstHint'));if(!n)return;const d=await api('/api/admin/password','POST',{old:o,new:n});if(d.session){session=d.session;localStorage.setItem('lolo-session',session);toast(t('saved'))}}
function renderDevices(){const q=document.getElementById('dq').value.trim().toLowerCase();const now=Date.now();
 document.getElementById('drows').innerHTML=devices.filter(d=>!q||(d.name+' '+d.id+' '+d.ip+' '+d.code).toLowerCase().includes(q)).map(d=>{
  const capD=d.cap_daily_bytes>0?' / '+size(d.cap_daily_bytes):'';const capM=d.cap_monthly_bytes>0?' / '+size(d.cap_monthly_bytes):'';
  const online=now-d.last_seen<600000;
  const st=d.blocked?'<span class="pill bad">'+t('blocked')+'</span>':'<span class="pill '+(online?'ok':'')+'">'+(online?'● ':'')+t('active')+'</span>';
  return '<tr><td><b>'+esc(d.name||'—')+'</b><div class="muted mono">'+esc(d.id.slice(0,12))+' · '+esc(d.platform)+' '+esc(d.version)+(d.code?' · '+esc(d.code):'')+'</div><div class="muted mono">'+esc(d.ip)+' '+esc(d.country)+'</div></td>'+
  '<td>'+size(d.day_bytes)+capD+'</td><td>'+size(d.month_bytes)+capM+'</td><td class="hide-s muted">'+when(d.last_seen)+'</td><td>'+st+'</td>'+
  '<td><div class="actions"><button class="ghost" onclick="devEdit(\\''+d.id+'\\',{blocked:'+(!d.blocked)+'})">'+t(d.blocked?'unblock':'block')+'</button>'+
  '<button class="ghost" onclick="devCaps(\\''+d.id+'\\')">'+t('caps')+'</button><button class="ghost" onclick="devName(\\''+d.id+'\\')">'+t('rename')+'</button>'+
  '<button class="ghost" onclick="devEdit(\\''+d.id+'\\',{reset_usage:true})">'+t('reset')+'</button><button class="danger" onclick="devDel(\\''+d.id+'\\')">'+t('del')+'</button></div></td></tr>'}).join('')||'<tr><td colspan="6" class="muted">'+t('noDevices')+'</td></tr>'}
async function devEdit(id,b){await api('/api/admin/devices/'+id,'PATCH',b);await load();toast(t('saved'))}
async function devCaps(id){const dd=prompt(t('askDaily'));if(dd===null)return;const mm=prompt(t('askMonthly'));if(mm===null)return;devEdit(id,{cap_daily_gb:dd===''?null:dd,cap_monthly_gb:mm===''?null:mm})}
async function devName(id){const n=prompt(t('askName'));if(n!==null)devEdit(id,{name:n})}
async function devDel(id){if(!confirm(t('sure')))return;await api('/api/admin/devices/'+id,'DELETE');load()}
function renderUsers(){const now=Date.now();
 document.getElementById('rows').innerHTML=users.map(u=>{const pct=u.quota_bytes>0?Math.min(100,u.used_bytes/u.quota_bytes*100):0;
  const quota=u.quota_bytes>0?size(u.used_bytes)+' '+t('of')+' '+size(u.quota_bytes):size(u.used_bytes)+' ('+t('unlimited')+')';
  const exp=u.expires_at>0?(u.expires_at<now?t('expired'):num(Math.ceil((u.expires_at-now)/86400000))+' '+t('dayU')):t('never');
  const st=u.status.ok?'<span class="pill ok">'+t('on')+'</span>':'<span class="pill '+(u.status.reason==='code_disabled'?'warn':'bad')+'">'+esc(u.status.message)+'</span>';
  return '<tr><td>'+esc(u.name||'—')+'</td><td><span class="code" onclick="copy(\\''+u.code+'\\')">'+u.code+'</span></td><td>'+quota+(u.quota_bytes>0?'<div class="bar"><i style="width:'+pct+'%"></i></div>':'')+'</td><td>'+exp+'</td><td>'+st+'</td>'+
  '<td><div class="actions"><button class="ghost" onclick="edit(\\''+u.code+'\\',{add_gb:prompt(\\'GB\\',\\'10\\')})">'+t('addGb')+'</button><button class="ghost" onclick="edit(\\''+u.code+'\\',{add_days:prompt(t(\\'days\\'),\\'30\\')})">'+t('addDays')+'</button>'+
  '<button class="ghost" onclick="edit(\\''+u.code+'\\',{reset_usage:true})">'+t('reset')+'</button><button class="ghost" onclick="edit(\\''+u.code+'\\',{free_device:true})">'+t('freeDev')+'</button>'+
  '<button class="ghost" onclick="edit(\\''+u.code+'\\',{enabled:'+(u.enabled?'false':'true')+'})">'+t(u.enabled?'off':'on')+'</button><button class="danger" onclick="del(\\''+u.code+'\\')">'+t('del')+'</button></div></td></tr>'}).join('')||'<tr><td colspan="6" class="muted">'+t('noCodes')+'</td></tr>'}
async function createUser(){const d=await api('/api/admin/users','POST',{name:document.getElementById('nName').value,quota_gb:document.getElementById('nGb').value,days:document.getElementById('nDays').value});document.getElementById('nName').value='';await load();if(d.user)copy(d.user.code)}
async function edit(code,body){for(const k in body){if(body[k]===null)return}await api('/api/admin/users/'+code,'PATCH',body);await load();toast(t('saved'))}
async function del(code){if(!confirm(t('sure')))return;await api('/api/admin/users/'+code,'DELETE');await load()}
function copy(s){navigator.clipboard.writeText(s);toast(t('copied')+': '+s)}
setLang(lang);
if(session){load().then(()=>show(true)).catch(()=>show(false))}
setInterval(()=>{if(document.getElementById('app').style.display==='block')load().catch(()=>{})},30000);
</script>
</body>
</html>`;
