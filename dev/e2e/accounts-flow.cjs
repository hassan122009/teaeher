// سيناريو شاشات الحسابات: ملخص اليوم، تحصيل سريع، الإيصال (طباعة/واتساب/إلغاء)، سجل المدفوعات، المتأخرون (فلاتر/تذكير)،
// المستحق الإضافي والجماعي والتسوية، المصروفات وصافي الربح، الإقفال بمساعد (رفض ثم تأكيد)، وحدود صلاحيات المساعد.
// التشغيل: bash dev/up.sh && node dev/e2e/accounts-flow.cjs      (ONLY=ABC لتشغيل أقسام محددة؛ الأقسام تتشارك حالة البيانات فاختر بحذر)
const fs = require('fs');
const { seed, launch, login, api, BASE } = require('./lib.cjs');
const SH = 'dev/shots/accounts/';
fs.mkdirSync(SH, { recursive: true });
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, ms = 9000, what = '') => { const t = Date.now(); for (;;) { try { if (await fn()) return true; } catch { /* أعد المحاولة */ } if (Date.now() - t > ms) throw new Error(`until: انتهت المهلة ${what}`); await sleep(120); } };
const go = async (p, hash, sel) => { const u = `${BASE}/index.html#${hash}`; if (p.url() === u) await p.reload(); else await p.goto(u); if (sel) await p.waitForSelector(sel, { timeout: 10000 }); };
const shot = async (p, f, full = false) => { await sleep(350); await p.screenshot({ path: SH + f, fullPage: full }); };
const amt = (s) => { const m = String(s || '').replace(/,/g, '').match(/-?\d+(\.\d+)?/); return m ? Number(m[0]) : NaN; };
const near = (a, b) => Math.abs(a - b) < 0.011;
const S = (p) => p.locator('.sheet').last();
const footBtn = (p, name) => p.locator('.sheet-foot').last().getByRole('button', { name, exact: true });
const rows = (r) => (Array.isArray(r) ? r : (r && r.rows) || []);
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
// تجاوز أفقي: أي عنصر خارج عرض الشاشة وليس داخل حاوية تمرير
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

