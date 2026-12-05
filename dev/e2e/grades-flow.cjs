// سيناريو شاشات الدرجات: إنشاء تقييم، رصد بلوحة المفاتيح (بحث ← درجة ← Enter، تسلسل، غائب، خطأ تجاوز الدرجة الكلية،
// تصحيح، مسح، صفر)، الفلاتر، بلا إنترنت ثم عودة، النتيجة والترتيب والإرسال والطباعة، التعديل والحذف، لقطات فاتحة/داكنة.
// التشغيل: bash dev/up.sh && node dev/e2e/grades-flow.cjs      (ONLY=ABC لتشغيل أقسام محددة)
const fs = require('fs');
const { seed, launch, login, BASE } = require('./lib.cjs');
const SH = 'dev/shots/grades/';
fs.mkdirSync(SH, { recursive: true });
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, ms = 9000, what = '') => { const t = Date.now(); for (;;) { try { if (await fn()) return true; } catch { /* أعد المحاولة */ } if (Date.now() - t > ms) throw new Error(`until: انتهت المهلة ${what}`); await sleep(120); } };
const go = async (p, hash, sel) => { await p.goto(`${BASE}/index.html#${hash}`); if (sel) await p.waitForSelector(sel, { timeout: 10000 }); };
const shot = async (p, f) => { await sleep(300); await p.screenshot({ path: SH + f }); };
const digits = (s) => parseInt(String(s || '').replace(/\D/g, ''), 10);
const footBtn = (p, name) => p.locator('.sheet-foot').last().getByRole('button', { name, exact: true });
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

