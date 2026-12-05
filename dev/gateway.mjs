// بوابة التطوير المحلية: تحاكي واجهات Supabase التي تستخدمها المنصة (للتطوير والاختبار فقط).
//   /rest/v1/rpc/<fn>   تنفيذ دوال Postgres بنفس دور المستخدم (anon / authenticated) وبنفس claims
//   /auth/v1/*          تسجيل الدخول بالبريد وكلمة المرور (JWT موقّع HS256)
//   /storage/v1/*       رفع الصور وروابط موقّعة (مع التحقق من مجلد org_id)
//   /realtime/v1/*      WebSocket بروتوكول Phoenix 2.0 + postgres_changes عبر LISTEN/NOTIFY
//   أي مسار آخر         ملفات الواجهة الثابتة من جذر المشروع
// التشغيل: node gateway.mjs   (متغيرات: PORT, PLATFORM_DB, WEB_ROOT)
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import pg from 'pg';
import { WebSocketServer } from 'ws';

const here = path.dirname(fileURLToPath(import.meta.url));
const PORT = +process.env.PORT || 8787;
const ROOT = path.resolve(process.env.WEB_ROOT || path.join(here, '..'));
const JWT_SECRET = process.env.JWT_SECRET || 'dev-only-secret-dev-only-secret-0123456789';
const STORE = path.join(here, '.storage');
pg.types.setTypeParser(1082, (v) => v); // date كنص YYYY-MM-DD

const pool = new pg.Pool({ host: '127.0.0.1', port: 54329, user: 'postgres', database: process.env.PLATFORM_DB || 'platform', max: 12 });

pool.on('error', (e) => console.error('pool', e.message)); // اتصال خامل انقطع (مثلًا بعد إعادة بناء القاعدة)

// ------------------------------------------------------------------ JWT
const b64u = (b) => Buffer.from(b).toString('base64url');
function sign(payload) {
  const h = b64u(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const p = b64u(JSON.stringify(payload));
  const s = crypto.createHmac('sha256', JWT_SECRET).update(`${h}.${p}`).digest('base64url');
  return `${h}.${p}.${s}`;
}
function verify(token) {
  if (!token) return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  const expect = crypto.createHmac('sha256', JWT_SECRET).update(`${parts[0]}.${parts[1]}`).digest();
  let given;
  try { given = Buffer.from(parts[2], 'base64url'); } catch { return null; }
  if (given.length !== expect.length || !crypto.timingSafeEqual(given, expect)) return null;
  try {
    const p = JSON.parse(Buffer.from(parts[1], 'base64url').toString());
    if (p.exp && p.exp < Date.now() / 1000) return null;
    return p;
  } catch { return null; }
}
const ANON_KEY = sign({ role: 'anon', iss: 'dev-gateway', iat: 1700000000, exp: 4102444800 });
const now = () => Math.floor(Date.now() / 1000);

function bearer(req) {
  const h = req.headers.authorization || '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  return m ? m[1] : null;
}
// claims المستخدم من الرأس (anon إذا كان المفتاح العام أو بلا رأس)
function claimsOf(req) {
  const t = bearer(req);
  const p = verify(t);
  if (!p) return null;
  if (p.role === 'authenticated' && p.sub) return { sub: p.sub, role: 'authenticated', email: p.email, aud: 'authenticated' };
  if (p.role === 'anon') return { role: 'anon' };
  return null;
}

// ------------------------------------------------------------------ أدوات HTTP
async function readBody(req, limit = 12 * 1024 * 1024) {
  const chunks = []; let n = 0;
  for await (const c of req) { n += c.length; if (n > limit) throw Object.assign(new Error('too large'), { status: 413 }); chunks.push(c); }
  return Buffer.concat(chunks);
}
async function readJson(req) {
  const b = await readBody(req);
  if (!b.length) return {};
  try { return JSON.parse(b.toString('utf8')); } catch { throw Object.assign(new Error('invalid json'), { status: 400 }); }
}
function send(res, status, body, headers = {}) {
  const isBuf = Buffer.isBuffer(body);
  const data = body == null ? '' : isBuf ? body : typeof body === 'string' ? body : JSON.stringify(body);
  res.writeHead(status, { 'content-type': isBuf ? 'application/octet-stream' : 'application/json; charset=utf-8', ...headers });
  res.end(data);
}
const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-headers': 'authorization, apikey, content-type, x-client-info, prefer, accept-profile, content-profile, x-upsert, cache-control, range, x-supabase-api-version, accept',
  'access-control-allow-methods': 'GET, POST, PUT, PATCH, DELETE, OPTIONS',
  'access-control-expose-headers': 'content-range, content-length',
};