(async () => {
  const user = await seed({ demo: true });
  const cfg = await user.rpc('get_config', {});
  const today = String((await user.rpc('daily_summary', {})).date).slice(0, 10);
  const addD = (iso, n) => { const d = new Date(`${iso}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
  const gA = cfg.groups.find((g) => g.name.startsWith('الثالث'));
  const cB = cfg.centers.find((c) => c.id !== gA.center_id);
  console.log('المجموعة:', gA.name, '| السناتر:', cfg.centers.map((c) => c.name).join('، '));

  // ثلاثة طلاب بأسماء مميزة ومستحقات معروفة
  const codes = (await user.rpc('generate_cards', { p_start: 91001, p_count: 6 })).codes.map(String);
  const stuFind = async (code) => rows(await user.rpc('search_students', { p_q: code, p_limit: 3 }))[0];
  const mk = async (name, i, phone) => {
    await user.rpc('register_student', { p_center_id: gA.center_id, p_group_id: gA.id, p_name: name, p_father_phone: phone, p_code: codes[i] });
    const r = await stuFind(codes[i]); return { id: r.id, name, code: codes[i] };
  };
  const A = await mk('طالب حسابات الف', 0, '01012346000');
  const B = await mk('طالب حسابات باء', 1, '01012346001');
  const C = await mk('طالب حسابات جيم', 2, '01012346002');
  const balOf = async (s) => Number(rows(await user.rpc('search_students', { p_q: s.code, p_limit: 3 })).find((x) => x.id === s.id).balance);
  for (const [s, a] of [[A, 300], [B, 200], [C, 100]]) await user.rpc('add_charge', { p_student_id: s.id, p_amount: a, p_description: 'ملزمة اختبار', p_kind: 'extra' });
  A.bal = await balOf(A); B.bal = await balOf(B); C.bal = await balOf(C);
  console.log('أرصدة البداية:', A.bal, B.bal, C.bal);

  const bad = []; const allLogs = [];
  const track = (p) => p.on('response', async (r) => { if (r.status() >= 400) { let b = ''; try { b = (await r.text()).slice(0, 160); } catch { /* تجاهل */ } bad.push(`${(r.url().split('/rpc/')[1] || r.url()).split('?')[0]} ${r.status()} ${b}`); } });

  const M = await launch({ width: 390, height: 844, scale: 1 });
  const AS = await launch({ width: 390, height: 844, scale: 1 });
  const NC = await launch({ width: 390, height: 844, scale: 1 });
  [M, AS, NC].forEach((x) => { track(x.page); allLogs.push(x.logs); x.page.setDefaultTimeout(9000); });
  const page = M.page;
  let rcA = null; // { id, no } إيصال A الأول
  let pB = null; let pC = null;

  try {
    // ------------------------------------------------------------------------------------------------ A
    await section('A. ملخص الحسابات والتحصيل السريع والإيصال', page, async () => {
      await login(page, user);
      await go(page, '/accounts', '.acc-hero');
      const s0 = await user.rpc('daily_summary', {});
      ok(near(amt(await page.locator('.acc-hero-v').innerText()), Number(s0.total_collected)), 'إجمالي اليوم مطابق للخادم');
      ok((await page.locator('.acc-tile').count()) === 4, 'أربع بطاقات للمعلم (متأخرون، مدفوعات، إقفال، مصروفات)');
      ok((await page.getByRole('button', { name: 'مستحق إضافي' }).isVisible()) && (await page.getByRole('button', { name: 'خصم / تسوية' }).isVisible()), 'زرّا المستحق الإضافي والتسوية ظاهران للمعلم');
      ok(await page.locator('.acc-snap').isVisible(), 'لمحة الشهر وصافي الربح ظاهرة للمعلم');
      await noOverflow(page, 'الحسابات 390');

      // تحصيل سريع: بحث ← نافذة التحصيل بالمبلغ الكامل ← دفعة جزئية
      await page.fill('input[aria-label="بحث عن طالب للتحصيل"]', 'حسابات الف');
      await page.waitForSelector('.acc-quick-res .item');
      ok((await page.locator('.acc-quick-res .item').count()) === 1, 'البحث السريع يجد الطالب المقصود فقط');
      await page.locator('.acc-quick-res .item').first().click();
      await page.waitForSelector('.sheet input[placeholder="0"]');
      ok(Number(await S(page).locator('input[placeholder="0"]').inputValue()) === A.bal, `المبلغ المقترح = كامل المتبقي (${A.bal})`);
      await S(page).locator('input[placeholder="0"]').fill('120');
      await footBtn(page, 'تحصيل 120').click();
      await S(page).getByText('تم تحصيل').waitFor();
      ok(near(await balOf(A), A.bal - 120), 'الرصيد نقص 120 في الخادم');
      ok(amt(await S(page).locator('.panel').innerText()) === A.bal - 120, `النافذة تعرض المتبقي ${A.bal - 120}`);
      await footBtn(page, 'الإيصال').click();
      await page.waitForSelector('.rcp');
      const rid = /\/receipt\/([0-9a-f-]{36})/.exec(page.url())[1];
      const no = amt(await page.locator('.rcp-title').innerText());
      rcA = { id: rid, no };
      ok((await page.locator('.rcp-org').innerText()).includes('سامي'), 'اسم المركز في ترويسة الإيصال');
      ok((await page.locator('.rcp-rows').innerText()).includes(A.name) && (await page.locator('.rcp-rows').innerText()).includes(A.code), 'الإيصال فيه اسم الطالب وكوده');
      ok(near(amt(await page.locator('.rcp-amount').innerText()), 120), 'مبلغ الإيصال 120');
      ok(near(amt(await page.locator('.rcp-balance').innerText()), A.bal - 120), 'المتبقي على الإيصال صحيح');
      ok((await page.locator('.rcp-stamp').count()) === 0, 'لا ختم «ملغي» على إيصال سليم');
      await noOverflow(page, 'الإيصال 390');
      await shot(page, 'm-receipt.png', true);
      await go(page, '/accounts', '.acc-hero');
      ok(near(amt(await page.locator('.acc-hero-v').innerText()), Number(s0.total_collected) + 120), 'إجمالي اليوم زاد 120');
    });

    // ------------------------------------------------------------------------------------------------ B
    await section('B. الإيصال: واتساب والطباعة', page, async () => {
      await go(page, `/receipt/${rcA.id}`, '.rcp');
      await page.evaluate(() => { window.__opened = []; window.open = (u) => { window.__opened.push(String(u)); return null; }; });
      const wa = page.getByRole('button', { name: /إرسال لولي الأمر/ });
      await until(async () => !(await wa.isDisabled()));
      ok(!(await wa.innerText()).includes('لا يوجد رقم'), 'رقم ولي الأمر موجود فيُفعَّل الزر');
      await wa.click();
      const opened = await page.evaluate(() => window.__opened);
      const txt = decodeURIComponent((opened[0] || '').split('text=')[1] || '');
      ok(opened.length === 1 && opened[0].startsWith('https://wa.me/'), 'يفتح رابط واتساب داخل النقرة');
      ok(txt.includes(`إيصال استلام رقم ${rcA.no}`) && txt.includes(A.name) && txt.includes(`المتبقي على الطالب: ${A.bal - 120}`), 'نص الرسالة فيه رقم الإيصال والاسم والمتبقي');

      await page.emulateMedia({ media: 'print' });
      ok(!(await page.locator('.rcp-actions').isVisible()), 'أزرار الإيصال مخفية عند الطباعة');
      ok(!(await page.locator('.tabbar').isVisible()), 'شريط التبويبات مخفي عند الطباعة');
      const pr = await page.locator('.rcp').evaluate((el) => { const cs = getComputedStyle(el); return { bg: cs.backgroundColor, w: el.getBoundingClientRect().width, bd: cs.borderTopWidth }; });
      ok(pr.bg === 'rgb(255, 255, 255)' && pr.w <= 382 && pr.bd === '0px', `الإيصال المطبوع أبيض وبعرض ≤ 100مم (${Math.round(pr.w)}px)`);
      await page.emulateMedia({ media: 'screen' });
    });

    // ------------------------------------------------------------------------------------------------ C
    await section('C. إلغاء الإيصال من شاشته (المعلم)', page, async () => {
      await go(page, `/receipt/${rcA.id}`, '.rcp');
      await page.getByRole('button', { name: 'إلغاء الإيصال' }).click();
      await page.waitForSelector('.sheet');
      await footBtn(page, 'إلغاء الإيصال').click();
      ok(await page.getByText('اكتب سببًا للإلغاء.').isVisible(), 'سبب الإلغاء مطلوب');
      await S(page).locator('input').fill('كُتب المبلغ بالخطأ');
      await footBtn(page, 'إلغاء الإيصال').click();
      await page.waitForSelector('.rcp-stamp');
      ok(await page.locator('.rcp.voided').count() === 1 && (await page.locator('.rcp-stamp').innerText()).includes('ملغي'), 'ختم «ملغي» على الإيصال');
      ok((await page.getByRole('button', { name: /إرسال لولي الأمر/ }).count()) === 0 && (await page.getByRole('button', { name: 'إلغاء الإيصال' }).count()) === 0, 'لا واتساب ولا إلغاء ثانٍ لإيصال ملغي');
      ok(near(await balOf(A), A.bal), 'المبلغ عاد إلى ما على الطالب');
      const row = (await user.rpc('payments_log', { p_from: today, p_to: today })).find((p) => p.id === rcA.id);
      ok(row && row.voided_at, 'الإلغاء مسجَّل في الخادم');
    });

    // ------------------------------------------------------------------------------------------------ D
    await section('D. سجل المدفوعات', page, async () => {
      pB = await user.rpc('collect_payment', { p_student_id: B.id, p_amount: 80, p_note: 'اختبار نقدي', p_method: 'cash' });
      pC = await user.rpc('collect_payment', { p_student_id: C.id, p_amount: 60, p_method: 'transfer' });
      await go(page, '/accounts/payments', '.pay-row');
      const log = await user.rpc('payments_log', { p_from: today, p_to: today, p_limit: 500 });
      const live = log.filter((p) => !p.voided_at);
      ok((await page.locator('.pay-row').count()) === log.length, `عدد الصفوف ${log.length} مطابق للخادم`);
      ok((await page.locator('.pay-row.voided').count()) === log.length - live.length, 'الإيصال الملغي مُعلَّم ومشطوب');
      ok(near(amt(await page.locator('.pay-sum-v').innerText()), live.reduce((n, p) => n + Number(p.amount), 0)), 'الإجمالي لا يشمل الملغي');
      const chip = (n) => page.locator('.pay-selects .chip').filter({ hasText: n });
      await chip('تحويل').first().click();
      ok((await page.locator('.pay-row').count()) === log.filter((p) => p.method === 'transfer').length, 'فلتر «تحويل»');
      await chip('نقدًا').first().click();
      ok((await page.locator('.pay-row').count()) === log.filter((p) => p.method === 'cash').length, 'فلتر «نقدًا»');
      await chip('كل الطرق').first().click();
      const rc = (n) => page.locator('.pay-filters > .chips .chip').filter({ hasText: n }).first();
      await rc('أمس').click();
      const ylog = await user.rpc('payments_log', { p_from: addD(today, -1), p_to: addD(today, -1), p_limit: 500 });
      await until(async () => (await page.locator('.pay-row').count()) === ylog.length, 6000, 'أمس');
      ok(true, `نطاق «أمس» (${ylog.length} إيصال)`);
      await rc('هذا الأسبوع').click();
      const dow = new Date(`${today}T12:00:00Z`).getUTCDay(); // 0 = الأحد
      const wlog = await user.rpc('payments_log', { p_from: addD(today, -((dow + 1) % 7)), p_to: today, p_limit: 500 });
      await until(async () => (await page.locator('.pay-row').count()) === wlog.length, 6000, 'أسبوع');
      ok(true, `نطاق «هذا الأسبوع» يبدأ السبت (${wlog.length} إيصال)`);
      await rc('مخصص').click();
      ok((await page.locator('.pay-custom input[type=date]').count()) === 2, 'حقلا التاريخ المخصص');
      await rc('اليوم').click();
      await until(async () => (await page.locator('.pay-row').count()) === log.length, 6000, 'اليوم');

      await shot(page, 'm-payments.png');
      await page.locator('.pay-main').first().click();
      await page.waitForSelector('.rcp');
      ok(/\/receipt\//.test(page.url()), 'لمس الصف يفتح الإيصال');
      await page.goBack();
      await page.waitForSelector('.pay-row');

      // إلغاء من القائمة (إيصال C بالتحويل)
      const before = amt(await page.locator('.pay-sum-v').innerText());
      await page.locator(`button[aria-label="إلغاء الإيصال رقم ${pC.receipt_no}"]`).click();
      await S(page).locator('input').fill('تحويل غير مؤكد');
      await footBtn(page, 'إلغاء الإيصال').click();
      await until(async () => (await page.locator('.pay-row.voided').count()) === log.length - live.length + 1, 8000, 'إلغاء من القائمة');
      ok(near(amt(await page.locator('.pay-sum-v').innerText()), before - 60), 'الإجمالي نقص 60 بعد الإلغاء');
      ok(near(await balOf(C), C.bal), 'رصيد C عاد كما كان');
    });

    // ------------------------------------------------------------------------------------------------ E
    await section('E. المتأخرون', page, async () => {
      await go(page, '/accounts/overdue', '.ovd-row');
      const all = await user.rpc('overdue_list', { p_limit: 2000 });
      ok((await page.locator('.ovd-row').count()) === Math.min(50, all.rows.length), `الصفوف ${Math.min(50, all.rows.length)} (حد الصفحة 50)`);
      ok(near(amt(await page.locator('.ovd-sum-v').innerText()), Number(all.total)), 'إجمالي المتأخرات مطابق للخادم');
      await page.fill('input[aria-label="بحث في المتأخرين"]', 'حسابات');
      await until(async () => (await page.locator('.ovd-row').count()) === 3, 5000, 'بحث');
      ok((await page.locator('.ovd-row').first().innerText()).includes('الف'), 'الترتيب بالأكبر مستحقًا أولًا');
      await page.locator('.ovd-filters .chip').filter({ hasText: 'من 250' }).click();
      await until(async () => (await page.locator('.ovd-row').count()) === (A.bal >= 250 ? 1 : 0), 6000, 'حد أدنى');
      ok(true, 'فلتر الحد الأدنى 250');
      await page.locator('.ovd-filters .chip').filter({ hasText: 'الكل' }).click();
      await until(async () => (await page.locator('.ovd-row').count()) === 3, 6000, 'الكل');

      // تحصيل كامل من الصف
      const rowC = page.locator('.ovd-row').filter({ hasText: 'حسابات جيم' });
      await rowC.getByRole('button', { name: 'تحصيل', exact: true }).click();
      ok(Number(await S(page).locator('input[placeholder="0"]').inputValue()) === C.bal, `التحصيل من الصف يقترح ${C.bal}`);
      await footBtn(page, `تحصيل ${C.bal}`).click();
      await S(page).getByText('تم تحصيل').waitFor();
      await footBtn(page, 'تم').click();
      await until(async () => (await page.locator('.ovd-row').count()) === 2, 8000, 'اختفاء المسدِّد');
      ok(near(await balOf(C), 0), 'المسدَّد كاملًا يختفي من المتأخرين');

      // تذكير فردي وجماعي
      await page.locator('.ovd-row').filter({ hasText: 'حسابات الف' }).getByRole('button', { name: 'تذكير طالب حسابات الف' }).click();
      await page.waitForSelector('.sheet');
      await until(async () => (await S(page).locator('.item').count()) >= 1, 8000, 'طابور تذكير');
      ok((await S(page).innerText()).includes('طالب حسابات الف'), 'طابور التذكير الفردي يعرض الطالب');
      await footBtn(page, 'تم').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      await page.getByRole('button', { name: /تذكير الجميع/ }).click();
      await page.waitForSelector('.sheet');
      await until(async () => (await S(page).locator('.item').count()) === 2, 8000, 'طابور جماعي');
      ok(true, 'تذكير الجميع يفتح طابورًا بالطالبين');
      await footBtn(page, 'تم').click();
      await page.waitForSelector('.sheet', { state: 'detached' });

      // فلاتر المجموعة والسنتر
      await page.fill('input[aria-label="بحث في المتأخرين"]', '');
      await page.selectOption('select[aria-label="المجموعة"]', gA.id);
      const gl = await user.rpc('overdue_list', { p_group_id: gA.id, p_limit: 2000 });
      await until(async () => (await page.locator('.ovd-row').count()) === Math.min(50, gl.rows.length), 6000, 'مجموعة');
      const uiSum = amt(await page.locator('.ovd-sum-v').innerText());
      ok(near(uiSum, Number(gl.total)), `فلتر المجموعة (${gl.rows.length} طالبًا): الواجهة ${uiSum} والخادم ${gl.total}`);
      await page.selectOption('select[aria-label="المجموعة"]', '');
      if (await page.locator('select[aria-label="السنتر"]').count()) {
        await page.selectOption('select[aria-label="السنتر"]', cB.id);
        const cl = await user.rpc('overdue_list', { p_center_id: cB.id, p_limit: 2000 });
        await until(async () => near(amt(await page.locator('.ovd-sum-v').innerText()), Number(cl.total)), 6000, 'سنتر');
        ok(true, `فلتر السنتر (${cl.rows.length} طالبًا)`);
        await page.selectOption('select[aria-label="السنتر"]', '');
      }
      await shot(page, 'm-overdue.png');
      await noOverflow(page, 'المتأخرون 390');
    });

    // ------------------------------------------------------------------------------------------------ F
    await section('F. مستحق إضافي ومستحق جماعي وتسوية', page, async () => {
      await go(page, '/accounts', '.acc-hero');
      await page.getByRole('button', { name: 'مستحق إضافي' }).click();
      await page.waitForSelector('.sheet');
      ok((await S(page).locator('.segmented button').count()) === 2, 'المعلم يرى خيار «كل طلاب مجموعة»');
      await footBtn(page, 'إضافة المستحق').click();
      const t = await S(page).innerText();
      ok(t.includes('اختر الطالب.') && t.includes('اكتب مبلغًا أكبر من صفر.') && t.includes('اكتب بيانًا للمبلغ'), 'التحقق من الطالب والمبلغ والبيان');
      await S(page).locator('.acc-pick').click();
      await page.locator('.sheet input[aria-label="بحث عن طالب"]').fill('حسابات الف');
      await page.locator('.sheet .item').filter({ hasText: 'طالب حسابات الف' }).first().click();
      await S(page).locator('.acc-pick-t').waitFor();
      await S(page).locator('input[placeholder="0"]').fill('٧٥');
      await S(page).locator('.chip').filter({ hasText: 'ملزمة' }).first().click();
      await footBtn(page, 'إضافة المستحق').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      ok(near(await balOf(A), A.bal + 75), 'الرصيد زاد 75 (أرقام عربية تُحوَّل)');

      // جماعي
      await page.getByRole('button', { name: 'مستحق إضافي' }).click();
      await page.waitForSelector('.sheet');
      await S(page).locator('.segmented button').filter({ hasText: 'كل طلاب مجموعة' }).click();
      await S(page).locator('select').selectOption(gA.id);
      await S(page).locator('input[placeholder="0"]').fill('10');
      await S(page).locator('input[placeholder="مثال: ملزمة الفصل الأول"]').fill('رسوم نشاط');
      await footBtn(page, 'إضافة للمجموعة').click();
      await page.locator('.dialog-msg').waitFor();
      ok((await page.locator('.dialog-msg').innerText()).includes(gA.name), 'تأكيد المستحق الجماعي يذكر المجموعة');
      await footBtn(page, 'أضِف للجميع').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      ok(near(await balOf(A), A.bal + 85) && near(await balOf(B), B.bal - 80 + 10) && near(await balOf(C), 10), 'أُضيف 10 على كل طالب في المجموعة');

      // تسوية: خصم ثم زيادة
      await page.getByRole('button', { name: 'خصم / تسوية' }).click();
      await page.waitForSelector('.sheet');
      await S(page).locator('.acc-pick').click();
      await page.locator('.sheet input[aria-label="بحث عن طالب"]').fill('حسابات باء');
      await page.locator('.sheet .item').filter({ hasText: 'طالب حسابات باء' }).first().click();
      await S(page).locator('input[placeholder="0"]').fill('50');
      await S(page).locator('input[placeholder="مثال: خصم أخوة"]').fill('خصم أخوة');
      await footBtn(page, 'تسجيل الخصم').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      const b1 = B.bal - 80 + 10 - 50;
      ok(near(await balOf(B), b1), 'الخصم نقص 50');
      await page.getByRole('button', { name: 'خصم / تسوية' }).click();
      await page.waitForSelector('.sheet');
      await S(page).locator('.segmented button').filter({ hasText: 'زيادة' }).click();
      await S(page).locator('.acc-pick').click();
      await page.locator('.sheet input[aria-label="بحث عن طالب"]').fill('حسابات باء');
      await page.locator('.sheet .item').filter({ hasText: 'طالب حسابات باء' }).first().click();
      await S(page).locator('input[placeholder="0"]').fill('20');
      await S(page).locator('input[placeholder="مثال: خصم أخوة"]').fill('تصحيح خطأ');
      await footBtn(page, 'تسجيل الزيادة').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      ok(near(await balOf(B), b1 + 20), 'الزيادة أضافت 20');
      B.bal2 = b1 + 20; A.bal2 = A.bal + 85;
    });

    // ------------------------------------------------------------------------------------------------ G
    await section('G. المصروفات وصافي الربح', page, async () => {
      const ym = today.slice(0, 7);
      const last = new Date(Number(ym.slice(0, 4)), Number(ym.slice(5, 7)), 0).getDate();
      const monthList = async () => user.rpc('list_expenses', { p_from: `${ym}-01`, p_to: `${ym}-${String(last).padStart(2, '0')}` });
      const n0 = (await monthList()).length;
      await go(page, '/accounts/expenses', '.exp-sum');
      ok((await page.locator('.exp-row').count()) === n0, `قائمة المصروفات مطابقة للخادم (${n0})`);
      await page.getByRole('button', { name: 'مصروف جديد' }).first().click();
      await page.waitForSelector('.sheet');
      await footBtn(page, 'إضافة المصروف').click();
      const t = await S(page).innerText();
      ok(t.includes('اكتب بيان المصروف.') && t.includes('اكتب مبلغًا أكبر من صفر.'), 'التحقق من البيان والمبلغ');
      await S(page).locator('input[placeholder="مثال: إيجار القاعة"]').fill('إيجار القاعة');
      await S(page).locator('input[placeholder="0"]').fill('500');
      await S(page).locator('select').selectOption(cfg.centers[0].id);
      await footBtn(page, 'إضافة المصروف').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      await page.getByRole('button', { name: 'مصروف جديد' }).first().click();
      await page.waitForSelector('.sheet');
      await S(page).locator('.chip').filter({ hasText: 'كهرباء' }).first().click();
      await S(page).locator('input[placeholder="0"]').fill('٨٠');
      await footBtn(page, 'إضافة المصروف').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      await until(async () => (await page.locator('.exp-row').count()) === n0 + 2, 8000, 'صفان جديدان');
      const L = await monthList();
      const sumL = L.reduce((n, e) => n + Number(e.amount), 0);
      ok(near(amt(await page.locator('.exp-sum-v').innerText()), sumL), 'إجمالي المصروفات مطابق للخادم');
      ok(L.some((e) => e.title === 'كهرباء' && Number(e.amount) === 80 && !e.center_id) && L.some((e) => e.title === 'إيجار القاعة' && e.center_id === cfg.centers[0].id), 'المصروفان محفوظان (سنتر وعام)');

      // تفصيل الصافي: الصافي = المحصَّل − النصيب − الإيجار − المصروفات
      const dd = page.locator('.exp-net dd');
      await page.waitForSelector('.exp-net');
      const v = []; for (let i = 0; i < 5; i++) v.push(amt(await dd.nth(i).innerText()));
      ok(near(v[4], v[0] - v[1] - v[2] - v[3]), `الصافي ${v[4]} = ${v[0]} − ${v[1]} − ${v[2]} − ${v[3]}`);
      ok(near(v[3], sumL), 'المصروفات في الصافي = إجمالي القائمة');
      ok(((await page.locator('.exp-net-t').getAttribute('class')) || '').includes(v[4] >= 0 ? 'ok' : 'bad'), 'لون الصافي حسب الإشارة');
      await shot(page, 'm-expenses.png');
      await noOverflow(page, 'المصروفات 390');

      // أشهر
      const cur = await page.locator('.tdy-date .h3').innerText();
      await page.getByRole('button', { name: 'الشهر السابق' }).click();
      await until(async () => (await page.locator('.tdy-date .h3').innerText()) !== cur, 5000, 'الشهر السابق');
      ok(await page.getByRole('button', { name: 'الشهر التالي' }).isEnabled(), 'الشهر التالي متاح بعد الرجوع');
      await page.getByRole('button', { name: 'الشهر التالي' }).click();
      await until(async () => (await page.locator('.tdy-date .h3').innerText()) === cur, 5000, 'الشهر الحالي');
      ok(await page.getByRole('button', { name: 'الشهر التالي' }).isDisabled(), 'لا تنقّل إلى مستقبل');

      // حذف
      await page.locator('button[aria-label="حذف إيجار القاعة"]').click();
      await footBtn(page, 'حذف').click();
      await until(async () => (await page.locator('.exp-row').count()) === n0 + 1, 8000, 'حذف');
      ok(!(await monthList()).some((e) => e.title === 'إيجار القاعة'), 'حُذف المصروف في الخادم');
    });

    // ------------------------------------------------------------------------------------------------ H
    await section('H. مساعد: تحصيل وإلغاء وإقفال، وحدود الصلاحيات', AS.page, async () => {
      const inv = await user.rpc('create_invite', { p_name: 'سلمى', p_centers: [gA.center_id], p_can_collect: true });
      const mkAsst = async (code, name) => {
        const email = `s${Date.now()}${Math.floor(Math.random() * 999)}@test.dev`;
        const su = await api('/auth/v1/signup', { email, password: 'secret123' }, null, user.anon);
        await api('/rest/v1/rpc/redeem_invite', { p_code: code, p_name: name }, su.access_token, user.anon);
        return { email, password: 'secret123', rpc: (fn, args) => api('/rest/v1/rpc/' + fn, args || {}, su.access_token, user.anon) };
      };
      const salma = await mkAsst(inv.code, 'سلمى');
      const inv2 = await user.rpc('create_invite', { p_name: 'منى', p_centers: [gA.center_id], p_can_collect: false });
      const mona = await mkAsst(inv2.code, 'منى');

      await login(AS.page, salma);
      await go(AS.page, '/accounts', '.acc-hero');
      ok((await AS.page.locator('.acc-tile').count()) === 3, 'ثلاث بطاقات للمساعد (بلا المصروفات)');
      ok((await AS.page.getByRole('button', { name: 'خصم / تسوية' }).count()) === 0 && (await AS.page.locator('.acc-snap').count()) === 0, 'لا تسوية ولا لمحة صافي ربح للمساعد');
      await AS.page.getByRole('button', { name: 'مستحق إضافي' }).click();
      await AS.page.waitForSelector('.sheet');
      ok((await S(AS.page).locator('.segmented').count()) === 0, 'لا مستحق جماعي للمساعد');
      await footBtn(AS.page, 'إلغاء').click();
      await AS.page.waitForSelector('.sheet', { state: 'detached' });

      // تحصيل نقدي من الواجهة + تحويل ونقدي بالخطأ من الخادم
      await AS.page.fill('input[aria-label="بحث عن طالب للتحصيل"]', 'حسابات باء');
      await AS.page.waitForSelector('.acc-quick-res .item');
      await AS.page.locator('.acc-quick-res .item').first().click();
      await S(AS.page).locator('input[placeholder="0"]').fill('90');
      await footBtn(AS.page, 'تحصيل 90').click();
      await S(AS.page).getByText('تم تحصيل').waitFor();
      await footBtn(AS.page, 'تم').click();
      await AS.page.waitForSelector('.sheet', { state: 'detached' });
      await salma.rpc('collect_payment', { p_student_id: A.id, p_amount: 40, p_method: 'transfer' });
      const mistake = await salma.rpc('collect_payment', { p_student_id: A.id, p_amount: 30, p_method: 'cash' });

      // إلغاء: أزرار الإلغاء لإيصالاتها فقط
      await go(AS.page, '/accounts/payments', '.pay-row');
      const log = await salma.rpc('payments_log', { p_from: today, p_to: today, p_limit: 500 });
      const mine = log.filter((p) => p.collected_by_name === 'سلمى' && !p.voided_at).length;
      ok(mine === 3 && (await AS.page.locator('button[aria-label^="إلغاء الإيصال رقم"]').count()) === 3, `زر الإلغاء لإيصالاتها الثلاثة فقط (من ${log.length} ظاهرة)`);
      await AS.page.locator(`button[aria-label="إلغاء الإيصال رقم ${mistake.receipt_no}"]`).click();
      await S(AS.page).locator('input').fill('مبلغ خاطئ');
      await footBtn(AS.page, 'إلغاء الإيصال').click();
      await until(async () => (await AS.page.locator('.pay-row.voided').count()) >= 1 && (await AS.page.locator('button[aria-label^="إلغاء الإيصال رقم"]').count()) === 2, 8000, 'إلغاء المساعد');
      ok(true, 'المساعد ألغى إيصاله الخاطئ');

      ok(await rejects(() => salma.rpc('void_payment', { p_payment_id: pB.payment_id, p_reason: 'x' })), 'الخادم يرفض إلغاء المساعد إيصال غيره');
      ok(await rejects(() => salma.rpc('add_expense', { p: { title: 'x', amount: 5, spent_on: today } })), 'الخادم يرفض مصروفات المساعد');
      ok(await rejects(() => salma.rpc('add_group_charge', { p_group_id: gA.id, p_amount: 5, p_description: 'x' })), 'الخادم يرفض المستحق الجماعي من المساعد');
      ok(await rejects(() => salma.rpc('add_charge', { p_student_id: A.id, p_amount: -10, p_description: 'x', p_kind: 'adjustment' })), 'الخادم يرفض التسوية من المساعد');
      const finS = await salma.rpc('analytics_finance', {});
      const cfgS = await salma.rpc('get_config', {});
      ok(finS.centers.every((c) => c.share_pct === null && c.rent_monthly === null) && finS.general_expenses === null, 'تحليل المالية يخفي النسبة والإيجار والمصروفات عن المساعد');
      ok(cfgS.centers.every((c) => !('share_pct' in c) && !('rent_monthly' in c)), 'إعدادات المساعد بلا نسبة السنتر ولا إيجاره');
      await go(AS.page, '/accounts/expenses', '.empty');
      ok(await AS.page.getByText('المصروفات للمعلم فقط').isVisible(), 'شاشة المصروفات مغلقة للمساعد');

      // المعلم: من حصّل ولم يُقفل
      await go(page, '/accounts/closing', '.clo-card');
      await until(async () => (await page.locator('.callout').filter({ hasText: 'حصّلوا ولم يُرسلوا الإقفال' }).count()) === 1, 8000, 'تنبيه عدم الإقفال');
      ok((await page.locator('.callout').filter({ hasText: 'حصّلوا' }).innerText()).includes('سلمى'), 'تنبيه المعلم يذكر من لم يُقفل');

      // المساعد: الإقفال
      await go(AS.page, '/accounts/closing', '.clo-card');
      const stats = AS.page.locator('.clo-stats .clo-v');
      ok(near(amt(await stats.nth(0).innerText()), 90) && near(amt(await stats.nth(1).innerText()), 40) && amt(await stats.nth(2).innerText()) === 2, 'عهدة المساعد: نقد 90 وتحويل 40 وإيصالان (بعد الإلغاء)');
      ok(Number(await AS.page.locator('.clo-card input').first().inputValue()) === 90, 'المبلغ الفعلي المقترح = المتوقع');
      await AS.page.locator('.clo-card input').first().fill('70');
      ok(await AS.page.locator('.clo-diff').getByText('عجز').isVisible(), 'يظهر العجز فورًا');
      await AS.page.getByRole('button', { name: 'إقفال اليوم وإرساله للمعلم' }).click();
      ok(await AS.page.getByText('يوجد فرق بين المتوقع والفعلي').isVisible(), 'سبب الفرق مطلوب');
      ok((await salma.rpc('list_closings', { p_from: today, p_to: today })).length === 0, 'لم يُرسَل شيء بدون سبب');
      await shot(AS.page, 'm-closing-asst.png');
      await AS.page.locator('.clo-card textarea').fill('أعطيت الباقي لطالب');
      await AS.page.getByRole('button', { name: 'إقفال اليوم وإرساله للمعلم' }).click();
      await AS.page.locator('.clo-card .badge').filter({ hasText: 'بانتظار التأكيد' }).waitFor();
      ok(true, 'أُرسل الإقفال وظهرت حالة «بانتظار التأكيد»');
      ok(near(Number((await salma.rpc('list_closings', { p_from: today, p_to: today }))[0].diff), -20), 'الفرق −20 محسوب في الخادم');
      const myClosing = (await salma.rpc('list_closings', { p_from: today, p_to: today }))[0];
      ok(await rejects(() => salma.rpc('confirm_closing', { p_closing_id: myClosing.id, p_status: 'confirmed' })), 'المساعد لا يؤكد إقفاله بنفسه');
      const mineNow = (await salma.rpc('payments_log', { p_from: today, p_to: today })).find((p) => p.collected_by_name === 'سلمى' && !p.voided_at);
      ok(await rejects(() => salma.rpc('void_payment', { p_payment_id: mineNow.id, p_reason: 'بعد الإقفال' })), 'الخادم يرفض إلغاء المساعد إيصالًا بعد إرسال إقفاله');

      // المعلم: بطاقة الإقفال، رفض ثم تأكيد
      await go(page, '/accounts', '.acc-hero');
      ok((await page.locator('.acc-tile').filter({ hasText: 'إقفال اليوم' }).innerText()).includes('ينتظر تأكيدك'), 'بطاقة الإقفال تنبّه المعلم');
      await go(page, '/accounts/closing', '.clo-row');
      const row = page.locator('.clo-row').filter({ hasText: 'سلمى' });
      ok((await row.innerText()).includes('عجز'), 'صف سلمى يعرض العجز');
      await row.getByRole('button', { name: 'رفض', exact: true }).click();
      await footBtn(page, 'رفض الإقفال').click();
      await row.locator('.badge').filter({ hasText: 'مرفوض' }).waitFor();
      ok((await row.getByRole('button', { name: 'رفض', exact: true }).count()) === 0 && (await row.getByRole('button', { name: 'تأكيد الاستلام' }).count()) === 1, 'بعد الرفض يبقى «تأكيد الاستلام» فقط');
      await shot(page, 'm-closing-owner.png');

      await AS.page.locator('.callout').filter({ hasText: 'رفض المعلم' }).waitFor({ timeout: 9000 });
      ok(true, 'المساعد يرى الرفض لحظيًا على صفحته المفتوحة (بلا إعادة تحميل)');
      await AS.page.locator('.clo-card input').first().fill('90');
      ok(await AS.page.locator('.clo-diff').getByText('مطابق').isVisible(), 'المطابقة بعد التصحيح');
      await AS.page.getByRole('button', { name: 'تحديث الإقفال' }).click();
      await AS.page.locator('.clo-card .badge').filter({ hasText: 'بانتظار التأكيد' }).waitFor();

      await go(page, '/accounts/closing', '.clo-row');
      await row.getByRole('button', { name: 'تأكيد الاستلام' }).click();
      await footBtn(page, 'تأكيد الاستلام').click();
      await row.locator('.badge').filter({ hasText: 'تم تأكيد الاستلام' }).waitFor();
      ok((await row.getByRole('button').count()) === 1 && (await row.getByRole('button', { name: 'إعادة فتح' }).count()) === 1, 'بعد التأكيد يبقى «إعادة فتح» فقط');
      ok((await row.getByText('تغيّر النقد بعد الإقفال').count()) === 0, 'لا تنبيه تغيّر والنقد مطابق');

      await AS.page.locator('.callout').filter({ hasText: 'تم تأكيد استلام هذا اليوم' }).waitFor({ timeout: 9000 });
      ok((await AS.page.locator('.clo-card input').count()) === 0, 'اليوم مقفل على المساعد لحظيًا بعد التأكيد');
      ok(await rejects(() => salma.rpc('close_day', { p_date: today, p_counted: 1, p_note: 'x' })), 'الخادم يرفض تعديل إقفال مؤكَّد');

      // تحصيل جديد بعد التأكيد: تنبيه للطرفين ثم إعادة فتح وإعادة إرسال وتأكيد
      await salma.rpc('collect_payment', { p_student_id: A.id, p_amount: 25, p_method: 'cash' });
      await AS.page.locator('.callout').filter({ hasText: 'تغيّر نقدك المتوقع بعد الإقفال' }).waitFor({ timeout: 9000 });
      ok((await AS.page.locator('.callout').filter({ hasText: 'تغيّر نقدك' }).innerText()).includes('اطلب من المعلم إعادة فتح الإقفال'), 'المساعد يُنبَّه إلى تحصيل بعد التأكيد');
      await go(page, '/accounts/closing', '.clo-row');
      await row.getByText('تغيّر النقد بعد الإقفال').waitFor();
      await row.screenshot({ path: SH + 'm-closing-drift.png' });
      await AS.page.locator('.clo-card').screenshot({ path: SH + 'm-closing-drift-asst.png' });
      await row.getByRole('button', { name: 'إعادة فتح' }).click();
      await footBtn(page, 'إعادة الفتح').click();
      await row.locator('.badge').filter({ hasText: 'مرفوض' }).waitFor();
      await AS.page.locator('.callout').filter({ hasText: 'رفض المعلم' }).waitFor({ timeout: 9000 });
      ok(near(amt(await AS.page.locator('.clo-stats .clo-v').nth(0).innerText()), 115), 'النقد المتوقع صار 115 (90 + 25)');
      await AS.page.locator('.clo-card input').first().fill('115');
      await AS.page.getByRole('button', { name: 'تحديث الإقفال' }).click();
      await AS.page.locator('.clo-card .badge').filter({ hasText: 'بانتظار التأكيد' }).waitFor();
      await go(page, '/accounts/closing', '.clo-row');
      await row.getByRole('button', { name: 'تأكيد الاستلام' }).click();
      await footBtn(page, 'تأكيد الاستلام').click();
      await row.locator('.badge').filter({ hasText: 'تم تأكيد الاستلام' }).waitFor();
      ok((await row.getByText('تغيّر النقد بعد الإقفال').count()) === 0 && near(Number((await salma.rpc('list_closings', { p_from: today, p_to: today }))[0].expected_cash), 115), 'تأكيد جديد بلقطة 115 دون تنبيه');

      // مساعد بلا صلاحية التحصيل
      await login(NC.page, mona);
      await go(NC.page, '/accounts');
      await NC.page.getByText('الحسابات للمعلم ومن لديه صلاحية التحصيل').waitFor();
      ok(true, 'مساعد بلا صلاحية التحصيل يرى شاشة مقفلة');
    });

    // ------------------------------------------------------------------------------------------------ I
    const D = await launch({ width: 390, height: 844, dark: true, scale: 1 });
    const W = await launch({ width: 1280, height: 800, scale: 1 });
    [D, W].forEach((x) => { track(x.page); allLogs.push(x.logs); x.page.setDefaultTimeout(9000); });
    try {
      await section('I. لقطات: الأجهزة الصغيرة والداكنة وسطح المكتب', page, async () => {
        await go(page, '/accounts', '.acc-hero'); await shot(page, 'm-accounts.png', true);
        await login(D.page, user);
        await go(D.page, '/accounts', '.acc-hero'); await shot(D.page, 'k-accounts.png', true);
        await go(D.page, `/receipt/${pB.payment_id}`, '.rcp'); await shot(D.page, 'k-receipt.png', true);
        await go(D.page, '/accounts/overdue', '.ovd-row'); await shot(D.page, 'k-overdue.png');
        await login(W.page, user);
        await go(W.page, '/accounts', '.acc-hero'); await shot(W.page, 'w-accounts.png', true);
        await go(W.page, '/accounts/overdue', '.ovd-row'); await shot(W.page, 'w-overdue.png');
        await go(W.page, '/accounts/payments', '.pay-row'); await shot(W.page, 'w-payments.png');
        await go(W.page, '/accounts/closing', '.clo-card'); await shot(W.page, 'w-closing.png');
        await go(page, `/receipt/${pB.payment_id}`, '.rcp'); await shot(page, 'm-receipt-ok.png', true);
        ok(true, 'اللقطات');
      });
    } finally { await D.browser.close(); await W.browser.close(); }
  } finally { await M.browser.close(); await AS.browser.close(); await NC.browser.close(); }

  const unexpected = bad.filter((b) => !/student_profile /.test(b));
  ok(unexpected.length === 0, `لا استجابات فاشلة غير متوقعة ${unexpected.length ? JSON.stringify(unexpected) : ''}`);
  const logs = allLogs.flat().filter((l) => !/Failed to load resource|ERR_INTERNET_DISCONNECTED/.test(l));
  ok(logs.length === 0, `سجل المتصفح فارغ ${logs.length ? '\n' + logs.slice(0, 10).join('\n') : ''}`);
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
