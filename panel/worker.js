// LOLO VPN panel: a Cloudflare Worker with a D1 database (binding DB).
// The admin opens / in a browser, signs in with ADMIN_PASSWORD (a Worker
// secret), and makes access codes, each with a data limit and an expiry.
// The app asks /api/client/check with its code when it connects and
// reports what it used to /api/client/usage; it stops when the code is
// out of data, expired, or turned off.

const GB = 1024 ** 3;
const DAY = 24 * 3600 * 1000;

const json = (data, status = 200) =>
  new Response(JSON.stringify(data), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'access-control-allow-origin': '*',
      'access-control-allow-headers': 'content-type, x-admin-key',
      'access-control-allow-methods': 'GET, POST, PATCH, DELETE, OPTIONS',
    },
  });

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

function timingSafeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

// What the app is told about a code.
function status(u, now = Date.now()) {
  if (!u) return { ok: false, reason: 'invalid', message: 'کد نامعتبر است / Invalid code' };
  const remaining = u.quota_bytes > 0 ? Math.max(0, u.quota_bytes - u.used_bytes) : -1;
  const base = {
    name: u.name,
    quota_bytes: u.quota_bytes,
    used_bytes: u.used_bytes,
    remaining_bytes: remaining,
    expires_at: u.expires_at,
  };
  if (!u.enabled) return { ok: false, reason: 'disabled', message: 'این اشتراک غیرفعال شده / This code is turned off', ...base };
  if (u.expires_at > 0 && now >= u.expires_at)
    return { ok: false, reason: 'expired', message: 'اشتراک منقضی شده / This code has expired', ...base };
  if (u.quota_bytes > 0 && u.used_bytes >= u.quota_bytes)
    return { ok: false, reason: 'quota', message: 'حجم تمام شده / Out of data', ...base };
  return { ok: true, ...base };
}

async function user(env, code) {
  return env.DB.prepare('SELECT * FROM users WHERE code = ?').bind(code).first();
}

// The first device that uses a code keeps it; another device is refused
// until the admin frees the code.
async function claim(env, u, device) {
  if (!device) return true;
  if (!u.device) {
    await env.DB.prepare('UPDATE users SET device = ? WHERE code = ? AND device = ?').bind(device, u.code, '').run();
    u = await user(env, u.code);
  }
  return u.device === device;
}

async function client(request, env, path) {
  let body;
  try {
    body = await request.json();
  } catch {
    return json({ ok: false, reason: 'bad_request' }, 400);
  }
  const code = String(body.code || '').trim().toUpperCase();
  const device = String(body.device || '').slice(0, 128);
  let u = code ? await user(env, code) : null;
  if (!u) return json(status(null));
  if (!(await claim(env, u, device)))
    return json({ ok: false, reason: 'device', message: 'این کد روی دستگاه دیگری فعال است / This code is in use on another device' });
  const now = Date.now();
  if (path === '/api/client/usage') {
    const bytes = Math.max(0, Math.min(Number(body.bytes) || 0, 50 * GB));
    await env.DB.prepare('UPDATE users SET used_bytes = used_bytes + ?, last_seen = ? WHERE code = ?').bind(bytes, now, code).run();
  } else {
    await env.DB.prepare('UPDATE users SET last_seen = ? WHERE code = ?').bind(now, code).run();
  }
  u = await user(env, code);
  return json(status(u, now));
}

