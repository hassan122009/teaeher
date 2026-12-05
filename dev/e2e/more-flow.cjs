// سيناريو: المزيد، التحليلات، التنبيهات، أوراق الطباعة، التصدير، الاستيراد، المحذوفات والسجل، وبوابة ولي الأمر.
// التشغيل: bash dev/up.sh && node dev/e2e/more-flow.cjs          (ONLY=ABC لتشغيل أقسام بعينها؛ الإعداد يجري دائمًا)
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { seed, launch, login, api, BASE } = require('./lib.cjs');

const OUT = 'dev/out/more/';
const SH = 'dev/shots/more/';
fs.mkdirSync(OUT, { recursive: true });
fs.mkdirSync(SH, { recursive: true });
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, ms = 9000, what = '') => {
  const t = Date.now(); let last;
  for (;;) {
    try { if (await fn()) return true; } catch (e) { last = e; }
    if (Date.now() - t > ms) throw new Error(`انتهت المهلة: ${what}${last ? ' (' + String(last.message).split('\n')[0] + ')' : ''}`);
    await sleep(120);
  }
};
const go = async (p, hash, sel) => { const u = `${BASE}/index.html#${hash}`; if (p.url() === u) await p.reload(); else await p.goto(u); if (sel) await p.waitForSelector(sel, { timeout: 12000 }); };
const shot = async (p, f, full = false) => { await sleep(400); await p.screenshot({ path: SH + f, fullPage: full }); };
const footBtn = (p, name) => p.locator('.sheet-foot').last().getByRole('button', { name, exact: true });
const rejects = async (fn) => { try { await fn(); return false; } catch { return true; } };
const ONLY = (process.env.ONLY || '').split('').filter(Boolean);
let secNo = 0;
async function section(name, page, fn) {
  if (ONLY.length && !ONLY.includes(name[0])) return;
  console.log(name);
  try { await fn(); } catch (e) {
    fails.push(`${name}: ${String(e.message).split('\n')[0]}`);
    console.log('  ✗ استثناء:', String(e.message).split('\n').slice(0, 3).join(' | '));
    try { await page.screenshot({ path: `${SH}ERR-${++secNo}.png` }); } catch { /* تجاهل */ }
  }
}
const noOverflow = async (p, what) => {
  const o = await p.evaluate(() => {
    const W = document.documentElement.clientWidth; const bad = [];
    const inScroller = (el) => { for (let e = el.parentElement; e && e !== document.body; e = e.parentElement) { const ox = getComputedStyle(e).overflowX; if (ox === 'auto' || ox === 'scroll') return true; } return false; };
    document.querySelectorAll('body *').forEach((el) => {
      const r = el.getBoundingClientRect();
      if (r.width <= 1 || r.height <= 1) return;
      if ((r.right > W + 1 || r.left < -1) && !inScroller(el)) bad.push(`${el.tagName.toLowerCase()}.${String(el.className).slice(0, 30)} [${Math.round(r.left)},${Math.round(r.right)}]`);
    });
    return { W, sw: document.documentElement.scrollWidth, bad: bad.slice(0, 5) };
  });
  ok(o.sw <= o.W + 1 && o.bad.length === 0, `بلا تجاوز أفقي: ${what}${o.bad.length ? ' ← ' + o.bad.join(' | ') : ''}`);
};

