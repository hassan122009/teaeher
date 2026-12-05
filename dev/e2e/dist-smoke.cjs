// اختبار النسخة المبنية كما ستُنشر: خادم ثابت لمجلد dist/site (أصل مختلف عن البوابة) + عامل الخدمة + العمل دون إنترنت.
// التشغيل:  node dev/build.mjs && bash dev/up.sh && node dev/e2e/dist-smoke.cjs
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const { seed, launch, BASE, anonKey } = require('./lib.cjs');

const SITE = path.join(__dirname, '..', '..', 'dist', 'site');
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.json': 'application/json', '.webmanifest': 'application/manifest+json', '.png': 'image/png', '.svg': 'image/svg+xml', '.woff2': 'font/woff2' };
let pass = 0; const fail = [];
const ok = (c, m) => { if (c) { pass++; console.log('  ✓', m); } else { fail.push(m); console.log('  ✗', m); } };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

(async () => {
  if (!fs.existsSync(path.join(SITE, 'sw.js'))) throw new Error('شغّل node dev/build.mjs أولًا');
  // نسخة مؤقتة من الموقع المبني مع config.js يشير إلى بوابة التطوير (كما يضع المستخدم رابط مشروعه)
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'dist-'));
  fs.cpSync(SITE, tmp, { recursive: true });
  fs.writeFileSync(path.join(tmp, 'config.js'), `window.PLATFORM_CONFIG = ${JSON.stringify({ supabaseUrl: BASE, anonKey: await anonKey() })};`);
  const server = http.createServer((req, res) => {
    const u = decodeURIComponent(new URL(req.url, 'http://x').pathname);
    const f = path.join(tmp, u === '/' ? 'index.html' : u);
    if (!f.startsWith(tmp) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) { res.writeHead(404); return res.end('not found'); }
    res.writeHead(200, { 'content-type': MIME[path.extname(f)] || 'application/octet-stream', 'cache-control': 'no-cache' });
    fs.createReadStream(f).pipe(res);
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const ORIGIN = `http://127.0.0.1:${server.address().port}`;
  console.log(`النسخة المبنية على ${ORIGIN} (البيانات من ${BASE})`);

  const user = await seed({ demo: true });
  const L = await launch({ width: 390, height: 844, scale: 1 });
  const { page, context, logs } = L;
  page.setDefaultTimeout(12000);
  try {
    await page.goto(`${ORIGIN}/index.html?sw=1`);
    await page.waitForSelector('.auth-card');
    await page.fill('input[type=email]', user.email);
    await page.fill('input[type=password]', user.password);
    await page.click('button[type=submit]');
    await page.waitForSelector('.tabbar');
    ok(true, 'الدخول والإقلاع من نسخة مبنية على أصل مختلف عن الخادم (CORS سليم)');

    // عامل الخدمة: يتفعّل ويخزّن كل الملفات المعلنة
    const sw = await page.evaluate(async () => {
      const reg = await navigator.serviceWorker.ready;
      for (let i = 0; i < 40 && !navigator.serviceWorker.controller; i++) await new Promise((r) => setTimeout(r, 100));
      const keys = await caches.keys();
      const cache = await caches.open(keys[0]);
      const urls = (await cache.keys()).map((r) => new URL(r.url).pathname);
      return { state: reg.active && reg.active.state, keys, n: urls.length, urls };
    });
    ok(sw.state === 'activated' && sw.keys.length === 1 && /^tp-[0-9a-f]{10}$/.test(sw.keys[0]), `عامل الخدمة فعّال ورقم الإصدار ${sw.keys[0]}`);
    const expected = fs.readFileSync(path.join(tmp, 'sw.js'), 'utf8').match(/const PRECACHE = (\[.*?\]);/)[1];
    const list = JSON.parse(expected).filter((u) => u !== './');
    const missing = list.filter((u) => !sw.urls.includes('/' + u));
    ok(missing.length === 0, `كل ملفات التخزين المسبق (${list.length}) محفوظة${missing.length ? ' — ينقص: ' + missing.slice(0, 4).join(', ') : ''}`);

    // التنقل بين الشاشات من النسخة المبنية
    for (const [route, sel] of [['/students', '.item, .empty'], ['/grades', '.page'], ['/accounts', '.acc-hero'], ['/more', '.page']]) {
      await page.goto(`${ORIGIN}/index.html?sw=1#${route}`); await page.waitForSelector(sel);
    }
    ok(true, 'الطلاب والدرجات والحسابات والمزيد تفتح');

    // دون إنترنت: إعادة تحميل التطبيق من التخزين
    await page.goto(`${ORIGIN}/index.html?sw=1#/today`); await page.waitForSelector('.tabbar');
    await sleep(800);
    await context.setOffline(true);
    await page.reload();
    await page.waitForSelector('.tabbar', { timeout: 15000 });
    ok(true, 'إعادة تحميل التطبيق دون إنترنت: يقلع من التخزين');
    await page.goto(`${ORIGIN}/portal.html`).catch(() => {});
    await page.waitForSelector('.pt-login', { timeout: 10000 });
    ok(true, 'بوابة ولي الأمر تفتح دون إنترنت (الصفحة نفسها)');
    await context.setOffline(false);

    // البوابة من النسخة المبنية مع بيانات حقيقية
    const stu = (await user.rpc('list_students', { p_limit: 3 }));
    const rows = Array.isArray(stu) ? stu : stu.rows;
    const phone = '010' + String(Math.floor(10000000 + Math.random() * 89999999)).slice(0, 8);
    await user.rpc('update_student', { p_student_id: rows[0].id, p: { father_phone: phone } });
    const prof = await user.rpc('student_profile', { p_student_id: rows[0].id });
    await page.goto(`${ORIGIN}/portal.html`);
    await page.waitForSelector('.pt-login');
    await page.fill('input[name=phone]', phone);
    await page.fill('input[name=student-code]', prof.student.code);
    await page.getByRole('button', { name: 'عرض البيانات' }).click();
    await page.waitForSelector('.pt-head');
    ok(true, 'بوابة ولي الأمر تعرض بيانات الطالب من النسخة المبنية');
  } catch (e) {
    fail.push(String(e.message).split('\n')[0]); console.log('  ✗ استثناء:', String(e.message).split('\n')[0]);
    await page.screenshot({ path: path.join(__dirname, '..', 'shots', 'dist-smoke-fail.png') }).catch(() => {});
  }
  const bad = logs.filter((l) => !/ERR_INTERNET_DISCONNECTED|Failed to fetch|net::ERR|the server responded with a status of 4\d\d|Failed to load resource/.test(l));
  ok(bad.length === 0, `سجل المتصفح نظيف${bad.length ? ': ' + bad.slice(0, 3).join(' | ') : ''}`);
  await L.browser.close(); server.close(); fs.rmSync(tmp, { recursive: true, force: true });
  console.log(fail.length ? `\nفشل ${fail.length}:\n - ${fail.join('\n - ')}` : `\nكل الاختبارات نجحت (${pass})`);
  process.exit(fail.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