// ------------------------------------------------------------------ RPC
const sigCache = new Map();
async function fnSig(name) {
  if (sigCache.has(name)) return sigCache.get(name);
  const r = await pool.query(
    `select p.proargnames as names, p.proretset as retset, format_type(p.prorettype, null) as rettype,
            (select coalesce(array_agg(format_type(t, null) order by ord), '{}') from unnest(p.proargtypes::oid[]) with ordinality u(t, ord)) as types
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = $1 and p.prokind = 'f' limit 1`, [name]);
  const sig = r.rows[0] || null;
  if (sig) sigCache.set(name, sig);
  return sig;
}
function toParam(type, v) {
  if (v === null || v === undefined) return null;
  if (type === 'jsonb' || type === 'json') return JSON.stringify(v);
  if (type.endsWith('[]')) return Array.isArray(v) ? v : [v];
  if (type === 'boolean') return typeof v === 'boolean' ? v : String(v) === 'true';
  if (typeof v === 'object') return JSON.stringify(v);
  return v;
}
async function inRole(claims, headers, fn) {
  const c = await pool.connect();
  try {
    await c.query('begin');
    await c.query(`set local role ${claims.role === 'authenticated' ? 'authenticated' : 'anon'}`);
    await c.query("select set_config('request.jwt.claims', $1, true), set_config('request.headers', $2, true)", [JSON.stringify(claims), JSON.stringify(headers)]);
    const out = await fn(c);
    await c.query('commit');
    return out;
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally { c.release(); }
}
function pgErrorResponse(e) {
  const code = e.code || '';
  let status = 500;
  if (code === 'P0001') status = 400;
  else if (code === '42501') status = 403;
  else if (code === '42883') status = 404;
  else if (code.startsWith('22') || code === '42804' || code === '42703') status = 400;
  else if (code.startsWith('23')) status = 409;
  return [status, { code, message: e.message, details: e.detail || null, hint: e.hint || null }];
}
async function handleRpc(req, res, name, body) {
  const claims = claimsOf(req);
  if (!claims) return send(res, 401, { code: 'PGRST301', message: 'JWT غير صالح أو منتهي', details: null, hint: null }, CORS);
  const sig = await fnSig(name);
  const keys = Object.keys(body || {});
  if (!sig || keys.some((k) => !(sig.names || []).includes(k))) {
    return send(res, 404, { code: 'PGRST202', message: `Could not find the function public.${name}(${keys.join(', ')}) in the schema cache`, details: null, hint: null }, CORS);
  }
  const params = []; const parts = [];
  keys.forEach((k, i) => {
    const type = sig.types[sig.names.indexOf(k)];
    params.push(toParam(type, body[k]));
    parts.push(`${k} => $${i + 1}::${type}`);
  });
  const call = `public.${name}(${parts.join(', ')})`;
  const headers = { 'x-forwarded-for': req.headers['x-forwarded-for'] || req.socket.remoteAddress || '', 'user-agent': req.headers['user-agent'] || '' };
  try {
    const out = await inRole(claims, headers, async (c) => {
      if (sig.rettype === 'void') { await c.query(`select ${call}`, params); return { void: true }; }
      if (sig.retset) return { v: (await c.query(`select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) as r from ${call} t`, params)).rows[0].r };
      return { v: (await c.query(`select to_jsonb(${call}) as r`, params)).rows[0].r };
    });
    if (out.void) return send(res, 204, null, CORS);
    return send(res, 200, JSON.stringify(out.v === undefined ? null : out.v), CORS);
  } catch (e) {
    const [status, payload] = pgErrorResponse(e);
    if (status === 500) console.error('RPC', name, e.message);
    return send(res, status, payload, CORS);
  }
}

// ------------------------------------------------------------------ Auth
const scrypt = (pw, salt) => crypto.scryptSync(pw, salt, 32).toString('hex');
const hashPw = (pw) => { const salt = crypto.randomBytes(12).toString('hex'); return `${salt}:${scrypt(pw, salt)}`; };
const checkPw = (pw, stored) => { const [salt, h] = (stored || '').split(':'); return !!salt && crypto.timingSafeEqual(Buffer.from(scrypt(pw, salt)), Buffer.from(h)); };
const userObj = (u) => ({
  id: u.id, aud: 'authenticated', role: 'authenticated', email: u.email, email_confirmed_at: u.email_confirmed_at,
  phone: '', confirmed_at: u.email_confirmed_at, last_sign_in_at: new Date().toISOString(),
  app_metadata: { provider: 'email', providers: ['email'] }, user_metadata: u.raw_user_meta_data || {}, identities: [],
  created_at: u.created_at, updated_at: u.created_at,
});
function sessionFor(u) {
  const exp = now() + 3600;
  const access = sign({ sub: u.id, role: 'authenticated', aud: 'authenticated', email: u.email, iat: now(), exp });
  const refresh = sign({ sub: u.id, typ: 'refresh', iat: now(), exp: now() + 60 * 86400 });
  return { access_token: access, token_type: 'bearer', expires_in: 3600, expires_at: exp, refresh_token: refresh, user: userObj(u) };
}
const authErr = (res, status, code, msg) => send(res, status, { code: status, error_code: code, msg }, CORS);
async function handleAuth(req, res, url) {
  const p = url.pathname.replace('/auth/v1', '');
  if (p === '/signup' && req.method === 'POST') {
    const b = await readJson(req);
    const email = String(b.email || '').trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return authErr(res, 400, 'validation_failed', 'Unable to validate email address: invalid format');
    if (String(b.password || '').length < 6) return authErr(res, 422, 'weak_password', 'Password should be at least 6 characters.');
    const ex = await pool.query('select 1 from auth.users where lower(email) = $1', [email]);
    if (ex.rowCount) return authErr(res, 422, 'user_already_exists', 'User already registered');
    const r = await pool.query('insert into auth.users (email, encrypted_password, raw_user_meta_data) values ($1, $2, $3) returning *', [email, hashPw(b.password), b.data || {}]);
    return send(res, 200, sessionFor(r.rows[0]), CORS);
  }
  if (p === '/token' && req.method === 'POST') {
    const grant = url.searchParams.get('grant_type');
    const b = await readJson(req);
    if (grant === 'password') {
      const email = String(b.email || '').trim().toLowerCase();
      const r = await pool.query('select * from auth.users where lower(email) = $1', [email]);
      const u = r.rows[0];
      if (!u || !checkPw(String(b.password || ''), u.encrypted_password)) return authErr(res, 400, 'invalid_credentials', 'Invalid login credentials');
      await pool.query('update auth.users set last_sign_in_at = now() where id = $1', [u.id]);
      return send(res, 200, sessionFor(u), CORS);
    }
    if (grant === 'refresh_token') {
      const t = verify(b.refresh_token);
      if (!t || t.typ !== 'refresh') return authErr(res, 400, 'refresh_token_not_found', 'Invalid Refresh Token: Refresh Token Not Found');
      const r = await pool.query('select * from auth.users where id = $1', [t.sub]);
      if (!r.rows[0]) return authErr(res, 400, 'refresh_token_not_found', 'Invalid Refresh Token: Refresh Token Not Found');
      return send(res, 200, sessionFor(r.rows[0]), CORS);
    }
    return authErr(res, 400, 'unsupported_grant_type', 'unsupported grant type');
  }
  if (p === '/user') {
    const t = verify(bearer(req));
    if (!t || !t.sub) return authErr(res, 401, 'bad_jwt', 'invalid JWT');
    const r = await pool.query('select * from auth.users where id = $1', [t.sub]);
    if (!r.rows[0]) return authErr(res, 403, 'user_not_found', 'User from sub claim in JWT does not exist');
    if (req.method === 'PUT') {
      const b = await readJson(req);
      if (b.password) {
        if (String(b.password).length < 6) return authErr(res, 422, 'weak_password', 'Password should be at least 6 characters.');
        await pool.query('update auth.users set encrypted_password = $2 where id = $1', [t.sub, hashPw(b.password)]);
      }
    }
    return send(res, 200, userObj(r.rows[0]), CORS);
  }
  if (p === '/logout') return send(res, 204, null, CORS);
  if (p === '/recover') { await readJson(req); return send(res, 200, {}, CORS); }
  return authErr(res, 404, 'not_found', 'unknown auth route');
}

// ------------------------------------------------------------------ Storage
const ALLOWED_MIME = new Set(['image/jpeg', 'image/png', 'image/webp']);
const safeRel = (rel) => { const n = path.posix.normalize(rel); return n.startsWith('..') || n.startsWith('/') ? null : n; };
async function orgOf(claims) {
  if (!claims || claims.role !== 'authenticated') return null;
  return inRole(claims, {}, async (c) => (await c.query('select app.my_org()::text as o')).rows[0].o);
}
function parseMultipart(buf, contentType) {
  const m = /boundary=(?:"([^"]+)"|([^;]+))/i.exec(contentType || '');
  if (!m) return null;
  const boundary = Buffer.from('--' + (m[1] || m[2]));
  let pos = buf.indexOf(boundary);
  const parts = [];
  while (pos !== -1) {
    const next = buf.indexOf(boundary, pos + boundary.length);
    if (next === -1) break;
    const part = buf.subarray(pos + boundary.length + 2, next - 2); // نتخطى \r\n بعد الحدّ و\r\n قبل التالي
    const sep = part.indexOf('\r\n\r\n');
    if (sep !== -1) {
      const head = part.subarray(0, sep).toString('utf8');
      parts.push({ head, body: part.subarray(sep + 4), type: (/content-type:\s*([^\r\n]+)/i.exec(head) || [])[1] });
    }
    pos = next;
  }
  return parts.find((p) => /filename=/i.test(p.head)) || parts.find((p) => /name=""/.test(p.head)) || null;
}
async function handleStorage(req, res, url) {
  const p = decodeURIComponent(url.pathname.replace('/storage/v1', ''));
  const claims = claimsOf(req);
  // رابط موقّع للقراءة (بلا Authorization)
  let m = /^\/object\/sign\/([^/]+)\/(.+)$/.exec(p);
  if (m && req.method === 'GET') {
    const t = verify(url.searchParams.get('token'));
    if (!t || t.url !== `${m[1]}/${m[2]}`) return send(res, 400, { error: 'InvalidJWT', message: 'invalid or expired token', statusCode: '400' }, CORS);
    const f = path.join(STORE, safeRel(`${m[1]}/${m[2]}`) || 'x');
    if (!fs.existsSync(f)) return send(res, 404, { error: 'not_found', message: 'Object not found', statusCode: '404' }, CORS);
    const meta = JSON.parse(fs.readFileSync(f + '.meta.json', 'utf8'));
    res.writeHead(200, { 'content-type': meta.type || 'application/octet-stream', 'cache-control': 'max-age=3600', ...CORS });
    return res.end(fs.readFileSync(f));
  }
  if (!claims || claims.role !== 'authenticated') return send(res, 401, { error: 'Unauthorized', message: 'JWT required', statusCode: '401' }, CORS);
  const org = await orgOf(claims);
  const guard = (bucket, rel) => bucket === 'student-photos' && org && rel.split('/')[0] === org && safeRel(rel);
  // إنشاء رابط موقّع
  m = /^\/object\/sign\/([^/]+)\/(.+)$/.exec(p);
  if (m && req.method === 'POST') {
    if (!guard(m[1], m[2])) return send(res, 403, { error: 'Unauthorized', message: 'new row violates row-level security policy', statusCode: '403' }, CORS);
    const b = await readJson(req);
    const token = sign({ url: `${m[1]}/${m[2]}`, iat: now(), exp: now() + (+b.expiresIn || 3600) });
    return send(res, 200, { signedURL: `/object/sign/${m[1]}/${m[2]}?token=${token}` }, CORS);
  }
  // رفع / استبدال
  m = /^\/object\/([^/]+)\/(.+)$/.exec(p);
  if (m && (req.method === 'POST' || req.method === 'PUT')) {
    const rel = guard(m[1], m[2]);
    if (!rel) return send(res, 403, { error: 'Unauthorized', message: 'new row violates row-level security policy', statusCode: '403' }, CORS);
    const raw = await readBody(req);
    let body = raw; let type = req.headers['content-type'];
    if (/multipart\/form-data/i.test(type || '')) {
      const part = parseMultipart(raw, type);
      if (!part) return send(res, 400, { error: 'InvalidRequest', message: 'bad multipart', statusCode: '400' }, CORS);
      body = part.body; type = part.type;
    }
    if (!ALLOWED_MIME.has(type)) return send(res, 415, { error: 'invalid_mime_type', message: `mime type ${type} is not supported`, statusCode: '415' }, CORS);
    if (body.length > 1048576) return send(res, 413, { error: 'Payload too large', message: 'The object exceeded the maximum allowed size', statusCode: '413' }, CORS);
    const f = path.join(STORE, m[1], rel);
    if (fs.existsSync(f) && req.method === 'POST' && req.headers['x-upsert'] !== 'true') return send(res, 409, { error: 'Duplicate', message: 'The resource already exists', statusCode: '409' }, CORS);
    fs.mkdirSync(path.dirname(f), { recursive: true });
    fs.writeFileSync(f, body);
    fs.writeFileSync(f + '.meta.json', JSON.stringify({ type, size: body.length }));
    await pool.query('insert into storage.objects (bucket_id, name, owner, metadata) values ($1, $2, $3, $4)', [m[1], rel, claims.sub, { size: body.length, mimetype: type }]).catch(() => {});
    return send(res, 200, { Id: crypto.randomUUID(), Key: `${m[1]}/${rel}` }, CORS);
  }
  // حذف
  m = /^\/object\/([^/]+)$/.exec(p);
  if (m && req.method === 'DELETE') {
    const b = await readJson(req);
    const out = [];
    for (const rel of b.prefixes || []) {
      if (!guard(m[1], rel)) continue;
      const f = path.join(STORE, m[1], rel);
      if (fs.existsSync(f)) { fs.rmSync(f); fs.rmSync(f + '.meta.json', { force: true }); out.push({ name: rel, bucket_id: m[1] }); }
    }
    return send(res, 200, out, CORS);
  }
  // تنزيل بتوثيق
  m = /^\/object\/(?:authenticated\/)?([^/]+)\/(.+)$/.exec(p);
  if (m && req.method === 'GET') {
    const rel = guard(m[1], m[2]);
    const f = rel && path.join(STORE, m[1], rel);
    if (!f || !fs.existsSync(f)) return send(res, 404, { error: 'not_found', message: 'Object not found', statusCode: '404' }, CORS);
    const meta = JSON.parse(fs.readFileSync(f + '.meta.json', 'utf8'));
    res.writeHead(200, { 'content-type': meta.type, ...CORS });
    return res.end(fs.readFileSync(f));
  }
  return send(res, 404, { error: 'not_found', message: 'unknown storage route', statusCode: '404' }, CORS);
}