// ---------- أدوات عامة
const numOf = (s) => { const m = String(s ?? '').replace(/[‎‏‪-‮⁦-⁩]/g, '').replace(/−/g, '-').replace(/,/g, '').match(/-?\d+(?:\.\d+)?/); return m ? Number(m[0]) : NaN; };
const DIAC = '[\\u064B-\\u0652\\u0670]*';
const lbl = (s) => new RegExp(s.replace(/[ً-ْٰ]/g, '').split('').map((c) => c.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join(DIAC));
const stat = async (p, label) => (await p.locator('.stat').filter({ has: p.locator('.l', { hasText: lbl(label) }) }).first().locator('.v').innerText()).trim();
const statCount = (p, label) => p.locator('.stat').filter({ has: p.locator('.l', { hasText: lbl(label) }) }).count();
const todayCairo = () => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Africa/Cairo' }).format(new Date());
const addDays = (iso, n) => { const d = new Date(`${iso}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const rowsOf = (r) => (Array.isArray(r) ? r : (r && r.rows) || []);
const sameSet = (a, b) => a.length === b.length && [...a].sort().join('\u0001') === [...b].sort().join('\u0001');
const near = (a, b, t = 0.06) => Math.abs(Number(a) - Number(b)) <= t;
const dbSql = (q) => execFileSync('bash', [path.join(__dirname, '..', 'db.sh'), 'psql', '-qAt', '-c', q], { encoding: 'utf8' });
const py = (script, ...args) => execFileSync('python3', ['-I', path.join(__dirname, 'py', script), ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
const pdfInfo = (f) => {
  const t = execFileSync('pdfinfo', [f], { encoding: 'utf8' });
  const m = /Page size:\s+([\d.]+) x ([\d.]+) pts/.exec(t);
  return { pages: Number(/Pages:\s+(\d+)/.exec(t)[1]), w: Number(m[1]), h: Number(m[2]) };
};
const pdfText = (f, n) => execFileSync('pdftotext', ['-f', String(n), '-l', String(n), '-layout', f, '-'], { encoding: 'utf8' });
const closeSheet = async (p) => {
  await p.keyboard.press('Escape');
  try { await until(async () => (await p.locator('.sheet').count()) === 0, 2500, 'إغلاق النافذة'); } catch { await p.locator('.sheet button[aria-label="إغلاق"]').last().click(); await until(async () => (await p.locator('.sheet').count()) === 0, 3000, 'إغلاق النافذة'); }
};
const pickDownload = async (p, clicker, file) => { const [d] = await Promise.all([p.waitForEvent('download', { timeout: 25000 }), clicker()]); await d.saveAs(file); return d.suggestedFilename(); };
const mkAssistant = async (owner, name, canCollect, centers) => {
  const inv = await owner.rpc('create_invite', { p_name: name, p_centers: centers, p_can_collect: canCollect });
  const email = `as${Date.now()}${Math.floor(Math.random() * 1e4)}@test.dev`;
  const su = await api('/auth/v1/signup', { email, password: 'secret123' }, null, owner.anon);
  await api('/rest/v1/rpc/redeem_invite', { p_code: inv.code, p_name: name }, su.access_token, owner.anon);
  return { email, password: 'secret123', rpc: (fn, args) => api(`/rest/v1/rpc/${fn}`, args || {}, su.access_token, owner.anon) };
};
const newOrg = async (centerName, groupNames) => {
  const u = await seed({ demo: false });
  await u.rpc('save_center', { p: { name: centerName } });
  const c = (await u.rpc('get_config', {})).centers[0];
  for (const n of groupNames) await u.rpc('save_group', { p: { center_id: c.id, name: n, billing_mode: 'per_session', session_price: 50 } });
  const cfg = await u.rpc('get_config', {});
  return { u, center: c, groups: Object.fromEntries(cfg.groups.map((g) => [g.name, g])) };
};

(async () => {
  // ================================================================== الإعداد
  const owner = await seed({ demo: true });
  const cfgA = await owner.rpc('get_config', {});
  const today = todayCairo();
  const yesterday = addDays(today, -1);
  // أكبر مجموعة طلابًا في بيانات العرض
  let gA = null; let gAStudents = [];
  for (const g of cfgA.groups) {
    const rows = rowsOf(await owner.rpc('list_students', { p_group_id: g.id, p_status: 'active', p_order: 'name', p_limit: 200, p_offset: 0 }));
    if (rows.length > gAStudents.length) { gA = g; gAStudents = rows; }
  }
  // نشاط اليوم: ثلاثة حاضرين ودفعة، حتى تكون أرقام «اليوم» غير صفرية
  await owner.rpc('ensure_sessions', {});
  const td = await owner.rpc('get_today', {});
  const sess = td.sessions.find((s) => s.status === 'open' && s.group_id === gA.id) || td.sessions.find((s) => s.status === 'open') || td.sessions[0];
  if (sess) {
    const roster = await owner.rpc('session_roster', { p_session_id: sess.id });
    const rs = roster.rows.filter((r) => r.student_id).slice(0, 3);
    for (const r of rs) await owner.rpc('checkin', { p_session_id: sess.id, p_student_id: r.student_id, p_method: 'manual' });
    if (rs[0]) await owner.rpc('collect_payment', { p_student_id: rs[0].student_id, p_amount: 75, p_session_id: sess.id });
  }
  const as1 = await mkAssistant(owner, 'هالة', true, cfgA.centers.map((c) => c.id));
  const as2 = await mkAssistant(owner, 'منى', false, cfgA.centers.map((c) => c.id));

  // مساحة ب (فارغة): للاستيراد والمحذوفات والسجل وورقة الطباعة الطويلة
  const OB = await newOrg('سنتر الاستيراد', ['مجموعة 1', 'مجموعة 2', 'مجموعة كبيرة', 'مجموعة للحذف']);
  const B = OB.u;
  await B.rpc('generate_cards', { p_count: 100 }); // 10001–10100
  const FN = ['أحمد', 'محمد', 'محمود', 'علي', 'حسن', 'حسين', 'إبراهيم', 'عمر', 'يوسف', 'مصطفى'];
  const LN = ['سعيد', 'رمضان', 'الشافعي', 'عبد الله', 'فؤاد', 'منصور', 'النجار'];
  const bulk = [];
  for (let i = 0; i < 70; i++) bulk.push({ name: `${FN[i % 10]} ${LN[Math.floor(i / 10)]}`, father_phone: `0101000${1000 + i}`, primary: 'father' });
  await B.rpc('import_students', { p_rows: bulk, p_center_id: OB.center.id, p_group_id: OB.groups['مجموعة كبيرة'].id, p_auto_cards: true });
  // مساحة ج: لطالب بنفس الكود ورقم الهاتف في سنتر آخر (بوابة بعدة نتائج)
  const OC = await newOrg('سنتر آخر', ['مجموعة ج']);
  await OC.u.rpc('generate_cards', { p_start: 10095, p_count: 3 });
  const rnd8 = () => String(Math.floor(10000000 + Math.random() * 89999999)).slice(0, 8);
  const phoneX = `010${rnd8()}`; const phoneM = `011${rnd8()}`; const phoneZ = `012${rnd8()}`;
  const stuX = gAStudents[0];
  await owner.rpc('update_student', { p_student_id: stuX.id, p: { father_phone: phoneX } });
  await B.rpc('register_student', { p_center_id: OB.center.id, p_group_id: OB.groups['مجموعة 1'].id, p_name: 'ابن المعلم الأول', p_father_phone: phoneM, p_code: '10095' });
  await OC.u.rpc('register_student', { p_center_id: OC.center.id, p_group_id: OC.groups['مجموعة ج'].id, p_name: 'ابن المعلم الثاني', p_father_phone: phoneM, p_code: '10095' });
  await B.rpc('register_student', { p_center_id: OB.center.id, p_group_id: OB.groups['مجموعة 1'].id, p_name: 'طالب القفل', p_father_phone: phoneZ, p_code: '10096' });
  console.log(`إعداد: مجموعة العرض «${gA.name}» (${gAStudents.length} طالبًا)، اليوم ${today}`);

  // ---------- المتصفحات
  const bad = []; const allLogs = [];
  const watch = (b) => { allLogs.push(b.logs); b.page.on('response', async (r) => { if (r.status() >= 400) { let t = ''; try { t = (await r.text()).slice(0, 160); } catch { /* تجاهل */ } bad.push(`${(r.url().split('/rpc/')[1] || r.url()).split('?')[0]} ${r.status()} ${t}`); } }); b.page.setDefaultTimeout(10000); return b; };
  const M = watch(await launch({ width: 390, height: 844, scale: 1 }));
  const page = M.page;
  await login(page, owner);
  const MB = watch(await launch({ width: 390, height: 844, scale: 1 }));
  await login(MB.page, B);
  const pb = MB.page;
  const closers = [M, MB];

  try {
    // ================================================================== A
    await section('A. المزيد: القائمة والمظهر والخروج', page, async () => {
      await go(page, '/more', '.mr-me');
      const links = ['analytics', 'alerts', 'messages', 'print', 'cards', 'data', 'settings'];
      const have = {};
      for (const l of links) have[l] = await page.locator(`a[href$="/more/${l}"]`).count();
      ok(links.every((l) => have[l] === 1), `المالك يرى كل البنود ${JSON.stringify(have)}`);
      ok(/المعلم/.test(await page.locator('.mr-me').innerText()), 'بطاقة الحساب تعرض دور المعلم');
      const theme = () => page.evaluate(() => document.documentElement.dataset.theme || '');
      const bg = () => page.evaluate(() => getComputedStyle(document.body).backgroundColor);
      const seg = (t) => page.locator('.mr-theme .segmented button', { hasText: t });
      await seg('داكن').click(); await until(async () => (await theme()) === 'dark', 3000, 'داكن');
      const bgDark = await bg();
      await seg('فاتح').click(); await until(async () => (await theme()) === 'light', 3000, 'فاتح');
      const bgLight = await bg();
      ok(bgDark !== bgLight, `الخلفية تتغير مع المظهر (${bgLight} ↔ ${bgDark})`);
      ok((await page.evaluate(() => localStorage.getItem('tp-theme'))) === 'light', 'المظهر محفوظ على الجهاز');
      await seg('تلقائي').click(); await until(async () => (await theme()) === '', 3000, 'تلقائي');
      // الخروج: إلغاء ثم تأكيد
      await page.locator('.item', { hasText: 'تسجيل الخروج' }).first().click();
      await until(async () => (await page.locator('.sheet').count()) === 1, 4000, 'نافذة التأكيد');
      await footBtn(page, 'إلغاء').click();
      await until(async () => (await page.locator('.sheet').count()) === 0, 3000, 'إغلاق');
      ok((await page.locator('.tabbar').count()) > 0, 'إلغاء الخروج يُبقي المستخدم داخل التطبيق');
      await page.locator('.item', { hasText: 'تسجيل الخروج' }).first().click();
      await until(async () => (await page.locator('.sheet').count()) === 1, 4000, 'نافذة التأكيد 2');
      await footBtn(page, 'تسجيل الخروج').click();
      await until(async () => (await page.locator('input[type=password]').count()) > 0, 8000, 'شاشة الدخول');
      ok(true, 'تأكيد الخروج يعيد لشاشة الدخول');
      await login(page, owner);
      await noOverflow(page, 'المزيد');

      // المساعد: بنود المتابعة والطباعة فقط
      const H = watch(await launch({ width: 390, height: 844, scale: 1 })); closers.push(H);
      await login(H.page, as1);
      await go(H.page, '/more', '.mr-me');
      const hv = {};
      for (const l of links) hv[l] = await H.page.locator(`a[href$="/more/${l}"]`).count();
      ok(['analytics', 'alerts', 'messages', 'print'].every((l) => hv[l] === 1) && ['cards', 'data', 'settings'].every((l) => hv[l] === 0), `المساعد: متابعة وطباعة فقط ${JSON.stringify(hv)}`);
      ok(/مساعد/.test(await H.page.locator('.mr-me').innerText()) && /هالة/.test(await H.page.locator('.mr-me').innerText()), 'بطاقة المساعد تعرض الاسم والدور');
    });

    // ================================================================== B
    await section('B. التحليلات', page, async () => {
      // ---- اليوم
      const at = await owner.rpc('analytics_today', {});
      await go(page, '/more/analytics', '.an-sum');
      await until(async () => numOf(await stat(page, 'حاضرون')) === Number(at.present), 8000, 'حاضرون');
      ok(numOf(await stat(page, 'غائبون')) === Number(at.absent), `غائبون ${at.absent}`);
      ok(numOf(await stat(page, 'المحصل')) === Number(at.collected) && Number(at.collected) >= 75, `المحصّل اليوم ${at.collected}`);
      ok(numOf(await stat(page, 'إجمالي المتأخرات')) === Number(at.outstanding_total), `المتأخرات ${at.outstanding_total}`);
      ok(/من\s*\d+\s*متوقع/.test(await page.locator('.stat', { hasText: 'حاضرون' }).first().innerText()) && numOf((await page.locator('.stat', { hasText: 'حاضرون' }).first().locator('.tiny').innerText())) === Number(at.expected), `المتوقع ${at.expected}`);
      ok((await page.locator('.an-time').count()) === at.sessions.length, `عدد الحصص ${at.sessions.length}`);
      await page.locator('a.an-link', { hasText: 'إجمالي المتأخرات' }).click();
      await page.waitForURL(/#\/accounts\/overdue/);
      ok(true, 'بطاقة المتأخرات تفتح قائمة المتأخرين');
      await go(page, '/more/analytics', '.an-sum');
      await page.getByRole('button', { name: 'اليوم السابق' }).click();
      const ay = await owner.rpc('analytics_today', { p_date: yesterday });
      await until(async () => numOf(await stat(page, 'حاضرون')) === Number(ay.present) && numOf(await stat(page, 'المحصل')) === Number(ay.collected), 8000, 'أرقام أمس');
      ok(true, `أرقام أمس تطابق الخادم (حضور ${ay.present}، محصّل ${ay.collected})`);
      ok((await page.getByRole('button', { name: 'اليوم التالي' }).isEnabled()) && !(await page.getByRole('button', { name: 'اليوم التالي' }).isDisabled()), 'زر اليوم التالي مفعّل بعد الرجوع');
      await page.getByRole('button', { name: 'اليوم التالي' }).click();
      await until(async () => (await page.getByRole('button', { name: 'اليوم التالي' }).isDisabled()), 5000, 'اليوم التالي معطّل عند اليوم');
      ok(true, 'لا يمكن تجاوز اليوم');

      // ---- المجموعات
      await go(page, '/more/analytics?tab=groups', '.an-sum');
      await page.locator('select[aria-label="المجموعة"]').selectOption(gA.id);
      const from30 = addDays(today, -29);
      const ag = await owner.rpc('analytics_group', { p_group_id: gA.id, p_from: from30, p_to: today });
      await until(async () => near(numOf(await stat(page, 'متوسط الحضور')), ag.attendance_pct, 0.06), 8000, 'متوسط الحضور');
      ok(near(numOf(await stat(page, 'الواجب المكتمل')), ag.homework_pct), `الواجب ${ag.homework_pct}`);
      ok(near(numOf(await stat(page, 'متوسط الدرجات')), ag.avg_score_pct), `الدرجات ${ag.avg_score_pct}`);
      ok(numOf(await stat(page, 'عدد الطلاب')) === Number(ag.group.students), `عدد الطلاب ${ag.group.students}`);
      const sess30 = (ag.sessions || []).slice(-24);
      ok((await page.locator('.ch-col').count()) === sess30.length, `أعمدة الرسم ${sess30.length}`);
      const wantBad = sess30.filter((s) => Number(s.absent) > 0).length;
      ok((await page.locator('.ch-col .ch-stack i.k-bad').count()) === wantBad, `أعمدة فيها غياب ${wantBad}`);
      // ترتيب الطلاب: الأضعف حضورًا ثم الاسم
      const key = (s, k) => (s[k] === null || s[k] === undefined ? Infinity : Number(s[k]));
      const students = (ag.students || []).slice();
      const orderBy = (k) => students.slice().sort((a, b) => (key(a, k) - key(b, k)) || a.name.localeCompare(b.name, 'ar')).map((s) => s.name);
      const names = () => page.locator('.an-stu-n b').allInnerTexts().then((a) => a.map((x) => x.trim()));
      const wantAtt = orderBy('att_pct');
      ok(JSON.stringify(await names()) === JSON.stringify(wantAtt), 'الترتيب الافتراضي: الأضعف حضورًا');
      await page.locator('.chip', { hasText: 'الاسم' }).first().click();
      const wantName = students.slice().sort((a, b) => a.name.localeCompare(b.name, 'ar')).map((s) => s.name);
      await until(async () => JSON.stringify(await names()) === JSON.stringify(wantName), 4000, 'ترتيب الاسم');
      ok(true, 'ترتيب الاسم');
      await page.locator('.chip', { hasText: 'الأضعف واجبًا' }).first().click();
      await until(async () => JSON.stringify(await names()) === JSON.stringify(orderBy('hw_pct')), 4000, 'ترتيب الواجب');
      ok(true, 'ترتيب الأضعف واجبًا');
      ok((await page.locator('.an-stu-n').count()) === students.length, `صفوف الطلاب ${students.length}`);
      await page.locator('.segmented button', { hasText: 'كل المدة' }).click();
      const agAll = await owner.rpc('analytics_group', { p_group_id: gA.id });
      await until(async () => near(numOf(await stat(page, 'متوسط الحضور')), agAll.attendance_pct), 8000, 'كل المدة');
      ok(true, `«كل المدة» تطابق الخادم (${agAll.attendance_pct}%)`);
      await noOverflow(page, 'التحليلات: المجموعات');

      // ---- المالية (المالك)
      await go(page, '/more/analytics?tab=finance', '.an-sum');
      const monthFrom = `${today.slice(0, 7)}-01`;
      const calc = (f) => { const months = Number(f.months) || 1; let col = 0; let sh = 0; let rent = 0; let ex = 0; for (const c of f.centers) { const x = Number(c.collected) || 0; col += x; sh += x * (Number(c.share_pct) || 0) / 100; rent += (Number(c.rent_monthly) || 0) * months; ex += Number(c.expenses) || 0; } const gen = Number(f.general_expenses) || 0; return { col, sh, rent, ex: ex + gen, net: col - sh - rent - ex - gen }; };
      const fm = await owner.rpc('analytics_finance', { p_from: monthFrom, p_to: today });
      const cm = calc(fm);
      await until(async () => near(numOf(await stat(page, 'المحصل')), cm.col, 0.6), 8000, 'المحصّل الشهري');
      ok(near(numOf(await stat(page, 'صافي الربح التقديري')), cm.net, 0.6), `الصافي ${cm.net.toFixed(2)}`);
      ok(near(numOf(await stat(page, 'المصروفات')), cm.ex, 0.6), `المصروفات ${cm.ex}`);
      ok(near(numOf(await stat(page, 'المتأخرات الحالية')), fm.outstanding_total, 0.6), 'المتأخرات الحالية');
      const dl = await page.locator('.an-net dl > div').evaluateAll((rs) => rs.map((r) => ({ cls: r.className, v: r.querySelector('dd').textContent })));
      ok(dl.length >= 3, `تفصيل الصافي ${dl.length} بنود`);
      const first = numOf(dl[0].v); const minus = dl.filter((x) => /minus/.test(x.cls)).reduce((s, x) => s + numOf(x.v), 0); const total = numOf(dl[dl.length - 1].v);
      ok(near(first - minus, total, 0.6) && near(total, cm.net, 0.6), `تفصيل الصافي حسابيًا: ${first} − ${minus} = ${total}`);
      await page.locator('.chip', { hasText: 'اليوم' }).first().click();
      const ft = await owner.rpc('analytics_finance', { p_from: today, p_to: today });
      await until(async () => near(numOf(await stat(page, 'المحصل')), calc(ft).col, 0.6), 8000, 'اليوم');
      ok(near(numOf(await stat(page, 'المحصل')), calc(ft).col, 0.6) && calc(ft).col >= 75, `محصّل اليوم ${calc(ft).col}`);
      // مخصص
      await page.locator('.chip', { hasText: 'مخصص' }).first().click();
      const cf = addDays(today, -60); const ct = addDays(today, -31);
      await page.locator('input[type=date]').nth(0).fill(cf);
      await page.locator('input[type=date]').nth(1).fill(ct);
      const fc = await owner.rpc('analytics_finance', { p_from: cf, p_to: ct });
      await until(async () => near(numOf(await stat(page, 'المحصل')), calc(fc).col, 0.6), 8000, 'نطاق مخصص');
      ok(true, `نطاق مخصص ${cf} → ${ct}: ${calc(fc).col}`);
      // سنتر محدد
      if (cfgA.centers.length > 1) {
        await page.locator('.chip', { hasText: 'هذا الشهر' }).first().click();
        await page.locator('select[aria-label="السنتر"]').selectOption(cfgA.centers[0].id);
        const f1 = await owner.rpc('analytics_finance', { p_from: monthFrom, p_to: today, p_center_id: cfgA.centers[0].id });
        await until(async () => near(numOf(await stat(page, 'المحصل')), calc(f1).col, 0.6) && near(numOf(await stat(page, 'صافي الربح التقديري')), calc(f1).net, 0.6), 8000, 'سنتر محدد');
        ok(true, `سنتر «${cfgA.centers[0].name}»: صافي ${calc(f1).net.toFixed(2)}`);
      }
      await noOverflow(page, 'التحليلات: المالية');

      // ---- المساعد القادر على التحصيل: المالية بلا صافٍ ولا حصة ولا إيجار
      const f1 = await as1.rpc('analytics_finance', {});
      ok(f1.is_owner === false && f1.centers.every((c) => !Number(c.share_pct) && !Number(c.rent_monthly)), 'الخادم لا يعيد النسبة والإيجار للمساعد');
      const H = watch(await launch({ width: 390, height: 844, scale: 1 })); closers.push(H);
      await login(H.page, as1);
      await go(H.page, '/more/analytics?tab=finance', '.an-sum');
      await until(async () => (await statCount(H.page, 'المحصل')) === 1, 8000, 'مالية المساعد');
      ok((await statCount(H.page, 'صافي الربح التقديري')) === 0 && (await H.page.locator('.an-net').count()) === 0, 'المساعد لا يرى الصافي ولا تفصيله');
      ok(!/حصة السنتر|الإيجار/.test(await H.page.locator('body').innerText()), 'المساعد لا يرى حصة السنتر ولا الإيجار');
      // ---- المساعد بلا تحصيل: لا مالية
      const H2 = watch(await launch({ width: 390, height: 844, scale: 1 })); closers.push(H2);
      await login(H2.page, as2);
      await go(H2.page, '/more/analytics', '.an-sum');
      ok((await H2.page.locator('.tabs .tab').count()) === 2 && (await statCount(H2.page, 'المحصل')) === 0 && (await statCount(H2.page, 'إجمالي المتأخرات')) === 0, 'بلا صلاحية تحصيل: لا مالية ولا متأخرات');
      ok(await rejects(() => as2.rpc('analytics_finance', {})), 'الخادم يرفض المالية للمساعد بلا تحصيل');
      const at2 = await as2.rpc('analytics_today', {});
      ok(at2.collected === null || at2.collected === undefined, `analytics_today لا تكشف المحصّل لمن لا يحصّل (${at2.collected})`);
      ok(at2.outstanding_total === null || at2.outstanding_total === undefined, `ولا إجمالي المتأخرات (${at2.outstanding_total})`);
    });

    // ================================================================== C
    await section('C. التنبيهات', page, async () => {
      const alNames = () => page.locator('.al-name').evaluateAll((els) => els.map((e) => (e.childNodes[0].textContent || '').trim()));
      const kinds = [['absent2', 'غياب متكرر'], ['owes', 'متأخرات'], ['homework', 'واجب ناقص'], ['low_scores', 'درجات منخفضة']];
      const api0 = {};
      for (const [k] of kinds) api0[k] = (await owner.rpc('alert_list', { p_kind: k })).rows;
      await go(page, '/more/alerts', '.chips');
      for (const [k, l] of kinds) {
        const chip = page.locator('.chip', { hasText: l }).first();
        await until(async () => numOf(await chip.locator('.al-n').innerText()) === api0[k].length, 9000, `عدّاد ${l}`);
      }
      ok(true, `العدّادات تطابق الخادم: ${kinds.map(([k, l]) => `${l}=${api0[k].length}`).join('، ')}`);
      const [k1, l1] = kinds.filter(([k]) => api0[k].length >= 3).sort((a, b) => api0[b[0]].length - api0[a[0]].length)[0] || kinds.find(([k]) => api0[k].length > 0);
      await page.locator('.chip', { hasText: l1 }).first().click();
      const n = api0[k1].length;
      await until(async () => (await page.locator('.al-row').count()) === n, 8000, 'صفوف القائمة');
      ok(sameSet((await alNames()), api0[k1].map((r) => r.name)), `قائمة «${l1}» تطابق الخادم (${n})`);
      ok(numOf(await page.locator('.row.between .small.muted').first().innerText()) === n, 'كل الصفوف مختارة افتراضيًا');
      // استبعاد أول طالب
      const firstName = (await alNames())[0];
      await page.locator(`input[aria-label="تحديد ${firstName}"]`).uncheck();
      await until(async () => numOf(await page.locator('.al-bar > span').innerText()) === n - 1, 4000, 'عدّاد المختارين');
      ok(true, `استبعاد «${firstName}» يخفّض المختارين إلى ${n - 1}`);
      // الإرسال
      await page.getByRole('button', { name: 'إرسال رسالة' }).click();
      await page.waitForSelector('.sheet .list .item');
      await until(async () => (await page.locator('.sheet .list .item').count()) === n - 1, 8000, 'صفوف طابور الإرسال');
      const qn = (await page.locator('.sheet .list .item .item-title').allInnerTexts()).map((x) => x.trim());
      ok(qn.length === n - 1 && !qn.includes(firstName), `طابور الإرسال فيه ${qn.length} طالبًا بدون المستبعد`);
      await shot(page, 'c-queue.png');
      await closeSheet(page);
      // الطباعة
      await page.evaluate(() => { window.__printed = 0; window.print = () => { window.__printed += 1; }; });
      await page.getByRole('button', { name: 'طباعة', exact: true }).click();
      ok((await page.evaluate(() => window.__printed)) === 1, 'زر الطباعة يستدعي window.print');
      ok((await page.locator('.print-only.al-print tbody tr').count()) === n - 1, `جدول الطباعة فيه المختارون فقط (${n - 1})`);
      ok(/متأخرات|غياب|واجب|درجات/.test(await page.locator('.print-only.al-print').first().innerText()), 'عنوان ورقة الطباعة');
      await page.getByLabel(/تحديد الكل/).setChecked(false).catch(() => {});
      await page.locator('label.check', { hasText: 'تحديد الكل' }).locator('input').check();
      await until(async () => numOf(await page.locator('.al-bar > span').innerText()) === n, 4000, 'تحديد الكل');
      ok(true, 'تحديد الكل يعيد المختارين كلهم');
      // مرشّح المجموعة
      let gSel = null;
      for (const g of cfgA.groups) { const r = (await owner.rpc('alert_list', { p_kind: k1, p_group_id: g.id })).rows; if (r.length > 0 && r.length < n) { gSel = { g, r }; break; } if (!gSel && r.length > 0) gSel = { g, r }; }
      await page.locator('select[aria-label="المجموعة"]').selectOption(gSel.g.id);
      await until(async () => (await page.locator('.al-row').count()) === gSel.r.length, 8000, 'مرشّح المجموعة');
      ok(sameSet((await alNames()), gSel.r.map((r) => r.name)), `مرشّح المجموعة «${gSel.g.name}» (${gSel.r.length})`);
      await page.locator('select[aria-label="المجموعة"]').selectOption('');
      // عتبة المتأخرات
      await page.locator('.chip', { hasText: 'متأخرات' }).first().click();
      await page.locator('input[aria-label="الحد الأدنى للمبلغ"]').fill('1000');
      const o1000 = (await owner.rpc('alert_list', { p_kind: 'owes', p_threshold: 1000 })).rows;
      await until(async () => (await page.locator('.al-row').count()) === o1000.length, 9000, 'عتبة المتأخرات');
      ok(true, `عتبة المتأخرات ≥ 1000 → ${o1000.length} (من ${api0.owes.length})`);
      await page.locator('input[aria-label="الحد الأدنى للمبلغ"]').fill('');
      // عتبة الدرجات
      await page.locator('.chip', { hasText: 'درجات منخفضة' }).first().click();
      await page.locator('input[aria-label="حد الدرجات"]').fill('95');
      const l95 = (await owner.rpc('alert_list', { p_kind: 'low_scores', p_threshold: 95 })).rows;
      await until(async () => (await page.locator('.al-row').count()) === l95.length, 9000, 'عتبة الدرجات');
      ok(true, `عتبة الدرجات < 95% → ${l95.length}`);
      await noOverflow(page, 'التنبيهات');
      // المساعد بلا تحصيل: لا متأخرات
      const H2 = watch(await launch({ width: 390, height: 844, scale: 1 })); closers.push(H2);
      await login(H2.page, as2);
      await go(H2.page, '/more/alerts', '.chips');
      ok((await H2.page.locator('.chip', { hasText: 'متأخرات' }).count()) === 0 && (await H2.page.locator('.chip', { hasText: 'غياب متكرر' }).count()) === 1, 'المساعد بلا تحصيل لا يرى قائمة المتأخرات');
      ok(await rejects(() => as2.rpc('alert_list', { p_kind: 'owes' })), 'الخادم يرفض قائمة المتأخرات لمن لا يحصّل');
    });

    // ================================================================== D
    await section('D. أوراق الطباعة', page, async () => {
      await go(page, '/more/print', '.ps-paper');
      const pick = async (gid) => { await page.locator('.ps-opts select').first().selectOption(gid); };
      await pick(gA.id);
      await until(async () => (await page.locator('.ps-tbl tbody tr').count()) === gAStudents.length, 8000, 'صفوف الكشف');
      const nm = (await page.locator('.ps-tbl tbody td.c-n').allInnerTexts()).map((x) => x.trim());
      ok(JSON.stringify(nm) === JSON.stringify(gAStudents.map((s) => s.name)), `كشف الحضور: ${nm.length} طالبًا بالترتيب الأبجدي`);
      ok((await page.locator('.ps-tbl thead th.c-x').count()) === 12, 'كشف الحضور: 12 عمود حصص افتراضيًا');
      await page.locator('.segmented button', { hasText: /^20$/ }).click();
      await until(async () => (await page.locator('.ps-tbl thead th.c-x').count()) === 20, 4000, '20 عمودًا');
      ok(true, 'اختيار 20 حصة');
      await page.locator('.segmented button', { hasText: 'عرضي' }).click();
      await until(async () => (await page.locator('.ps-paper.landscape').count()) === 1, 3000, 'عرضي');
      ok(await page.evaluate(() => [...document.querySelectorAll('style')].some((s) => /@page\s*\{[^}]*A4\s+landscape/.test(s.textContent))), 'قاعدة @page تتبع الاتجاه (A4 landscape)');
      // طباعة فعلية إلى PDF
      await page.emulateMedia({ media: 'print' });
      const vis = await page.evaluate(() => ({
        chrome: [...document.querySelectorAll('.no-print')].every((e) => getComputedStyle(e).display === 'none'),
        tabbar: !document.querySelector('.tabbar') || getComputedStyle(document.querySelector('.tabbar')).display === 'none',
        paper: getComputedStyle(document.querySelector('.ps-paper')).boxShadow === 'none',
      }));
      ok(vis.chrome && vis.tabbar && vis.paper, `وضع الطباعة يخفي الواجهة ${JSON.stringify(vis)}`);
      const pdfL = `${OUT}print-landscape.pdf`;
      await page.pdf({ path: pdfL, preferCSSPageSize: true, printBackground: true });
      const iL = pdfInfo(pdfL);
      ok(iL.w > iL.h && Math.abs(iL.w - 841.9) < 3 && Math.abs(iL.h - 595.3) < 3, `PDF عرضي A4 (${iL.w.toFixed(0)}×${iL.h.toFixed(0)}، ${iL.pages} صفحة)`);
      await page.emulateMedia({ media: null });
      await page.locator('.segmented button', { hasText: 'طولي' }).click();
      await page.locator('.segmented button', { hasText: 'كشف درجات' }).click();
      await until(async () => (await page.locator('.ps-tbl thead th.c-x').count()) === 6, 4000, 'كشف الدرجات');
      ok(true, 'كشف الدرجات: 6 أعمدة افتراضيًا');
      // كشف التحصيل
      await page.locator('.segmented button', { hasText: 'كشف تحصيل' }).click();
      await until(async () => (await page.locator('.ps-tbl tbody tr').count()) === gAStudents.length, 6000, 'كشف التحصيل');
      // الأرصدة بعد نشاط اليوم (تغيّرت منذ الإعداد): نجلبها من جديد
      const fresh = rowsOf(await owner.rpc('list_students', { p_group_id: gA.id, p_status: 'active', p_order: 'name', p_limit: 200, p_offset: 0 }));
      const bal = fresh.map((s) => Number(s.balance) || 0);
      const cells = await page.locator('.ps-tbl tbody tr').evaluateAll((trs) => trs.map((r) => (r.querySelector('td.c-b') ? r.querySelector('td.c-b').textContent : '')));
      ok(cells.length === bal.length && cells.every((c, i) => (bal[i] > 0 ? near(numOf(c), bal[i], 0.01) : !/\d/.test(c))), `أرصدة كشف التحصيل تطابق الخادم (${bal.filter((x) => x > 0).length} متأخرًا) ${cells.join('|')} ≟ ${bal.join('|')}`);
      const owesN = bal.filter((x) => x > 0).length; const owedSum = bal.reduce((a, b) => a + (b > 0 ? b : 0), 0);
      const sumTxt = await page.locator('.no-print .row.between .small.muted').first().innerText();
      ok(owesN === 0 || near(numOf(sumTxt.slice(sumTxt.indexOf('المتأخرات'))), owedSum, 0.01), `ملخص الكشف يعرض مجموع المتأخرات ${owedSum} («${sumTxt.replace(/\s+/g, ' ')}»)`);
      if (owesN > 0) {
        await page.locator('label.check', { hasText: 'المتأخرون فقط' }).locator('input').check();
        await until(async () => (await page.locator('.ps-tbl tbody tr').count()) === owesN, 6000, 'المتأخرون فقط');
        ok(true, `«المتأخرون فقط» → ${owesN} صفًا`);
      }
      await noOverflow(page, 'أوراق الطباعة');
      await shot(page, 'm-print.png');

      // ورقة طويلة (70 طالبًا): عدة صفحات والرأس يتكرر
      await go(pb, '/more/print', '.ps-paper');
      await pb.locator('.ps-opts select').first().selectOption(OB.groups['مجموعة كبيرة'].id);
      await until(async () => (await pb.locator('.ps-tbl tbody tr').count()) === 70, 8000, '70 صفًا');
      await pb.emulateMedia({ media: 'print' });
      const thead = await pb.evaluate(() => getComputedStyle(document.querySelector('.ps-tbl thead')).display);
      ok(thead === 'table-header-group', 'رأس الجدول يتكرر في كل صفحة مطبوعة (table-header-group)');
      const pdfP = `${OUT}print-portrait70.pdf`;
      await pb.pdf({ path: pdfP, preferCSSPageSize: true, printBackground: true });
      const iP = pdfInfo(pdfP);
      ok(iP.h > iP.w && Math.abs(iP.w - 595.3) < 3 && iP.pages >= 2 && iP.pages <= 4, `PDF طولي A4 لـ70 طالبًا: ${iP.pages} صفحات`);
      const marks = []; for (let i = 1; i <= iP.pages; i++) marks.push((pdfText(pdfP, i).match(/#/g) || []).length);
      ok(marks.every((m) => m === 1), `رأس الجدول (#) يظهر مرة في كل صفحة: ${marks.join(',')}`);
      const rowsPer = []; for (let i = 1; i <= iP.pages; i++) rowsPer.push((pdfText(pdfP, i).match(/^\s*\d+\s/gm) || []).length);
      console.log(`    صفوف مقروءة بكل صفحة: ${rowsPer.join(' / ')}`);
      await pb.emulateMedia({ media: null });
      execFileSync('pdftoppm', ['-r', '45', '-png', pdfP, `${OUT}p70`]);
      execFileSync('pdftoppm', ['-r', '60', '-png', '-f', '1', '-l', '1', pdfL, `${OUT}pl`]);
    });

    // ================================================================== E
    await section('E. التصدير', page, async () => {
      // اسم يبدأ بعلامة صيغة: يجب ألا يُنفَّذ في Excel
      const evil = '=HYPERLINK("http://evil.test","x")';
      const gen = await owner.rpc('generate_cards', { p_count: 5 });
      let evilOk = true;
      try { await owner.rpc('register_student', { p_center_id: gA.center_id, p_group_id: gA.id, p_name: evil, p_father_phone: '01012349999', p_code: gen.codes[0] }); } catch (e) { evilOk = false; console.log('    (الخادم رفض الاسم:', e.message, ')'); }
      const apiStudents = rowsOf(await owner.rpc('export_page', { p_kind: 'students', p_limit: 2000, p_offset: 0 }));
      await go(page, '/more/data', '.chips');
      ok(/بيانات شخصية/.test(await page.locator('.callout.warn').first().innerText()), 'تحذير الخصوصية ظاهر');
      // xlsx
      const fX = `${OUT}students.xlsx`;
      const nameX = await pickDownload(page, () => page.getByRole('button', { name: 'تنزيل الملف' }).click(), fX);
      ok(nameX === `students-${today}.xlsx`, `اسم الملف ${nameX}`);
      const x = JSON.parse(py('xlsx_info.py', fX)).sheets[0];
      ok(x.title === 'الطلاب' && x.rtl === true, `ورقة «${x.title}» بالاتجاه من اليمين لليسار`);
      ok(JSON.stringify(x.rows[0].slice(0, 5)) === JSON.stringify(['الاسم', 'الكود', 'السنتر', 'المجموعات', 'الحالة']), 'رؤوس الأعمدة');
      ok(x.rows.length - 1 === apiStudents.length, `عدد الصفوف ${x.rows.length - 1} = ${apiStudents.length}`);
      const iPh = x.rows[0].indexOf('هاتف الأب');
      const phones = x.rows.slice(1).map((r) => r[iPh]).filter(Boolean);
      ok(phones.length > 0 && phones.every((p) => typeof p === 'string' && p.startsWith('0')) && x.types[iPh] === 's', 'الهواتف نصوص تحتفظ بالصفر البادئ');
      ok(x.formulas.length === 0, 'لا خلايا صيغ في الملف');
      if (evilOk) {
        const row = x.rows.find((r) => String(r[0]).startsWith('=HYPERLINK'));
        ok(!!row, 'الاسم الخطير موجود كنص في xlsx وليس كصيغة');
      }
      // csv
      await page.locator('.segmented button', { hasText: 'CSV' }).click();
      const fC = `${OUT}students.csv`;
      await pickDownload(page, () => page.getByRole('button', { name: 'تنزيل الملف' }).click(), fC);
      const csv = fs.readFileSync(fC, 'utf8');
      ok(csv.charCodeAt(0) === 0xFEFF, 'CSV بعلامة UTF-8 (يفتح بالعربية في Excel)');
      const lines = csv.replace(/^﻿/, '').split(/\r?\n/).filter(Boolean);
      ok(lines[0].startsWith('الاسم,الكود'), 'رأس CSV');
      if (evilOk) {
        ok(!/(^|,)"?=HYPERLINK/m.test(csv) && csv.includes('\'=HYPERLINK'), 'حماية حقن الصيغ: الخلية تبدأ بفاصلة علوية');
      }
      // الحضور: نطاق فارغ → تنبيه بلا ملف
      await page.locator('.chip', { hasText: 'الحضور' }).first().click();
      await page.locator('.chip', { hasText: 'مخصص' }).first().click();
      await page.locator('input[type=date]').nth(0).fill('2001-01-01');
      await page.locator('input[type=date]').nth(1).fill('2001-01-02');
      let got = false;
      page.once('download', () => { got = true; });
      await page.getByRole('button', { name: 'تنزيل الملف' }).click();
      await until(async () => /لا توجد بيانات/.test(await page.locator('.toast').allInnerTexts().then((a) => a.join(' '))), 6000, 'تنبيه النطاق الفارغ');
      ok(!got, 'نطاق بلا بيانات: تنبيه ولا يُنزَّل ملف');
      // الحضور (كل المدة) csv مقابل الخادم
      await page.locator('.chip', { hasText: 'كل المدة' }).first().click();
      const att = rowsOf(await owner.rpc('export_page', { p_kind: 'attendance', p_limit: 2000, p_offset: 0 }));
      const fA = `${OUT}attendance.csv`;
      await pickDownload(page, () => page.getByRole('button', { name: 'تنزيل الملف' }).click(), fA);
      const la = fs.readFileSync(fA, 'utf8').replace(/^﻿/, '').split(/\r?\n/).filter(Boolean);
      ok(la.length - 1 === att.length && att.length > 0, `تصدير الحضور ${la.length - 1} = ${att.length}`);
      // المدفوعات xlsx
      await page.locator('.chip', { hasText: 'المدفوعات' }).first().click();
      await page.locator('.segmented button', { hasText: 'Excel' }).click();
      const pay = rowsOf(await owner.rpc('export_page', { p_kind: 'payments', p_limit: 2000, p_offset: 0 }));
      const fP = `${OUT}payments.xlsx`;
      await pickDownload(page, () => page.getByRole('button', { name: 'تنزيل الملف' }).click(), fP);
      const xp = JSON.parse(py('xlsx_info.py', fP)).sheets[0];
      ok(xp.rows.length - 1 === pay.length && pay.length > 0, `تصدير المدفوعات ${xp.rows.length - 1} = ${pay.length}`);
      const iAmt = xp.rows[0].indexOf('المبلغ');
      ok(xp.rows.slice(1).every((r) => typeof r[iAmt] === 'number'), 'المبالغ أرقام حقيقية في Excel');
      await noOverflow(page, 'التصدير');
    });

    // ================================================================== F
    await section('F. الاستيراد', pb, async () => {
      const list = async () => rowsOf(await B.rpc('list_students', { p_status: null, p_order: 'name', p_limit: 500, p_offset: 0 }));
      const before = (await list()).length;
      const fX = `${OUT}import.xlsx`;
      py('make_import_xlsx.py', fX, '10090', '10091');
      await go(pb, '/more/data?tab=import', '.dt-map, input[aria-label="اختيار ملف الطلاب"]');
      ok(new RegExp(`الكروت الجاهزة[^\\d]*${100 - before}`).test((await pb.locator('body').innerText()).replace(/\s+/g, ' ')), `عدد الكروت الجاهزة المتاحة ظاهر (${100 - before})`);
      await pb.locator('.field', { hasText: 'المجموعة (اختياري)' }).locator('select').selectOption(OB.groups['مجموعة 2'].id);
      await pb.setInputFiles('input[aria-label="اختيار ملف الطلاب"]', fX);
      await pb.waitForSelector('.dt-map');
      const maps = []; for (let i = 1; i <= 7; i++) maps.push(await pb.locator(`select[aria-label="حقل العمود ${i}"]`).inputValue());
      ok(JSON.stringify(maps) === JSON.stringify(['name', 'father_phone', 'student_phone', 'code', 'group', '', 'center']), `اكتشاف الأعمدة تلقائيًا ${JSON.stringify(maps)}`);
      await until(async () => /جاهز/.test(await pb.locator('.badge.ok').first().innerText()), 5000, 'شارة الجاهز');
      ok(numOf(await pb.locator('.badge', { hasText: 'جاهز' }).first().innerText()) === 4 && numOf(await pb.locator('.badge', { hasText: 'به مشكلة' }).first().innerText()) === 5, 'المعاينة: 4 جاهز و5 بها مشكلة');
      const probs = await pb.locator('.item-sub', { hasText: /^الصف \d+:/ }).allInnerTexts();
      const want = { 4: 'الاسم ناقص', 5: 'غير صالح', 7: 'مكرر', 8: 'الكود', 10: 'سنتر' };
      ok(Object.entries(want).every(([ln, t]) => probs.some((p) => p.startsWith(`الصف ${ln}:`) && p.includes(t))), `مشاكل الصفوف بأرقام الصفوف الصحيحة: ${probs.join(' | ')}`);
      await shot(pb, 'f-preview.png', true);
      await pb.getByRole('button', { name: /استيراد \d+ طالب/ }).click();
      await until(async () => (await pb.locator('.sheet').count()) === 1, 4000, 'تأكيد الاستيراد');
      await footBtn(pb, 'استيراد').click();
      await until(async () => (await pb.locator('[role=status]').count()) > 0, 20000, 'نتيجة الاستيراد');
      const res = await pb.locator('[role=status]').first().innerText();
      ok(/تم تسجيل\s*4/.test(res), `نتيجة الاستيراد: ${res.replace(/\s+/g, ' ').slice(0, 120)}`);
      const after = await list();
      ok(after.length === before + 4, `أُضيف 4 طلاب (${before} → ${after.length})`);
      const by = (n) => after.find((s) => s.name === n);
      ok(by('منى سعيد إبراهيم') && by('منى سعيد إبراهيم').code === '10090' && by('كود مكرر أ') && by('كود مكرر أ').code === '10091', 'الأكواد المحددة في الملف رُبطت بكروتها');
      const prof = async (n) => (await B.rpc('student_profile', { p_student_id: by(n).id })).student;
      ok((await prof('منى سعيد إبراهيم')).father_phone === '01012345679', 'الرقم الذي فقد الصفر البادئ تم إصلاحه');
      ok((await prof('بأرقام هندية')).father_phone === '01055556666', 'الأرقام العربية-الهندية تحوّلت للاتينية');
      ok(by('أحمد علي حسن') && /^\d{5}$/.test(by('أحمد علي حسن').code) && by('بأرقام هندية').code !== by('أحمد علي حسن').code, 'الطالب بلا كود أخذ كارتًا جديدًا فريدًا');
      ok(!by('كود مكرر ب') && !by('سلمى عادل') && !by('سنتر مجهول') && !by('مثال — احذف هذا الصف'), 'الصفوف المعيبة والمثال لم تُسجَّل');
      const stuG = await B.rpc('student_profile', { p_student_id: by('أحمد علي حسن').id });
      ok(JSON.stringify(stuG).includes('مجموعة 1'), 'الطالب سُجّل في المجموعة المذكورة باسمها بالملف');
      const stuD = await B.rpc('student_profile', { p_student_id: by('منى سعيد إبراهيم').id });
      ok(JSON.stringify(stuD).includes('مجموعة 2'), 'والآخر في المجموعة الافتراضية المختارة');
      // ملف النتيجة
      const fR = `${OUT}import-result.csv`;
      await pickDownload(pb, () => pb.getByRole('button', { name: 'تنزيل نتيجة الاستيراد (CSV)' }).click(), fR);
      const rcsv = fs.readFileSync(fR, 'utf8');
      ok((rcsv.match(/تم/g) || []).length >= 4 && /تُجوهل|تجوهل/.test(rcsv), 'ملف نتيجة الاستيراد يبيّن كل صف');
      // إعادة نفس الملف: الأكواد المحددة صارت مأخوذة → فشل صفّين
      await go(pb, '/more/data?tab=import', 'input[aria-label="اختيار ملف الطلاب"]');
      await pb.setInputFiles('input[aria-label="اختيار ملف الطلاب"]', fX);
      await pb.waitForSelector('.dt-map');
      await pb.getByRole('button', { name: /استيراد \d+ طالب/ }).click();
      await until(async () => (await pb.locator('.sheet').count()) === 1, 4000, 'تأكيد 2');
      await footBtn(pb, 'استيراد').click();
      await until(async () => (await pb.locator('[role=status]').count()) > 0, 20000, 'نتيجة 2');
      const res2 = await pb.locator('[role=status]').first().innerText();
      ok(/فشل\s*2/.test(res2) && /الصف 3/.test(res2) && /الصف 6/.test(res2), `إعادة الاستيراد: فشل الصفّان بكودين مأخوذين (${res2.replace(/\s+/g, ' ').slice(0, 140)})`);
      // CSV بفاصلة منقوطة (إكسل بالإعدادات العربية)
      const fS = `${OUT}semi.csv`;
      fs.writeFileSync(fS, '﻿الاسم;الهاتف;الكود\r\nسعاد محمد;01077778888;\r\nرانيا فتحي;01077779999;\r\n');
      await go(pb, '/more/data?tab=import', 'input[aria-label="اختيار ملف الطلاب"]');
      await pb.setInputFiles('input[aria-label="اختيار ملف الطلاب"]', fS);
      await pb.waitForSelector('.dt-map');
      ok((await pb.locator('select[aria-label="حقل العمود 2"]').inputValue()) === 'father_phone', 'CSV بفاصلة منقوطة: «الهاتف» ← رقم الأب');
      await pb.getByRole('button', { name: /استيراد 2 طالب/ }).click();
      await until(async () => (await pb.locator('.sheet').count()) === 1, 4000, 'تأكيد 3');
      await footBtn(pb, 'استيراد').click();
      await until(async () => (await pb.locator('[role=status]').count()) > 0, 20000, 'نتيجة 3');
      ok(/تم تسجيل\s*2/.test(await pb.locator('[role=status]').first().innerText()) && !!(await list()).find((s) => s.name === 'رانيا فتحي'), 'استيراد CSV بفاصلة منقوطة نجح');
      // ملف غير مقبول
      const fBad = `${OUT}bad.txt`; fs.writeFileSync(fBad, 'لا شيء هنا');
      await go(pb, '/more/data?tab=import', 'input[aria-label="اختيار ملف الطلاب"]');
      await pb.setInputFiles('input[aria-label="اختيار ملف الطلاب"]', fBad);
      await sleep(900);
      ok((await pb.locator('.dt-map').count()) === 0 && (await pb.locator('.toast, .callout.bad').count()) > 0, 'ملف بلا بيانات: رسالة خطأ ولا معاينة');
      await noOverflow(pb, 'الاستيراد');
    });

    // ================================================================== G
    await section('G. المحذوفات والسجل وصلاحيات المالك', pb, async () => {
      const students = rowsOf(await B.rpc('list_students', { p_status: null, p_order: 'name', p_limit: 500, p_offset: 0 }));
      const victim = students.find((s) => s.name === 'أحمد علي حسن') || students[0];
      await B.rpc('delete_student', { p_student_id: victim.id });
      const grp = OB.groups['مجموعة للحذف'];
      await B.rpc('delete_group', { p_id: grp.id });
      await go(pb, '/more/data?tab=trash', '.card .list .item');
      await until(async () => (await pb.locator('.item', { hasText: victim.name }).count()) === 1 && (await pb.locator('.item', { hasText: grp.name }).count()) === 1, 6000, 'عناصر المحذوفات');
      ok(/طالب/.test(await pb.locator('.item', { hasText: victim.name }).innerText()) && /مجموعة/.test(await pb.locator('.item', { hasText: grp.name }).innerText()), 'المحذوفات تعرض الطالب والمجموعة');
      await pb.locator('.item', { hasText: victim.name }).getByRole('button', { name: 'استعادة' }).click();
      await until(async () => (await pb.locator('.sheet').count()) === 1, 4000, 'تأكيد الاستعادة');
      await footBtn(pb, 'استعادة').click();
      await until(async () => (await pb.locator('.item', { hasText: victim.name }).count()) === 0, 8000, 'اختفاء الطالب من المحذوفات');
      const back = rowsOf(await B.rpc('list_students', { p_status: null, p_order: 'name', p_limit: 500, p_offset: 0 })).find((s) => s.id === victim.id);
      ok(!!back && back.status !== 'deleted', 'الطالب عاد للقائمة بعد الاستعادة');
      await pb.locator('.item', { hasText: grp.name }).getByRole('button', { name: 'استعادة' }).click();
      await until(async () => (await pb.locator('.sheet').count()) === 1, 4000, 'تأكيد استعادة المجموعة');
      await footBtn(pb, 'استعادة').click();
      await until(async () => (await pb.locator('.empty, .item', { hasText: grp.name }).count()) === 0 || /فارغة/.test(await pb.locator('body').innerText()), 8000, 'المجموعة استُعيدت');
      ok((await B.rpc('get_config', {})).groups.some((g) => g.id === grp.id), 'المجموعة عادت في الإعدادات');
      await go(pb, '/more/print', '.ps-paper');
      ok((await pb.locator('.ps-opts select').first().locator(`option[value="${grp.id}"]`).count()) === 1, 'والمجموعة المستعادة تظهر في الشاشات فورًا');
      ok(/سلة المحذوفات فارغة/.test((await (async () => { await go(pb, '/more/data?tab=trash', '.page, main, body'); await sleep(900); return pb.locator('body').innerText(); })())), 'سلة المحذوفات فارغة بعد الاستعادتين');
      // السجل
      const newName = `${victim.name} (معدّل)`;
      await B.rpc('update_student', { p_student_id: victim.id, p: { name: newName } });
      await go(pb, '/more/data?tab=log', '.dt-log');
      const top = pb.locator('.dt-log').first();
      await until(async () => /تعديل/.test(await pb.locator('.dt-log').first().innerText()) && /معدّل/.test(await pb.locator('.dt-log').first().innerText()), 6000, 'أحدث سجل');
      const t = await top.innerText();
      ok(/تعديل/.test(t) && /طالب/.test(t) && t.replace(/\s+/g, ' ').includes(`الاسم: ${victim.name} ← ${newName}`), `السجل يعرض الفرق قبل/بعد: ${t.replace(/\s+/g, ' ').slice(0, 130)}`);
      await pb.locator('.chip', { hasText: 'طالب' }).first().click();
      const wantN = Math.min(150, rowsOf(await B.rpc('audit_recent', { p_entity: 'students', p_limit: 150 })).length);
      await until(async () => { const n = await pb.locator('.dt-log').count(); return n > 0 && n === wantN; }, 6000, 'مرشّح السجل');
      ok((await pb.locator('.dt-log b').allInnerTexts()).every((x) => x.trim() === 'طالب'), `مرشّح «طالب» في السجل (${wantN} سجلًا)`);
      await noOverflow(pb, 'السجل');
      // غير المالك: مغلق في الواجهة وفي الخادم
      const H = watch(await launch({ width: 390, height: 844, scale: 1 })); closers.push(H);
      await login(H.page, as1);
      for (const tab of ['export', 'import', 'trash', 'log']) {
        await go(H.page, `/more/data?tab=${tab}`, '.empty, .page, main');
        await sleep(500);
        ok(/للمعلم فقط|للمالك/.test(await H.page.locator('body').innerText()) && (await H.page.locator('.dt-map, input[aria-label="اختيار ملف الطلاب"]').count()) === 0, `المساعد: تبويب ${tab} مغلق`);
      }
      const denied = await Promise.all([
        rejects(() => as1.rpc('export_page', { p_kind: 'students' })), rejects(() => as1.rpc('list_trash', {})),
        rejects(() => as1.rpc('restore_item', { p_entity: 'students', p_id: victim.id })), rejects(() => as1.rpc('audit_recent', {})),
        rejects(() => as1.rpc('import_students', { p_rows: [{ name: 'x', father_phone: '01011112222' }], p_center_id: cfgA.centers[0].id, p_auto_cards: false })),
      ]);
      ok(denied.every(Boolean), `الخادم يرفض للمساعد: تصدير/محذوفات/استعادة/سجل/استيراد ${JSON.stringify(denied)}`);
    });

    // ================================================================== H
    await section('H. بوابة ولي الأمر', page, async () => {
      // كل التشغيلات تأتي من عنوان واحد (127.0.0.1) وحدّ العنوان 30 محاولة خاطئة/15 دقيقة، فنصفّر السجل حتى لا يتراكم بين التشغيلات
      dbSql('delete from public.portal_attempts');
      const portalApi = (phone, code) => api('/rest/v1/rpc/portal_data', { p_phone: phone, p_code: code }, null, owner.anon);
      const dataX = await portalApi(phoneX, stuX.code);
      ok(dataX.ok === true && dataX.results.length === 1, `API: نتيجة واحدة للرقم والكود (${dataX.ok})`);
      const rX = dataX.results[0];
      ok(!/01\d{9}/.test(JSON.stringify(rX)), 'استجابة البوابة لا تحوي أي رقم هاتف');
      const reqs = [];
      const P = watch(await launch({ width: 390, height: 844, scale: 1 })); closers.push(P);
      const pp = P.page;
      pp.on('request', (r) => { if (r.url().includes('/rpc/portal_data')) reqs.push(r.postData()); });
      await pp.addInitScript(() => { window.__act = []; ['pointerdown', 'keydown', 'wheel', 'scroll', 'touchstart'].forEach((e) => window.addEventListener(e, (ev) => window.__act.push([e + ':' + (ev.target === document || ev.target === window ? 'DOC' : `${ev.target.nodeName}.${String(ev.target.className).slice(0, 18)}`), Date.now()]), { passive: true, capture: true })); });
      await pp.clock.install();
      const fill = async (phone, code) => { await pp.locator('input[name=phone]').fill(phone); await pp.locator('input[name=student-code]').fill(code); await pp.getByRole('button', { name: 'عرض البيانات' }).click(); };
      await pp.goto(`${BASE}/portal.html`);
      await pp.waitForSelector('.pt-login');
      ok(/بوابة/.test(await pp.title()) && (await pp.locator('meta[name=robots]').getAttribute('content')).includes('noindex'), 'صفحة البوابة: عنوان وnoindex');
      // أخطاء الدخول: رسالة عامة واحدة
      await fill(phoneX, '99999');
      await pp.waitForSelector('.callout.bad');
      const e1 = (await pp.locator('.callout.bad').innerText()).trim();
      await fill('01000000009', stuX.code);
      await until(async () => (await pp.locator('.callout.bad').count()) === 1 && (await pp.locator('.callout.bad').innerText()).trim() === e1, 5000, 'رسالة الخطأ');
      ok(e1.length > 5 && !/رقم الهاتف غير|الكود غير|غير مسجل/.test(e1), `رسالة واحدة عامة لا تكشف أيّ الحقلين خاطئ: «${e1}»`);
      // دخول صحيح
      await fill(phoneX, stuX.code);
      await pp.waitForSelector('.pt-head');
      ok(new RegExp(stuX.name.split(' ')[0]).test(await pp.locator('.pt-head').innerText()) && (await pp.locator('.pt-head').innerText()).includes(stuX.code), 'الرأس: اسم الطالب وكوده');
      const stats = await pp.locator('.pt-stats .stat').allInnerTexts();
      ok(stats.length >= 3 && stats.some((s) => numOf(s) === Math.round(rX.attendance.summary.pct)) , `ملخص: نسبة الحضور ${Math.round(rX.attendance.summary.pct)}%`);
      ok(stats.some((s) => near(numOf(s), Math.max(0, Number(rX.account.balance)), 0.01)), `ملخص: المتبقي ${rX.account.balance}`);
      // التبويبات
      await pp.getByRole('tab', { name: 'الحضور' }).click();
      const attRows = await pp.locator('.pt-main .item').count();
      ok(attRows >= 1 && attRows <= 20, `تبويب الحضور فيه ${attRows} حصة`);
      await pp.getByRole('tab', { name: 'الدرجات' }).click();
      ok((await pp.locator('.pt-main .item').count()) === rX.scores.length || (await pp.locator('.pt-main .item').count()) > 0, `تبويب الدرجات (${rX.scores.length})`);
      await pp.getByRole('tab', { name: 'الحساب' }).click();
      const acc = await pp.locator('.pt-main').innerText();
      ok(near(numOf(acc.slice(acc.indexOf('المتبقي'))), Math.abs(Number(rX.account.balance)), 0.01) || acc.includes('المتبقي'), 'تبويب الحساب يعرض المتبقي');
      await shot(pp, 'h-account.png', true);
      // لا تخزين للبيانات
      const leak = await pp.evaluate(() => JSON.stringify(localStorage) + JSON.stringify(sessionStorage) + document.cookie + location.href);
      ok(!leak.includes(phoneX) && !leak.includes(stuX.code), 'رقم الهاتف والكود لا يُحفظان في التخزين ولا الرابط');
      // تحديث
      const n0 = reqs.length;
      await pp.getByRole('button', { name: 'تحديث' }).click();
      await until(async () => reqs.length === n0 + 1, 6000, 'طلب التحديث');
      ok(true, 'زر التحديث يعيد جلب البيانات');
      await noOverflow(pp, 'البوابة');
      // خمول 15 دقيقة (الساعة وهمية: نتيح للصفحة أن تسجّل مؤقّتاتها ثم نقفز بالزمن دون أي نشاط)
      // القاعدة: الجلسة تُمسح بعد 15 دقيقة بلا إدخال فعلي؛ النقر يمدّدها؛ حدث scroll وحده لا يمدّدها
      const hasHead = async () => (await pp.locator('.pt-head').count()) === 1;
      const jump = async (mmss) => { await pp.clock.fastForward(mmss); await pp.clock.runFor('00:16'); };
      await pp.clock.runFor(1000);
      const t0 = await pp.evaluate(() => Date.now());
      await jump('10:00');
      ok(await hasHead(), 'بعد 10 دقائق خمول: الجلسة ما زالت مفتوحة');
      await pp.locator('.pt-head h1').click();
      await jump('10:00');
      ok(await hasHead(), 'نقرة حقيقية تمدّد الجلسة: ما زالت مفتوحة رغم مرور أكثر من 15 دقيقة على الدخول');
      await pp.evaluate(() => window.dispatchEvent(new Event('scroll')));
      await jump('06:00');
      await until(async () => (await pp.locator('.pt-login').count()) === 1, 6000, 'مسح الجلسة بعد الخمول').catch(async (e) => {
        console.log('    [تشخيص] login=', await pp.locator('.pt-login').count(), 'head=', await pp.locator('.pt-head').count(), 'dt(min)=', ((await pp.evaluate(() => Date.now())) - t0) / 60000, 'نشاط=', JSON.stringify((await pp.evaluate(() => window.__act)).map(([k, t]) => [k, ((t - t0) / 1000).toFixed(1)])).slice(-300));
        throw e;
      });
      ok(/عدم النشاط/.test(await pp.locator('.pt-note').innerText()) && (await pp.locator('input[name=phone]').inputValue()) === '', 'بعد 15 دقيقة خمول: تُمسح البيانات وتعود شاشة الدخول فارغة');
      // خروج يدوي
      await fill(phoneX, stuX.code);
      await pp.waitForSelector('.pt-head');
      await pp.getByRole('button', { name: 'خروج' }).click();
      await pp.waitForSelector('.pt-login');
      ok((await pp.locator('input[name=student-code]').inputValue()) === '', 'زر «خروج» يمسح الجلسة');
      // عدة نتائج: نفس الرقم والكود عند معلمَين
      await fill(phoneM, '10095');
      await pp.waitForSelector('.pt-head');
      const chips = pp.locator('.pt-switch .chip');
      ok((await chips.count()) === 2, 'نتيجتان لنفس الرقم والكود → مبدّل بين الطالبين');
      const nameA = (await pp.locator('.pt-head').innerText()).includes('ابن المعلم الأول');
      await chips.nth(nameA ? 1 : 0).click();
      await until(async () => (await pp.locator('.pt-head').innerText()).includes(nameA ? 'ابن المعلم الثاني' : 'ابن المعلم الأول'), 4000, 'تبديل الطالب');
      ok(true, 'التبديل يغيّر الطالب المعروض');
      await shot(pp, 'h-multi.png');
      await pp.getByRole('button', { name: 'خروج' }).click();
      await pp.waitForSelector('.pt-login');
      // قفل بعد 5 محاولات خاطئة (رقم ولي أمر حقيقي + أكواد خاطئة)
      for (let i = 0; i < 5; i++) { await fill(phoneZ, String(20000 + i)); await until(async () => (await pp.locator('.callout.bad').count()) === 1, 4000, `محاولة ${i + 1}`); }
      await fill(phoneZ, '10096');
      await until(async () => (await pp.locator('.callout.warn').count()) === 1, 6000, 'رسالة القفل');
      ok(/15/.test(await pp.locator('.callout.warn').innerText()) && (await pp.getByRole('button', { name: 'عرض البيانات' }).isDisabled()), 'بعد 5 محاولات خاطئة: قفل 15 دقيقة، والكود الصحيح لا يفتح، والزر معطّل');
      const lk = await portalApi(phoneZ, '10096');
      ok(lk.ok === false && lk.error === 'locked', 'الخادم نفسه يرفض الرقم المقفول (locked)');
      const okOther = await portalApi(phoneM, '10095');
      ok(okOther.ok === true, 'القفل خاص بالرقم المقفول فقط');
      // انقطاع الإنترنت
      await pp.clock.fastForward('16:00');
      await pp.clock.runFor('00:03');
      await until(async () => (await pp.getByRole('button', { name: 'عرض البيانات' }).isEnabled()), 6000, 'انتهاء مدة القفل');
      await P.context.setOffline(true);
      await fill(phoneX, stuX.code);
      await until(async () => (await pp.locator('.callout.bad').count()) === 1, 8000, 'رسالة انقطاع');
      ok(/اتصال|الإنترنت/.test(await pp.locator('.callout.bad').innerText()), `رسالة انقطاع الإنترنت: «${(await pp.locator('.callout.bad').innerText()).trim()}»`);
      await P.context.setOffline(false);
      P.logs.length = 0;
    });

    // ================================================================== I
    await section('I. لقطات: داكن وسطح المكتب', page, async () => {
      const D = watch(await launch({ width: 390, height: 844, scale: 1, dark: true })); closers.push(D);
      const W = watch(await launch({ width: 1280, height: 860, scale: 1 })); closers.push(W);
      await login(D.page, owner); await login(W.page, owner);
      const shots = [['/more', '.mr-me', 'more'], ['/more/analytics?tab=groups', '.an-sum', 'an-groups'], ['/more/analytics?tab=finance', '.an-sum', 'an-fin'], ['/more/alerts', '.chips', 'alerts'], ['/more/print', '.ps-paper', 'print'], ['/more/data?tab=import', '.chips, .field', 'import']];
      for (const [r, sel, n] of shots) {
        await go(D.page, r, sel); await sleep(900); await shot(D.page, `d-${n}.png`, true);
        await go(W.page, r, sel); await sleep(900); await shot(W.page, `w-${n}.png`, true);
      }
      await go(W.page, '/more/analytics?tab=groups', '.an-sum'); await W.page.locator('select[aria-label="المجموعة"]').selectOption(gA.id); await sleep(1200); await shot(W.page, 'w-an-groups2.png', true);
      await noOverflow(D.page, 'المزيد/الاستيراد (داكن)');
      ok(true, 'اللقطات');
    });
  } finally {
    for (const c of closers) { try { await c.browser.close(); } catch { /* تجاهل */ } }
  }

  const unexpected = bad.filter((b) => !/^(analytics_finance|alert_list|export_page|list_trash|restore_item|audit_recent|import_students) 4\d\d/.test(b));
  ok(unexpected.length === 0, `لا استجابات فاشلة غير متوقعة ${unexpected.length ? JSON.stringify(unexpected.slice(0, 6)) : ''}`);
  const logs = allLogs.flat().filter((l) => !/Failed to load resource/.test(l));
  ok(logs.length === 0, `سجل المتصفح فارغ ${logs.length ? '\n' + logs.slice(0, 10).join('\n') : ''}`);
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