async function sha256(text) {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

async function adminHash(env) {
  await env.DB.prepare('CREATE TABLE IF NOT EXISTS settings (k TEXT PRIMARY KEY, v TEXT NOT NULL)').run();
  const r = await env.DB.prepare("SELECT v FROM settings WHERE k = 'admin_hash'").first();
  return r ? r.v : '';
}

async function authorized(request, env) {
  const given = request.headers.get('x-admin-key') || '';
  if (env.ADMIN_PASSWORD) return timingSafeEqual(given, env.ADMIN_PASSWORD);
  const h = await adminHash(env);
  return !!h && given.length > 0 && timingSafeEqual(await sha256('lolo-panel:' + given), h);
}

async function admin(request, env, path) {
  // First run: the owner picks the admin password once, from the panel.
  if (path === '/api/admin/setup') {
    const needed = !env.ADMIN_PASSWORD && !(await adminHash(env));
    if (request.method === 'GET') return json({ needed });
    if (request.method === 'POST') {
      if (!needed) return json({ error: 'already set' }, 409);
      const b = await request.json().catch(() => ({}));
      const pw = String(b.password || '');
      if (pw.length < 8) return json({ error: 'too short' }, 400);
      await env.DB.prepare("INSERT INTO settings (k, v) VALUES ('admin_hash', ?)").bind(await sha256('lolo-panel:' + pw)).run();
      return json({ ok: true });
    }
  }
  if (!(await authorized(request, env))) return json({ error: 'unauthorized' }, 401);
  const now = Date.now();
  if (path === '/api/admin/users' && request.method === 'GET') {
    const { results } = await env.DB.prepare('SELECT * FROM users ORDER BY created_at DESC').all();
    return json({ users: results.map((u) => ({ ...u, status: status(u, now) })) });
  }
  if (path === '/api/admin/users' && request.method === 'POST') {
    const b = await request.json().catch(() => ({}));
    const gb = Number(b.quota_gb) || 0;
    const days = Number(b.days) || 0;
    const code = newCode();
    await env.DB.prepare(
      'INSERT INTO users (code, name, quota_bytes, used_bytes, expires_at, enabled, device, created_at, last_seen) VALUES (?, ?, ?, 0, ?, 1, ?, ?, 0)',
    )
      .bind(code, String(b.name || '').slice(0, 80), Math.round(gb * GB), days > 0 ? now + days * DAY : 0, '', now)
      .run();
    return json({ user: await user(env, code) });
  }
  const m = path.match(/^\/api\/admin\/users\/([A-Z0-9-]+)$/);
  if (m) {
    const code = m[1];
    const u = await user(env, code);
    if (!u) return json({ error: 'not found' }, 404);
    if (request.method === 'DELETE') {
      await env.DB.prepare('DELETE FROM users WHERE code = ?').bind(code).run();
      return json({ deleted: code });
    }
    if (request.method === 'PATCH') {
      const b = await request.json().catch(() => ({}));
      let { name, quota_bytes, used_bytes, expires_at, enabled, device } = u;
      if (typeof b.name === 'string') name = b.name.slice(0, 80);
      if (b.add_gb) quota_bytes = Math.max(0, quota_bytes + Math.round(Number(b.add_gb) * GB));
      if (b.quota_gb !== undefined) quota_bytes = Math.max(0, Math.round(Number(b.quota_gb) * GB));
      if (b.add_days) expires_at = Math.max(expires_at > now ? expires_at : now, now) + Number(b.add_days) * DAY;
      if (b.days !== undefined) expires_at = Number(b.days) > 0 ? now + Number(b.days) * DAY : 0;
      if (b.reset_usage) used_bytes = 0;
      if (b.enabled !== undefined) enabled = b.enabled ? 1 : 0;
      if (b.free_device) device = '';
      await env.DB.prepare(
        'UPDATE users SET name = ?, quota_bytes = ?, used_bytes = ?, expires_at = ?, enabled = ?, device = ? WHERE code = ?',
      )
        .bind(name, quota_bytes, used_bytes, expires_at, enabled, device, code)
        .run();
      return json({ user: await user(env, code) });
    }
  }
  return json({ error: 'not found' }, 404);
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;
    if (request.method === 'OPTIONS') return json({});
    if (path === '/' || path === '/index.html')
      return new Response(PANEL_HTML, { headers: { 'content-type': 'text/html; charset=utf-8' } });
    if (path === '/api/health') return json({ ok: true, service: 'lolo-vpn-panel' });
    if (request.method === 'POST' && (path === '/api/client/check' || path === '/api/client/usage'))
      return client(request, env, path);
    if (path.startsWith('/api/admin/')) return admin(request, env, path);
    return json({ error: 'not found' }, 404);
  },
};

