// Tests for panel/worker.js: `node --test panel/worker.test.mjs` (Node 22+).
// D1 is stood in for by node:sqlite; Mozilla by a mocked fetch.
import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import * as W from './worker.js';

function fakeD1() {
  const db = new DatabaseSync(':memory:');
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    run: async () => {
      const r = db.prepare(sql).run(...args);
      return { meta: { changes: Number(r.changes) } };
    },
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
  });
  return { prepare: (sql) => stmt(sql), _db: db };
}

const b64u = (s) => Buffer.from(s).toString('base64url');
const jwt = (exp, nbf) => b64u('{"alg":"none"}') + '.' + b64u(JSON.stringify({ sub: 'x', exp, nbf, iat: nbf })) + '.sig';

// mozilla returns a fetch that plays Firefox Accounts and Guardian.
function mozilla(opts = {}) {
  const calls = [];
  const state = { remaining: opts.remaining ?? 40 * 1024 ** 3, minted: 0 };
  const f = async (url, init = {}) => {
    const u = String(url);
    calls.push({ url: u, method: init.method || 'GET', headers: init.headers || {} });
    if (u.includes('/oauth/token') || u.endsWith('/v1/token')) {
      const body = JSON.parse(init.body);
      if (opts.refreshRefused || body.refresh_token !== 'R'.repeat(64)) return new Response(JSON.stringify({ errno: 110 }), { status: 400 });
      return new Response(JSON.stringify({ access_token: 'A-' + calls.length, expires_in: 3600 }), { status: 200 });
    }
    if (u.endsWith('/api/v1/fpn/token')) {
      const auth = (init.headers || {}).authorization || '';
      if (!auth.startsWith('Bearer A-')) return new Response('', { status: 401 });
      const headers = { 'x-quota-limit': String(50 * 1024 ** 3), 'x-quota-remaining': String(state.remaining), 'x-quota-reset': '2027-01-01T00:00:00Z' };
      if (state.remaining <= 0) return new Response('', { status: 429, headers });
      if (init.method === 'HEAD') return new Response(null, { status: 200, headers });
      state.minted++;
      const now = Math.floor(Date.now() / 1000);
      return new Response(JSON.stringify({ token: jwt(now + 3600, now) }), { status: 200, headers });
    }
    return new Response('nope', { status: 404 });
  };
  return { f, calls, state };
}

