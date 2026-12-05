// أدوات اختبار المتصفح (Playwright) مقابل البوابة المحلية.
const { chromium } = require('playwright');
const BASE = process.env.BASE || 'http://127.0.0.1:8787';

async function api(path, body, token, anon) {
  const r = await fetch(BASE + path, { method: 'POST', headers: { 'content-type': 'application/json', apikey: anon || '', authorization: 'Bearer ' + (token || anon || '') }, body: JSON.stringify(body || {}) });
  const t = await r.text(); let j; try { j = JSON.parse(t); } catch { j = t; }
  if (!r.ok) throw Object.assign(new Error(`${path} ${r.status} ${t}`), { status: r.status, body: j });
  return j;
}
async function anonKey() { const t = await (await fetch(BASE + '/config.js')).text(); return /"anonKey":"([^"]+)"/.exec(t)[1]; }

// ينشئ حسابًا + مساحة (+ بيانات تجريبية اختياريًا) ويعيد بيانات الدخول
async function seed({ demo = true, email, orgName = 'أ/ سامي — رياضيات' } = {}) {
  const anon = await anonKey();
  email = email || `t${Date.now()}${Math.floor(Math.random() * 1000)}@test.dev`;
  const su = await api('/auth/v1/signup', { email, password: 'secret123' }, null, anon);
  const tok = su.access_token;
  await api('/rest/v1/rpc/create_org', { p_name: orgName, p_subject: 'رياضيات' }, tok, anon);
  if (demo) await api('/rest/v1/rpc/load_demo_data', {}, tok, anon);
  return { email, password: 'secret123', token: tok, anon, rpc: (fn, args) => api('/rest/v1/rpc/' + fn, args || {}, tok, anon) };
}

async function launch({ width = 390, height = 844, dark = false, locale = 'ar-EG', permissions = [], scale = 2 } = {}) {
  const browser = await chromium.launch({ args: ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream'] });
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: scale, locale, timezoneId: 'Africa/Cairo', colorScheme: dark ? 'dark' : 'light', permissions, isMobile: width < 700, hasTouch: width < 700 });
  const page = await context.newPage();
  const logs = [];
  page.on('console', (m) => { if (['error', 'warning'].includes(m.type())) logs.push(`[${m.type()}] ${m.text()}`); });
  page.on('pageerror', (e) => logs.push(`[pageerror] ${e.message}`));
  page.on('requestfailed', (r) => logs.push(`[requestfailed] ${r.url()} ${r.failure()?.errorText}`));
  return { browser, context, page, logs };
}
async function login(page, { email, password }) {
  await page.goto(BASE + '/index.html');
  await page.waitForSelector('.auth-card');
  await page.fill('input[type=email]', email);
  await page.fill('input[type=password]', password);
  await page.click('button[type=submit]');
  await page.waitForSelector('.tabbar', { timeout: 10000 });
}
module.exports = { BASE, api, anonKey, seed, launch, login };