const PANEL_HTML = `<!doctype html>
<html lang="fa" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LOLO VPN · پنل مدیریت</title>
<style>
:root{--g:#00e676;--g2:#00c853;--bg:#050806;--card:#0d1410;--line:#1b2a20;--t:#e8f5e9;--m:#8aa894;--bad:#ff5252;--warn:#ffb300}
*{box-sizing:border-box}
body{margin:0;background:radial-gradient(circle at 80% -10%,#0f3d22 0,transparent 45%),var(--bg);color:var(--t);font-family:Vazirmatn,Tahoma,system-ui,sans-serif;min-height:100vh}
header{display:flex;align-items:center;justify-content:space-between;padding:20px 24px;border-bottom:1px solid var(--line)}
.logo{display:flex;align-items:center;gap:10px;font-weight:800;font-size:20px;letter-spacing:.5px}
.logo b{color:var(--g);text-shadow:0 0 18px rgba(0,230,118,.6)}
main{max-width:1100px;margin:0 auto;padding:24px}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:18px;margin-bottom:18px}
h2{margin:0 0 14px;font-size:16px;color:var(--g)}
input,select{background:#07100a;border:1px solid var(--line);color:var(--t);border-radius:10px;padding:10px 12px;font:inherit;width:100%}
input:focus{outline:none;border-color:var(--g);box-shadow:0 0 0 3px rgba(0,230,118,.15)}
button{background:var(--g);color:#02140a;border:0;border-radius:10px;padding:10px 16px;font:inherit;font-weight:700;cursor:pointer}
button.ghost{background:transparent;color:var(--g);border:1px solid var(--line)}
button.danger{background:transparent;color:var(--bad);border:1px solid #3a1515}
button:hover{filter:brightness(1.1)}
.row{display:grid;grid-template-columns:2fr 1fr 1fr auto;gap:10px;align-items:end}
label{font-size:12px;color:var(--m);display:block;margin-bottom:6px}
.stats{display:grid;grid-template-columns:repeat(4,1fr);gap:12px}
.stat{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:14px}
.stat .n{font-size:24px;font-weight:800;color:var(--g)}
.stat .l{font-size:12px;color:var(--m)}
table{width:100%;border-collapse:collapse;font-size:14px}
th,td{padding:10px 8px;border-bottom:1px solid var(--line);text-align:right;vertical-align:middle}
th{color:var(--m);font-weight:500;font-size:12px}
.code{font-family:ui-monospace,Consolas,monospace;direction:ltr;display:inline-block;background:#07100a;border:1px solid var(--line);padding:4px 8px;border-radius:8px;cursor:pointer}
.bar{height:6px;background:#132018;border-radius:6px;overflow:hidden;margin-top:6px;min-width:110px}
.bar i{display:block;height:100%;background:linear-gradient(90deg,var(--g2),var(--g))}
.pill{font-size:12px;padding:3px 8px;border-radius:20px;border:1px solid var(--line)}
.ok{color:var(--g);border-color:#124d2b}.bad{color:var(--bad);border-color:#4d1212}.warn{color:var(--warn);border-color:#4d3a12}
.actions{display:flex;gap:6px;flex-wrap:wrap}
.actions button{padding:6px 10px;font-size:12px}
#login{max-width:380px;margin:12vh auto}
.muted{color:var(--m);font-size:12px}
.toast{position:fixed;bottom:20px;left:50%;transform:translateX(-50%);background:var(--g);color:#02140a;padding:10px 18px;border-radius:12px;font-weight:700;display:none}
@media(max-width:760px){.row{grid-template-columns:1fr 1fr}.stats{grid-template-columns:1fr 1fr}th:nth-child(5),td:nth-child(5){display:none}}
</style>
</head>
<body>
<header><div class="logo">🛡️ <span><b>LOLO</b> VPN</span></div><div id="who" class="muted"></div></header>
<div id="login" class="card">
  <h2 id="ltitle">ورود به پنل مدیریت</h2>
  <p id="lhint" class="muted" style="display:none">اولین ورود: یک رمز مدیر انتخاب کن (حداقل ۸ کاراکتر). فقط یک بار پرسیده می‌شود.</p>
  <label>رمز مدیر</label>
  <input id="pw" type="password" autocomplete="current-password">
  <div style="height:12px"></div>
  <button onclick="signIn()" style="width:100%">ورود</button>
  <p id="lerr" class="muted" style="color:var(--bad)"></p>
</div>
<main id="app" style="display:none">
  <div class="stats">
    <div class="stat"><div class="n" id="sUsers">0</div><div class="l">کاربران</div></div>
    <div class="stat"><div class="n" id="sActive">0</div><div class="l">فعال</div></div>
    <div class="stat"><div class="n" id="sUsed">0</div><div class="l">حجم مصرف‌شده</div></div>
    <div class="stat"><div class="n" id="sOnline">0</div><div class="l">آنلاین (۱۰ دقیقه اخیر)</div></div>
  </div>
  <div style="height:18px"></div>
  <div class="card">
    <h2>ساخت کاربر جدید</h2>
    <div class="row">
      <div><label>نام</label><input id="nName" placeholder="مثلاً علی"></div>
      <div><label>حجم (گیگابایت، ۰ = نامحدود)</label><input id="nGb" type="number" min="0" step="0.5" value="10"></div>
      <div><label>مدت (روز، ۰ = همیشه)</label><input id="nDays" type="number" min="0" value="30"></div>
      <div><button onclick="createUser()">ساخت</button></div>
    </div>
  </div>
  <div class="card">
    <h2>کاربران</h2>
    <input id="q" placeholder="جستجو با نام یا کد" oninput="render()">
    <div style="height:10px"></div>
    <div style="overflow-x:auto"><table>
      <thead><tr><th>نام</th><th>کد</th><th>مصرف</th><th>انقضا</th><th>آخرین اتصال</th><th>وضعیت</th><th></th></tr></thead>
      <tbody id="rows"></tbody>
    </table></div>
  </div>
</main>
<div class="toast" id="toast"></div>
<script>
let key = localStorage.getItem('lolo-admin') || '';
let users = [];
const GB = 1024 ** 3;
const fa = (n) => Number(n).toLocaleString('fa-IR');
const size = (b) => b >= GB ? fa((b / GB).toFixed(2)) + ' GB' : fa((b / 1048576).toFixed(0)) + ' MB';
function toast(t){const e=document.getElementById('toast');e.textContent=t;e.style.display='block';setTimeout(()=>e.style.display='none',1800)}
async function api(path, method='GET', body){
  const r = await fetch(path,{method,headers:{'content-type':'application/json','x-admin-key':key},body:body?JSON.stringify(body):undefined});
  if(r.status===401){localStorage.removeItem('lolo-admin');show(false);throw new Error('401')}
  return r.json();
}
function show(on){document.getElementById('login').style.display=on?'none':'block';document.getElementById('app').style.display=on?'block':'none'}
let setupNeeded=false;
fetch('/api/admin/setup').then(r=>r.json()).then(d=>{setupNeeded=!!d.needed;if(setupNeeded){document.getElementById('ltitle').textContent='ساخت رمز مدیر';document.getElementById('lhint').style.display='block'}}).catch(()=>{});
async function signIn(){
  key=document.getElementById('pw').value;
  if(setupNeeded){
    const r=await fetch('/api/admin/setup',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({password:key})});
    if(!r.ok){document.getElementById('lerr').textContent=r.status===400?'رمز باید حداقل ۸ کاراکتر باشد':'خطا در ساخت رمز';return}
    setupNeeded=false;
  }
  try{await load();localStorage.setItem('lolo-admin',key);show(true)}catch(e){document.getElementById('lerr').textContent='رمز اشتباه است'}
}
async function load(){const d=await api('/api/admin/users');users=d.users;render()}
function render(){
  const q=document.getElementById('q').value.trim().toLowerCase();
  const now=Date.now();
  document.getElementById('sUsers').textContent=fa(users.length);
  document.getElementById('sActive').textContent=fa(users.filter(u=>u.status.ok).length);
  document.getElementById('sUsed').textContent=size(users.reduce((s,u)=>s+u.used_bytes,0));
  document.getElementById('sOnline').textContent=fa(users.filter(u=>now-u.last_seen<600000).length);
  document.getElementById('rows').innerHTML=users.filter(u=>!q||u.name.toLowerCase().includes(q)||u.code.toLowerCase().includes(q)).map(u=>{
    const pct=u.quota_bytes>0?Math.min(100,u.used_bytes/u.quota_bytes*100):0;
    const quota=u.quota_bytes>0?size(u.used_bytes)+' از '+size(u.quota_bytes):size(u.used_bytes)+' (نامحدود)';
    const exp=u.expires_at>0?(u.expires_at<now?'منقضی':fa(Math.ceil((u.expires_at-now)/86400000))+' روز'):'همیشه';
    const seen=u.last_seen?new Date(u.last_seen).toLocaleString('fa-IR'):'—';
    const st=u.status.ok?'<span class="pill ok">فعال</span>':u.status.reason==='disabled'?'<span class="pill warn">غیرفعال</span>':'<span class="pill bad">'+({expired:'منقضی',quota:'حجم تمام'}[u.status.reason]||'—')+'</span>';
    return '<tr><td>'+esc(u.name||'—')+(u.device?'<div class="muted">📱 متصل به یک دستگاه</div>':'')+'</td>'+
      '<td><span class="code" onclick="copy(\\''+u.code+'\\')">'+u.code+'</span></td>'+
      '<td>'+quota+(u.quota_bytes>0?'<div class="bar"><i style="width:'+pct+'%"></i></div>':'')+'</td>'+
      '<td>'+exp+'</td><td class="muted">'+seen+'</td><td>'+st+'</td>'+
      '<td><div class="actions">'+
      '<button class="ghost" onclick="edit(\\''+u.code+'\\',{add_gb:prompt(\\'چند گیگ اضافه شود؟\\',\\'10\\')})">+حجم</button>'+
      '<button class="ghost" onclick="edit(\\''+u.code+'\\',{add_days:prompt(\\'چند روز تمدید شود؟\\',\\'30\\')})">+روز</button>'+
      '<button class="ghost" onclick="edit(\\''+u.code+'\\',{reset_usage:true})">صفر مصرف</button>'+
      '<button class="ghost" onclick="edit(\\''+u.code+'\\',{free_device:true})">آزاد کردن دستگاه</button>'+
      '<button class="ghost" onclick="edit(\\''+u.code+'\\',{enabled:'+(u.enabled?'false':'true')+'})">'+(u.enabled?'غیرفعال':'فعال')+'</button>'+
      '<button class="danger" onclick="del(\\''+u.code+'\\')">حذف</button>'+
      '</div></td></tr>';
  }).join('')||'<tr><td colspan="7" class="muted">هنوز کاربری نساختی.</td></tr>';
}
function esc(s){return s.replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
async function createUser(){
  const d=await api('/api/admin/users','POST',{name:document.getElementById('nName').value,quota_gb:document.getElementById('nGb').value,days:document.getElementById('nDays').value});
  document.getElementById('nName').value='';await load();copy(d.user.code);
}
async function edit(code,body){for(const k in body){if(body[k]===null)return}await api('/api/admin/users/'+code,'PATCH',body);await load();toast('ذخیره شد')}
async function del(code){if(!confirm('این کاربر حذف شود؟'))return;await api('/api/admin/users/'+code,'DELETE');await load()}
function copy(t){navigator.clipboard.writeText(t);toast('کد کپی شد: '+t)}
if(key){load().then(()=>show(true)).catch(()=>show(false))}
setInterval(()=>{if(document.getElementById('app').style.display==='block')load().catch(()=>{})},30000);
</script>
</body>
</html>`;