function req(path, { method = 'GET', body, headers = {}, ip = '1.2.3.4' } = {}) {
  return new Request('https://panel.test' + path, {
    method,
    headers: { 'content-type': 'application/json', 'cf-connecting-ip': ip, ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

async function setup(moz = mozilla()) {
  W.resetSchemaCache();
  globalThis.fetch = moz.f;
  const env = { DB: fakeD1() };
  const call = async (path, o) => {
    const r = await W.handle(req(path, o), env);
    return { status: r.status, body: await r.json() };
  };
  // admin password + session
  const s = await call('/api/admin/setup', { method: 'POST', body: { password: 'secret-pass' } });
  assert.equal(s.status, 200);
  const auth = { authorization: 'Bearer ' + s.body.session };
  return { env, call, auth, moz };
}

const DEV = 'ab'.repeat(16);

test('pass without a linked account says not_linked', async () => {
  const { call } = await setup();
  const r = await call('/api/client/pass', { method: 'POST', body: { device: DEV } });
  assert.equal(r.status, 200);
  assert.equal(r.body.ok, false);
  assert.equal(r.body.reason, 'not_linked');
  assert.equal(r.body.token, undefined);
});

test('health and info answer', async () => {
  const { call } = await setup();
  assert.equal((await call('/api/health')).body.ok, true);
  const info = await call('/api/client/info');
  assert.deepEqual([info.body.mode, info.body.linked], ['open', false]);
});

test('link from the app with the admin password, then passes; the refresh token never leaves', async () => {
  const { call, auth, env, moz } = await setup();
  const bad = await call('/api/admin/link', { method: 'POST', body: { password: 'wrong-pass', refresh_token: 'R'.repeat(64) } });
  assert.equal(bad.status, 401);
  const l = await call('/api/admin/link', { method: 'POST', body: { password: 'secret-pass', refresh_token: 'R'.repeat(64), email: 'owner@example.com', source: 'app' } });
  assert.equal(l.status, 200, JSON.stringify(l.body));
  assert.equal(l.body.ok, true);
  assert.equal(l.body.quota.limit_bytes, 50 * 1024 ** 3);
  // Stored sealed, not in clear.
  const raw = env.DB._db.prepare("SELECT v FROM settings WHERE k = 'link'").get().v;
  assert.ok(raw.startsWith('v1.') && !raw.includes('RRRR'));

  const p1 = await call('/api/client/pass', { method: 'POST', body: { device: DEV, platform: 'android', version: '1.0.33' } });
  assert.equal(p1.body.ok, true, JSON.stringify(p1.body));
  assert.ok(p1.body.token.split('.').length === 3);
  assert.ok(p1.body.expires_at > Date.now() + 50 * 60 * 1000);
  assert.equal(JSON.stringify(p1.body).includes('RRRR'), false);
  // A second device gets the same cached pass: one Guardian mint.
  const p2 = await call('/api/client/pass', { method: 'POST', body: { device: 'cd'.repeat(16) } });
  assert.equal(p2.body.token, p1.body.token);
  assert.equal(moz.state.minted, 1);
  // Overview shows the account but no token.
  const ov = await call('/api/admin/overview', { headers: auth });
  assert.equal(ov.body.linked.email, 'owner@example.com');
  assert.equal(ov.body.counts.devices, 2);
  assert.equal(JSON.stringify(ov.body).includes('RRRR'), false);
  // Every Mozilla request looks like Firefox.
  assert.ok(moz.calls.every((c) => String(c.headers['user-agent'] || '').includes('Firefox/')));
});

test('a refused refresh token is not linked', async () => {
  const { call } = await setup(mozilla({ refreshRefused: true }));
  const l = await call('/api/admin/link', { method: 'POST', body: { password: 'secret-pass', refresh_token: 'R'.repeat(64) } });
  assert.equal(l.status, 400);
  assert.equal(l.body.reason, 'relink_required');
  const p = await call('/api/client/pass', { method: 'POST', body: { device: DEV } });
  assert.equal(p.body.reason, 'not_linked');
});

test('code mode needs a valid code, bound to one device', async () => {
  const { call, auth } = await setup();
  await call('/api/admin/link', { method: 'POST', headers: auth, body: { refresh_token: 'R'.repeat(64) } });
  await call('/api/admin/settings', { method: 'POST', headers: auth, body: { mode: 'code' } });
  let p = await call('/api/client/pass', { method: 'POST', body: { device: DEV } });
  assert.equal(p.body.reason, 'code_required');
  const u = await call('/api/admin/users', { method: 'POST', headers: auth, body: { name: 'Ali', quota_gb: 1, days: 30 } });
  const code = u.body.user.code;
  p = await call('/api/client/pass', { method: 'POST', body: { device: DEV, code: code.toLowerCase() } });
  assert.equal(p.body.ok, true, JSON.stringify(p.body));
  p = await call('/api/client/pass', { method: 'POST', body: { device: 'ef'.repeat(16), code } });
  assert.equal(p.body.reason, 'code_in_use');
  // Using the code's data up stops the device.
  const us = await call('/api/client/usage', { method: 'POST', body: { device: DEV, code, bytes: 2 * 1024 ** 3 } });
  assert.equal(us.body.ok, false);
  assert.equal(us.body.reason, 'code_quota');
});

test('device block and daily cap', async () => {
  const { call, auth } = await setup();
  await call('/api/admin/link', { method: 'POST', headers: auth, body: { refresh_token: 'R'.repeat(64) } });
  await call('/api/admin/settings', { method: 'POST', headers: auth, body: { limits: { device_daily_gb: 1 } } });
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: DEV } })).body.ok, true);
  let us = await call('/api/client/usage', { method: 'POST', body: { device: DEV, bytes: 600 * 1024 ** 2 } });
  assert.equal(us.body.ok, true);
  assert.equal(us.body.device.day_bytes, 600 * 1024 ** 2);
  us = await call('/api/client/usage', { method: 'POST', body: { device: DEV, bytes: 600 * 1024 ** 2 } });
  assert.equal(us.body.reason, 'device_cap_daily');
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: DEV } })).body.reason, 'device_cap_daily');
  // A per-device cap of 0 lifts it.
  await call('/api/admin/devices/' + DEV, { method: 'PATCH', headers: auth, body: { cap_daily_gb: 0 } });
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: DEV } })).body.ok, true);
  await call('/api/admin/devices/' + DEV, { method: 'PATCH', headers: auth, body: { blocked: true } });
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: DEV } })).body.reason, 'device_blocked');
  const list = await call('/api/admin/devices', { headers: auth });
  assert.equal(list.body.devices[0].blocked, true);
});

