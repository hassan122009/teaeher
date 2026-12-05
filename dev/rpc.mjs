// أداة سطر أوامر لتجربة دوال قاعدة البيانات عبر البوابة المحلية بهوية معلم تجريبي (يُنشأ تلقائيًا مع بيانات تجريبية):
//   node rpc.mjs get_today                      node rpc.mjs search_students '{"p_q":"احمد"}'
//   node rpc.mjs --as=assistant checkin '{...}'  (مساعد مقيّد بسنتر واحد)      node rpc.mjs --reset (ينشئ مستخدمًا جديدًا)
import fs from 'node:fs';
const BASE = process.env.BASE || 'http://127.0.0.1:8787';
const FILE = new URL('./.dev-users.json', import.meta.url);
const args = process.argv.slice(2);
const flags = Object.fromEntries(args.filter((a) => a.startsWith('--')).map((a) => { const [k, v = '1'] = a.slice(2).split('='); return [k, v]; }));
const rest = args.filter((a) => !a.startsWith('--'));
const call = async (path, body, tok, anon) => {
  const r = await fetch(BASE + path, { method: 'POST', headers: { 'content-type': 'application/json', apikey: anon, authorization: 'Bearer ' + (tok || anon) }, body: JSON.stringify(body || {}) });
  const t = await r.text(); let j; try { j = JSON.parse(t); } catch { j = t; }
  return { status: r.status, body: j };
};
const anon = /"anonKey":"([^"]+)"/.exec(await (await fetch(BASE + '/config.js')).text())[1];
let users = {}; try { users = JSON.parse(fs.readFileSync(FILE, 'utf8')); } catch { /* أول مرة */ }
const login = async (u) => (await call('/auth/v1/token?grant_type=password', { email: u.email, password: u.password }, null, anon)).body;
async function ensure(role) {
  let u = users[role];
  if (u && !flags.reset) { const s = await login(u); if (s.access_token) return { u, tok: s.access_token }; }
  // مستخدم جديد
  const email = `${role}${Date.now()}@dev.test`; const password = 'secret123';
  const su = (await call('/auth/v1/signup', { email, password }, null, anon)).body; const tok = su.access_token;
  if (role === 'owner') {
    await call('/rest/v1/rpc/create_org', { p_name: 'أ/ سامي — رياضيات', p_subject: 'رياضيات' }, tok, anon);
    await call('/rest/v1/rpc/load_demo_data', {}, tok, anon);
  } else {
    const o = await ensure('owner'); // المساعد يُدعى إلى مساحة المعلم، ومقيّد بأول سنتر
    const cfg = (await call('/rest/v1/rpc/get_config', {}, o.tok, anon)).body;
    const inv = (await call('/rest/v1/rpc/create_invite', { p_name: 'مساعد تجريبي', p_centers: [cfg.centers[0].id], p_can_collect: true }, o.tok, anon)).body;
    await call('/rest/v1/rpc/redeem_invite', { p_code: inv.code, p_name: 'مساعد تجريبي' }, tok, anon);
  }
  users[role] = { email, password }; fs.writeFileSync(FILE, JSON.stringify(users, null, 1));
  return { u: users[role], tok };
}
const role = flags.as || 'owner';
const { u, tok } = await ensure(role);
if (flags.reset && !rest.length) { console.log('مستخدم جديد:', u.email, '/ secret123'); process.exit(0); }
if (flags.whoami) { console.log(JSON.stringify(u)); process.exit(0); }
const [fn, json] = rest;
const r = await call('/rest/v1/rpc/' + fn, json ? JSON.parse(json) : {}, tok, anon);
console.log('HTTP', r.status); console.log(JSON.stringify(r.body, null, 1));