// ------------------------------------------------------------------ ملفات ثابتة
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.json': 'application/json', '.webmanifest': 'application/manifest+json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.ico': 'image/x-icon',
  '.woff2': 'font/woff2', '.mp3': 'audio/mpeg', '.wav': 'audio/wav', '.txt': 'text/plain; charset=utf-8', '.csv': 'text/csv; charset=utf-8' };
function serveStatic(req, res, url) {
  let rel = decodeURIComponent(url.pathname);
  if (rel === '/config.js') { // إعداد التطوير: يشير إلى هذه البوابة نفسها
    res.writeHead(200, { 'content-type': MIME['.js'], 'cache-control': 'no-store' });
    return res.end(`window.PLATFORM_CONFIG = ${JSON.stringify({ supabaseUrl: `http://${req.headers.host}`, anonKey: ANON_KEY, appName: 'منصة المعلم (تطوير)' })};`);
  }
  if (rel.endsWith('/')) rel += 'index.html';
  const f = path.join(ROOT, path.normalize(rel));
  if (!f.startsWith(ROOT) || f.startsWith(path.join(ROOT, 'dev')) || f.startsWith(path.join(ROOT, 'supabase')) || !fs.existsSync(f) || !fs.statSync(f).isFile()) {
    res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' }); return res.end('غير موجود');
  }
  res.writeHead(200, { 'content-type': MIME[path.extname(f)] || 'application/octet-stream', 'cache-control': 'no-store' });
  fs.createReadStream(f).pipe(res);
}

// ------------------------------------------------------------------ الخادم
const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  try {
    if (req.method === 'OPTIONS') { res.writeHead(204, CORS); return res.end(); }
    if (url.pathname.startsWith('/rest/v1/rpc/') && req.method === 'POST') {
      return await handleRpc(req, res, url.pathname.slice('/rest/v1/rpc/'.length), await readJson(req));
    }
    if (url.pathname.startsWith('/rest/v1/')) return send(res, 404, { code: 'PGRST125', message: 'هذه المنصة تستخدم دوال RPC فقط.' }, CORS);
    if (url.pathname.startsWith('/auth/v1/')) return await handleAuth(req, res, url);
    if (url.pathname.startsWith('/storage/v1/')) return await handleStorage(req, res, url);
    return serveStatic(req, res, url);
  } catch (e) {
    console.error(req.method, req.url, e.message);
    send(res, e.status || 500, { message: e.message }, CORS);
  }
});