test('rate limits per device', async () => {
  const { call, auth } = await setup();
  await call('/api/admin/link', { method: 'POST', headers: auth, body: { refresh_token: 'R'.repeat(64) } });
  await call('/api/admin/settings', { method: 'POST', headers: auth, body: { limits: { pass_per_device_hour: 3 } } });
  for (let i = 0; i < 3; i++) assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: DEV } })).body.ok, true);
  const r = await call('/api/client/pass', { method: 'POST', body: { device: DEV } });
  assert.equal(r.status, 429);
  assert.equal(r.body.reason, 'rate_limited');
});

test('new devices per IP are limited', async () => {
  const { call, auth } = await setup();
  await call('/api/admin/link', { method: 'POST', headers: auth, body: { refresh_token: 'R'.repeat(64) } });
  await call('/api/admin/settings', { method: 'POST', headers: auth, body: { limits: { new_devices_per_ip_day: 2 } } });
  const ids = ['01', '02', '03'].map((x) => x.repeat(16));
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: ids[0] } })).body.ok, true);
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: ids[1] } })).body.ok, true);
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: ids[2] } })).body.reason, 'rate_limited');
});

test('shared data used up: quota', async () => {
  const moz = mozilla();
  const { call, auth } = await setup(moz);
  await call('/api/admin/link', { method: 'POST', headers: auth, body: { refresh_token: 'R'.repeat(64) } });
  moz.state.remaining = 0;
  const p = await call('/api/client/pass', { method: 'POST', body: { device: DEV } });
  assert.equal(p.body.ok, false);
  assert.equal(p.body.reason, 'quota');
  assert.equal(p.body.quota.remaining_bytes, 0);
  const ov = await call('/api/admin/overview', { headers: auth });
  assert.equal(ov.body.state.last_reason, 'quota');
});

test('admin needs a session; login is rate limited', async () => {
  const { call } = await setup();
  assert.equal((await call('/api/admin/overview')).status, 401);
  assert.equal((await call('/api/admin/overview', { headers: { authorization: 'Bearer ' + 'x'.repeat(43) } })).status, 401);
  const ok = await call('/api/admin/login', { method: 'POST', body: { password: 'secret-pass' }, ip: '9.9.9.9' });
  assert.equal(ok.status, 200);
  assert.equal((await call('/api/admin/overview', { headers: { authorization: 'Bearer ' + ok.body.session } })).status, 200);
  let last;
  for (let i = 0; i < 11; i++) last = await call('/api/admin/login', { method: 'POST', body: { password: 'nope-nope' }, ip: '8.8.8.8' });
  assert.equal(last.status, 429);
  // setup cannot be run twice
  assert.equal((await call('/api/admin/setup', { method: 'POST', body: { password: 'another-pass' } })).status, 409);
});

test('bad device ids are refused', async () => {
  const { call } = await setup();
  assert.equal((await call('/api/client/pass', { method: 'POST', body: { device: 'x' } })).status, 400);
  assert.equal((await call('/api/client/usage', { method: 'POST', body: { device: DEV } })).body.reason, 'device_unknown');
});

test('scheduled keeps a pass ready and tidies', async () => {
  const moz = mozilla();
  const { call, auth, env } = await setup(moz);
  await call('/api/admin/link', { method: 'POST', headers: auth, body: { refresh_token: 'R'.repeat(64) } });
  await call('/api/client/pass', { method: 'POST', body: { device: DEV } });
  await W.scheduled(env);
  assert.equal(moz.state.minted, 1); // the pass still has an hour
});

test('parseQuota and jwtExp', () => {
  const q = W.parseQuota(new Headers({ 'x-quota-limit': '100', 'x-quota-remaining': '40', 'x-quota-reset': '1767225600' }));
  assert.deepEqual(q, { unlimited: false, limit: 100, remaining: 40, reset: 1767225600000 });
  assert.equal(W.parseQuota(new Headers({ 'x-quota-unlimited': 'true' })).unlimited, true);
  assert.equal(W.parseQuota(new Headers({})), null);
  assert.equal(W.jwtExp(jwt(100, 50)).exp, 100000);
});