(async () => {
  const user = await seed({ demo: true });
  const cfg = await user.rpc('get_config', {});
  const gA = cfg.groups.find((g) => g.name.startsWith('الثالث'));
  // نضمن 16 طالبًا على الأقل في المجموعة ليكون الرصد المتتالي واقعيًا
  const first = await user.rpc('create_assessment', { p_group_id: gA.id, p_title: 'تهيئة', p_kind: 'exam', p_total: 10, p_date: new Date().toISOString().slice(0, 10) });
  let probe = await user.rpc('assessment_sheet', { p_assessment_id: first });
  const gen = (await user.rpc('generate_cards', { p_start: 90001, p_count: 20 })).codes.map(String);
  for (let i = probe.rows.length; i < 16; i++) await user.rpc('register_student', { p_center_id: gA.center_id, p_group_id: gA.id, p_name: `طالب اختبار ${i + 1}`, p_father_phone: `0101234${String(5000 + i)}`, p_code: gen[i] });
  await user.rpc('delete_assessment', { p_id: first });
  console.log('مجموعة الاختبار:', gA.name);

  const bad = []; const saves = []; const allLogs = [];
  const track = (p) => {
    p.on('response', async (r) => { if (r.status() >= 400) { let b = ''; try { b = (await r.text()).slice(0, 160); } catch { /* تجاهل */ } bad.push(`${(r.url().split('/rpc/')[1] || r.url()).split('?')[0]} ${r.status()} ${b}`); } });
    p.on('request', (r) => { if (r.url().includes('/rpc/save_score') && r.method() === 'POST') { try { saves.push(JSON.parse(r.postData())); } catch { /* تجاهل */ } } });
  };

  const M = await launch({ width: 390, height: 844, scale: 1 });
  track(M.page); allLogs.push(M.logs);
  const page = M.page; page.setDefaultTimeout(9000);
  let aid; let S = []; let base = 0; const exp = new Map(); // student_id → { score, absent }
  const rowSel = (sid) => `.grd-row[data-sid="${sid}"]`;
  const inSel = (sid) => `${rowSel(sid)} .grd-in`;
  const activeSid = () => page.evaluate(() => { const r = document.activeElement && document.activeElement.closest && document.activeElement.closest('[data-sid]'); return r ? r.dataset.sid : null; });
  const serverRows = async () => (await user.rpc('assessment_sheet', { p_assessment_id: aid })).rows;
  const counterNums = async () => { const t = await page.locator('.grd-counter').innerText(); const m = t.match(/رُصد\s*(\d+)\s*من\s*(\d+)/); return m ? [Number(m[1]), Number(m[2]) - Number(m[1])] : null; };
  const type = async (txt) => { await page.keyboard.type(txt); };

  try {
    await section('A. إنشاء تقييم من الواجهة', page, async () => {
      await login(page, user);
      await go(page, '/grades', '.grd-item');
      base = await page.locator('.grd-item').count();
      ok(base > 0, `قائمة التقييمات تعرض تقييمات البيانات التجريبية (${base})`);
      await page.getByRole('button', { name: 'تقييم جديد' }).first().click();
      await page.waitForSelector('.sheet');
      await footBtn(page, 'إنشاء وبدء الرصد').click();
      ok(await page.locator('.sheet .field-err, .sheet [role=alert], .sheet .err').count() >= 2, 'التحقق: العنوان والمجموعة والدرجة الكلية مطلوبة');
      await page.locator('.sheet input[placeholder="مثال: امتحان الباب الأول"]').fill('اختبار الباب الأول');
      await page.selectOption('.sheet select', gA.id);
      await page.locator('.sheet input[placeholder="50"]').fill('٥٠'); // أرقام عربية تُحوَّل
      await footBtn(page, 'إنشاء وبدء الرصد').click();
      await page.waitForSelector('.grd-row', { timeout: 10000 });
      aid = /\/grades\/([0-9a-f-]{36})/.exec(page.url())[1];
      S = await serverRows();
      for (const r of S) exp.set(r.student_id, { score: null, absent: false });
      const a = (await user.rpc('list_assessments', {})).find((x) => x.id === aid);
      ok(a && Number(a.total) === 50 && a.title === 'اختبار الباب الأول', 'التقييم أُنشئ بالعنوان والدرجة الكلية 50 (الأرقام العربية تحوّلت)');
      ok(S.length >= 16 && (await page.locator('.grd-row').count()) === S.length, `ورقة الرصد تعرض كل الطلاب (${S.length})`);
      ok(await page.locator('.topbar').isHidden() && await page.locator('.tabbar').isHidden(), 'الشاشة كاملة: لا شريط علوي ولا تبويبات');
      const c = await counterNums(); ok(c && c[0] === 0 && c[1] === S.length, 'العداد: رُصد 0 ومتبقي = عدد الطلاب');
    });

    await section('B. بحث ثم درجة ثم Enter (الأوراق بترتيب عشوائي)', page, async () => {
      const t = S[3];
      await page.locator('.grd-find input').fill(String(t.code));
      ok((await page.locator('.grd-row').count()) === 1, 'البحث بالكود يُبقي طالبًا واحدًا');
      await page.locator('.grd-find input').press('Enter');
      ok((await activeSid()) === t.student_id, 'Enter في البحث يضع المؤشر على درجة هذا الطالب');
      await type('45'); await page.keyboard.press('Enter');
      ok(await page.evaluate(() => document.activeElement && document.activeElement.type === 'search') && (await page.locator('.grd-find input').inputValue()) === '', 'بعد Enter يعود المؤشر لمربع البحث فارغًا');
      exp.set(t.student_id, { score: 45, absent: false });
      await until(async () => { const r = (await serverRows()).find((x) => x.student_id === t.student_id); return r && Number(r.score) === 45; }, 8000, 'حفظ 45');
      ok(true, 'الدرجة 45 محفوظة في الخادم');
      // بحث بالاسم الجزئي (بدون همزات) يعثر على الطالب
      await page.locator('.grd-find input').fill(S[5].name.split(' ')[0].replace(/[أإآ]/g, 'ا'));
      ok((await page.locator(rowSel(S[5].student_id)).count()) === 1, 'البحث بالاسم يتجاوز اختلاف الهمزات');
      await page.locator('.grd-find input').fill('zzzz');
      ok(/لا يوجد طالب/.test(await page.locator('.empty').innerText()), 'بحث بلا نتيجة: رسالة واضحة');
      await page.locator('.grd-find input').fill('');
    });

    await section('C. رصد متتالٍ بلوحة المفاتيح: غائب، خطأ، تصحيح، مسح، صفر', page, async () => {
      const N = S.length; const last = N - 2; // نترك آخر طالبين للفلتر
      const plan = { 0: '30', 1: '41.5', 2: 'غ', 4: '38', 5: '55', 6: '0', 7: '49.5', 8: '25', 9: '37', 10: '50', 11: '12' };
      for (let i = 12; i < last; i++) plan[i] = String(20 + ((i * 3) % 30));
      await page.locator(inSel(S[0].student_id)).click();
      ok((await activeSid()) === S[0].student_id, 'المؤشر على أول طالب');
      for (let i = 0; i < last; i++) {
        const sid = S[i].student_id;
        if ((await activeSid()) !== sid) throw new Error(`المؤشر ليس على الصف ${i}`);
        if (i === 3) { // درجة موجودة: Enter بلا تغيير لا يرسل شيئًا
          const before = saves.length; await page.keyboard.press('Enter'); await sleep(250);
          ok(saves.length === before, 'Enter على درجة لم تتغير لا يرسل طلبًا للخادم'); continue;
        }
        const v = plan[i];
        if (v === 'غ') { await type('غ'); exp.set(sid, { score: null, absent: true }); await until(async () => (await activeSid()) === S[i + 1].student_id, 4000, 'انتقال بعد غائب'); ok(true, 'الحرف «غ» يسجّل غائبًا وينتقل للتالي'); continue; }
        await type(v); await page.keyboard.press('Enter');
        if (i === 5) { // تجاوز الدرجة الكلية
          await page.waitForSelector(`${rowSel(sid)} .grd-err`);
          const m = await page.locator(`${rowSel(sid)} .grd-err`).innerText();
          ok(/أكبر من الدرجة الكلية \(50\)/.test(m), `رسالة تجاوز الدرجة الكلية واضحة: «${m}»`);
          ok((await activeSid()) === sid, 'المؤشر يبقى في الحقل حتى يُصحَّح');
          ok(!saves.some((s) => Number(s.p_score) > 50), 'لم يُرسل أي طلب بدرجة أكبر من الكلية');
          await shot(page, 'sheet-error-390.png');
          await page.keyboard.press('Control+a'); await type('46'); await page.keyboard.press('Enter');
          await page.waitForFunction((s) => !document.querySelector(`.grd-row[data-sid="${s}"] .grd-err`), sid);
          exp.set(sid, { score: 46, absent: false }); continue;
        }
        exp.set(sid, { score: Number(v), absent: false });
      }
      await until(async () => { const rs = await serverRows(); return S.slice(0, last).every((s, i) => { const r = rs.find((x) => x.student_id === s.student_id); return r && r.entered; }); }, 9000, 'حفظ التسلسل');
      ok(true, `رُصد ${last} طالبًا بلوحة المفاتيح فقط`);

      // تصحيح: ↑ خمس مرات ثم درجة جديدة
      const tIdx = last - 5; // نحن الآن على الصف last
      for (let k = 0; k < 5; k++) await page.keyboard.press('ArrowUp');
      ok((await activeSid()) === S[tIdx].student_id, 'السهم لأعلى يتنقل بين الطلاب');
      await type('33'); await page.keyboard.press('Enter');
      exp.set(S[tIdx].student_id, { score: 33, absent: false });
      // Shift+Enter يرجع للسابق
      ok((await activeSid()) === S[tIdx + 1].student_id, 'Enter بعد التصحيح ينتقل للتالي');
      await page.keyboard.press('Shift+Enter');
      ok((await activeSid()) === S[tIdx].student_id, 'Shift+Enter يرجع للطالب السابق');

      // مسح درجة: Backspace ثم Enter
      await page.locator(inSel(S[1].student_id)).click();
      await page.keyboard.press('Backspace'); await page.keyboard.press('Enter');
      exp.set(S[1].student_id, { score: null, absent: false });
      await until(async () => { const r = (await serverRows()).find((x) => x.student_id === S[1].student_id); return r && !r.entered; }, 8000, 'مسح الدرجة');
      ok(true, 'حقل فارغ + Enter يمسح الدرجة من الخادم');
      await page.locator(inSel(S[1].student_id)).click(); await type('44'); await page.keyboard.press('Enter');
      exp.set(S[1].student_id, { score: 44, absent: false });

      // التطابق التام مع الخادم
      await until(async () => { const rs = await serverRows(); return [...exp].every(([sid, e]) => { const r = rs.find((x) => x.student_id === sid); return r && (e.absent ? r.absent : !r.absent) && ((e.score === null && r.score === null) || Number(r.score) === e.score); }); }, 9000, 'التطابق مع الخادم');
      ok(true, 'كل الدرجات في الخادم تطابق ما كُتب (بما فيها صفر وكسور وغائب)');
      const c = await counterNums(); const entered = [...exp.values()].filter((e) => e.score !== null || e.absent).length;
      ok(c && c[0] === entered && c[1] === S.length - entered, `العداد صحيح: رُصد ${entered} ومتبقي ${S.length - entered}`);
    });

    await section('D. الفلاتر وإكمال الرصد', page, async () => {
      const todo = S.filter((s) => !exp.get(s.student_id).absent && exp.get(s.student_id).score === null);
      const blur = () => page.evaluate(() => document.activeElement && document.activeElement.blur());
      await blur(); // على الهاتف تختفي الفلاتر أثناء الكتابة فقط
      await page.locator('.grd-find .chip', { hasText: 'لم يُرصد' }).click();
      ok((await page.locator('.grd-row').count()) === todo.length, `فلتر «لم يُرصد» يعرض ${todo.length}`);
      await page.locator('.grd-find .chip', { hasText: 'غائب' }).click();
      ok((await page.locator('.grd-row').count()) === 1, 'فلتر «غائب» يعرض الغائب الوحيد');
      await page.locator('.grd-find .chip', { hasText: 'لم يُرصد' }).click();
      await page.locator(`.grd-row .grd-in`).first().click();
      ok(await page.locator('.grd-chips').isHidden(), 'على الهاتف تُخفى الفلاتر أثناء كتابة الدرجة لتوفير المساحة');
      for (let i = 0; i < todo.length; i++) {
        ok((await page.locator('.grd-row').count()) === todo.length, i === 0 ? 'الصفوف المرصودة تبقى ظاهرة أثناء الفلتر (لا تقفز القائمة)' : 'القائمة ثابتة');
        const sid = await activeSid(); await type(String(15 + i)); await page.keyboard.press('Enter'); exp.set(sid, { score: 15 + i, absent: false });
        if (i === todo.length - 1) break;
      }
      await until(async () => (await counterNums())?.[1] === 0, 8000, 'متبقي 0');
      ok(await page.locator('.callout.ok').isVisible() && /اكتمل رصد/.test(await page.locator('.callout.ok').innerText()), 'رسالة «اكتمل الرصد» مع رابط النتيجة');
      await blur();
      await page.locator('.grd-find .chip', { hasText: 'الكل' }).click();
      await page.locator('.grd-in').first().scrollIntoViewIfNeeded();
      await shot(page, 'sheet-done-390.png');
      await until(async () => { const rs = await serverRows(); return rs.every((r) => r.entered); }, 8000, 'كل الصفوف مرصودة');
      ok(true, 'كل الطلاب مرصودون في الخادم');
    });

    await section('E. بلا إنترنت ثم عودة الاتصال', page, async () => {
      const t = S[0];
      await M.context.setOffline(true);
      await until(async () => await page.locator('.grd-sync.off').isVisible(), 5000, 'شريط بلا اتصال');
      await page.locator(inSel(t.student_id)).click(); await page.keyboard.press('Control+a'); await type('27'); await page.keyboard.press('Enter');
      await page.waitForSelector(`${rowSel(t.student_id)} .grd-mark.warn`);
      ok(true, 'الدرجة تظهر «محفوظة على الجهاز» (ساعة) بلا اتصال');
      ok(/27/.test(await page.locator(inSel(t.student_id)).inputValue()), 'القيمة المكتوبة تبقى ظاهرة');
      const before = Number((await serverRows().catch(() => [{}]))[0]?.score);
      void before;
      await shot(page, 'sheet-offline-390.png');
      await M.context.setOffline(false);
      await until(async () => { const r = (await serverRows()).find((x) => x.student_id === t.student_id); return r && Number(r.score) === 27; }, 12000, 'وصول الدرجة بعد الاتصال');
      exp.set(t.student_id, { score: 27, absent: false });
      await until(async () => (await page.locator(`${rowSel(t.student_id)} .grd-mark.warn`).count()) === 0 && (await page.locator('.grd-sync').count()) === 0, 8000, 'زوال علامة الانتظار');
      ok(true, 'عند عودة الاتصال أُرسلت الدرجة تلقائيًا وزالت العلامة والشريط');
    });

    await section('F. النتيجة والترتيب والإرسال والطباعة', page, async () => {
      await page.getByRole('button', { name: 'النتيجة' }).first().click();
      await page.waitForSelector('.grd-rank', { timeout: 10000 });
      const res = await user.rpc('assessment_results', { p_assessment_id: aid });
      ok((await page.locator('.grd-rank').count()) === res.ranking.length, `الترتيب يعرض ${res.ranking.length} طالبًا`);
      const first = (await page.locator('.grd-rank').first().innerText());
      ok(first.includes(res.ranking[0].name) && first.includes(String(Number(res.ranking[0].score))), 'الأول في الترتيب هو الأعلى درجة');
      const tiles = await page.locator('.grd-stats').innerText();
      ok(tiles.includes(String(Number(res.stats.max))) && tiles.includes(String(Number(res.stats.min))) && tiles.includes(String(Number(res.stats.avg))), `المتوسط ${res.stats.avg} والأعلى ${res.stats.max} والأدنى ${res.stats.min} تطابق الخادم`);
      ok((await page.locator('.grd-dist-row').count()) === 4 && (await page.locator('.grd-dist-n').allInnerTexts()).map(Number).reduce((a, b) => a + b, 0) === res.ranking.length, 'توزيع الدرجات مجموعه = عدد من امتحن');
      ok(res.missing.length === 1 && (await page.locator('aside').innerText()).includes('غائب'), 'قائمة «لم يمتحن / غائب» تعرض الغائب');
      await shot(page, 'results-390.png');
      await page.getByRole('button', { name: /إرسال الدرجات لأولياء الأمور/ }).click();
      await page.waitForSelector('.sheet', { timeout: 8000 });
      ok(true, 'نافذة قائمة الإرسال تفتح للدرجات');
      await shot(page, 'results-send-390.png');
      await page.keyboard.press('Escape');
      await page.waitForSelector('.sheet', { state: 'detached', timeout: 5000 }).catch(() => {});
      await page.evaluate(() => { window.__printed = 0; window.print = () => { window.__printed++; }; });
      await page.getByRole('button', { name: 'طباعة الكشف' }).click();
      ok((await page.evaluate(() => window.__printed)) === 1, 'زر الطباعة يستدعي الطباعة');
      await page.emulateMedia({ media: 'print' });
      const pv = await page.evaluate(() => ({ print: getComputedStyle(document.querySelector('.grd-print')).display, rank: getComputedStyle(document.querySelector('.grd-rank')).display === 'none' || !document.querySelector('.grd-rank').offsetParent, tab: getComputedStyle(document.querySelector('.tabbar')).display }));
      ok(pv.print !== 'none' && pv.rank, 'في الطباعة: يظهر الكشف فقط وتختفي القوائم التفاعلية');
      await page.emulateMedia({ media: 'screen' });
    });

    await section('G. قائمة التقييمات: تعديل وحذف', page, async () => {
      await user.rpc('create_assessment', { p_group_id: gA.id, p_title: 'واجب للحذف', p_kind: 'homework', p_total: 10, p_date: new Date().toISOString().slice(0, 10) });
      await go(page, '/grades', '.grd-item');
      ok((await page.locator('.grd-item').count()) === base + 2, 'القائمة تعرض التقييمين الجديدين');
      const card = page.locator('.grd-item', { hasText: 'اختبار الباب الأول' });
      ok(/اكتمل الرصد/.test(await card.innerText()), 'التقييم المكتمل يُعلَّم «اكتمل الرصد»');
      await shot(page, 'list-390.png');
      // تعديل: رفع الدرجة الكلية إلى 60 وتغيير العنوان
      await card.locator('.grd-more').click();
      await page.getByRole('button', { name: /تعديل العنوان/ }).click();
      await page.waitForSelector('.sheet input[placeholder="50"]');
      ok(await page.locator('.sheet select').count() === 0, 'عند التعديل لا يمكن تغيير المجموعة');
      await page.locator('.sheet input[placeholder="مثال: امتحان الباب الأول"]').fill('اختبار الباب الأول (معدّل)');
      await page.locator('.sheet input[placeholder="50"]').fill('60');
      await footBtn(page, 'حفظ التعديل').click();
      await until(async () => { const a = (await user.rpc('list_assessments', {})).find((x) => x.id === aid); return a && Number(a.total) === 60 && /معدّل/.test(a.title); }, 6000, 'حفظ التعديل');
      ok(true, 'تعديل العنوان والدرجة الكلية محفوظ');
      // محاولة تقليل الدرجة الكلية تحت أعلى درجة مرصودة (50)
      await card.locator('.grd-more').click().catch(async () => { await page.locator('.grd-item', { hasText: 'معدّل' }).locator('.grd-more').click(); });
      await page.getByRole('button', { name: /تعديل العنوان/ }).click();
      await page.locator('.sheet input[placeholder="50"]').fill('40');
      await footBtn(page, 'حفظ التعديل').click();
      await sleep(900);
      const a2 = (await user.rpc('list_assessments', {})).find((x) => x.id === aid);
      ok(Number(a2.total) === 60 && await page.locator('.sheet').count() > 0, 'رفض تقليل الدرجة الكلية تحت أعلى درجة: القيمة لم تتغير والنافذة مفتوحة');
      await footBtn(page, 'إلغاء').click();
      // حذف (المالك)
      await page.locator('.grd-item', { hasText: 'واجب للحذف' }).locator('.grd-more').click();
      await page.getByRole('button', { name: /حذف التقييم/ }).click();
      await page.waitForSelector('.sheet-foot');
      await footBtn(page, 'حذف').click();
      await until(async () => (await page.locator('.grd-item').count()) === base + 1, 6000, 'اختفاء المحذوف');
      const trash = await user.rpc('list_trash', {});
      ok(JSON.stringify(trash).includes('واجب للحذف'), 'التقييم المحذوف في سلة المحذوفات (قابل للاسترجاع)');
    });
  } finally { await M.browser.close(); }

  // ---------- سطح المكتب والوضع الداكن
  const D = await launch({ width: 1280, height: 800, scale: 1 });
  track(D.page); allLogs.push(D.logs);
  D.page.setDefaultTimeout(9000);
  const K = await launch({ width: 390, height: 844, dark: true, scale: 1 });
  track(K.page); allLogs.push(K.logs); K.page.setDefaultTimeout(9000);
  try {
    await section('H. سطح المكتب 1280×800', D.page, async () => {
      await login(D.page, user);
      await go(D.page, `/grades/${aid}`, '.grd-row');
      await D.page.locator('.grd-in').nth(2).click();
      await shot(D.page, 'sheet-1280.png');
      await go(D.page, `/grades/${aid}/results`, '.grd-rank');
      await shot(D.page, 'results-1280.png');
      await go(D.page, '/grades', '.grd-item');
      ok(true, 'لقطات سطح المكتب');
    });
    await section('I. الوضع الداكن', K.page, async () => {
      await login(K.page, user);
      await go(K.page, `/grades/${aid}`, '.grd-row');
      await K.page.locator('.grd-in').nth(3).click();
      await shot(K.page, 'sheet-dark-390.png');
      await go(K.page, `/grades/${aid}/results`, '.grd-rank');
      await shot(K.page, 'results-dark-390.png');
      ok(true, 'لقطات داكنة');
    });
  } finally { await D.browser.close(); await K.browser.close(); }

  const unexpected = bad.filter((b) => !/student_profile |update_assessment 400.*invalid_total/.test(b));
  ok(unexpected.length === 0, `لا استجابات فاشلة غير متوقعة ${unexpected.length ? JSON.stringify(unexpected) : ''}`);
  const logs = allLogs.flat().filter((l) => !/Failed to load resource|ERR_INTERNET_DISCONNECTED/.test(l));
  ok(logs.length === 0, `سجل المتصفح فارغ ${logs.length ? '\n' + logs.slice(0, 10).join('\n') : ''}`);
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