// ------------------------------------------------------------------ Realtime (Phoenix vsn 2.0.0، نصوص JSON)
const wss = new WebSocketServer({ noServer: true });
const sockets = new Set();
server.on('upgrade', (req, socket, head) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  if (!url.pathname.startsWith('/realtime/v1/websocket')) return socket.destroy();
  const claims = verify(url.searchParams.get('apikey')) ? { apikey: true } : null;
  if (!claims) return socket.destroy();
  wss.handleUpgrade(req, socket, head, (ws) => { ws.subs = new Map(); ws.org = null; sockets.add(ws); wss.emit('connection', ws, req); });
});
let subId = 1000;
wss.on('connection', (ws) => {
  ws.on('close', () => sockets.delete(ws));
  ws.on('message', async (raw) => {
    let msg; try { msg = JSON.parse(raw.toString()); } catch { return; }
    if (!Array.isArray(msg)) return;
    const [joinRef, ref, topic, event, payload] = msg;
    const reply = (status, response = {}) => ws.send(JSON.stringify([joinRef, ref, topic, 'phx_reply', { status, response }]));
    if (topic === 'phoenix' && event === 'heartbeat') return ws.send(JSON.stringify([null, ref, 'phoenix', 'phx_reply', { status: 'ok', response: {} }]));
    if (event === 'phx_join') {
      const tok = verify(payload?.access_token);
      ws.org = tok?.sub ? await orgOf({ sub: tok.sub, role: 'authenticated' }).catch(() => null) : null;
      const specs = (payload?.config?.postgres_changes || []).map((s) => ({ id: ++subId, ...s }));
      ws.subs.set(topic, { joinRef, specs });
      reply('ok', { postgres_changes: specs.map((s) => ({ id: s.id, event: s.event, schema: s.schema, table: s.table, filter: s.filter })) });
      ws.send(JSON.stringify([joinRef, null, topic, 'system', { message: 'Subscribed to PostgreSQL', status: 'ok', extension: 'postgres_changes', channel: topic.replace(/^realtime:/, '') }]));
      return;
    }
    if (event === 'access_token') {
      const tok = verify(payload?.access_token);
      if (tok?.sub) ws.org = await orgOf({ sub: tok.sub, role: 'authenticated' }).catch(() => ws.org);
      return reply('ok');
    }
    if (event === 'phx_leave') { ws.subs.delete(topic); return reply('ok'); }
  });
});
function matchFilter(filter, rec) {
  if (!filter) return true;
  const m = /^(\w+)=eq\.(.*)$/.exec(filter);
  return m ? String(rec?.[m[1]]) === m[2] : true;
}
function startListener() {
  const l = new pg.Client({ host: '127.0.0.1', port: 54329, user: 'postgres', database: process.env.PLATFORM_DB || 'platform' });
  let retry = null;
  const again = () => { if (retry) return; retry = setTimeout(() => { retry = null; startListener(); }, 2000); l.end().catch(() => {}); };
  l.on('error', (e) => { console.error('listener', e.message); again(); });
  l.on('end', again);
  l.on('notification', (n) => {
    let ev; try { ev = JSON.parse(n.payload); } catch { return; }
    const rec = ev.record || ev.old_record || {};
    for (const ws of sockets) {
      if (ws.readyState !== 1 || !ws.org || (ev.record && ev.record.org_id !== ws.org)) continue;
      for (const [topic, { joinRef, specs }] of ws.subs) {
        const ids = specs.filter((s) => s.table === ev.table && (s.event === '*' || s.event === ev.type) && matchFilter(s.filter, ev.record || rec)).map((s) => s.id);
        if (!ids.length) continue;
        ws.send(JSON.stringify([joinRef, null, topic, 'postgres_changes', { ids, data: { schema: 'public', table: ev.table, commit_timestamp: new Date().toISOString(), type: ev.type, record: ev.record || {}, old_record: ev.old_record || {}, columns: [], errors: null } }]));
      }
    }
  });
  l.connect().then(() => l.query('listen rt_changes')).catch((e) => { console.error('LISTEN', e.message); again(); });
}
startListener();

server.listen(PORT, '127.0.0.1', () => {
  console.log(`بوابة التطوير تعمل على http://127.0.0.1:${PORT}  (الجذر: ${ROOT})`);
  console.log(`ANON_KEY=${ANON_KEY}`);
});
export { ANON_KEY, sign, verify };
