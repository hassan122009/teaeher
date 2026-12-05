// سيناريو شاشات الطلاب: القائمة، التسجيل بالكيبورد، ملف الطالب، سجل الرسائل، مساعد بصلاحيات محدودة، وشاشة كبيرة.
// التشغيل: bash dev/up.sh && node dev/e2e/students-flow.cjs
const { seed, launch, login, api, BASE } = require('./lib.cjs');
const SH = 'dev/shots/students/';
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sheet = (p) => p.locator('.sheet').last();
const footBtn = (p, name) => p.locator('.sheet-foot').last().getByRole('button', { name, exact: true });
const go = async (p, hash, sel) => { await p.goto(`${BASE}/index.html#${hash}`); if (sel) await p.waitForSelector(sel, { timeout: 8000 }); };
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64');
const toAr = (s) => String(s).replace(/\d/g, (d) => '٠١٢٣٤٥٦٧٨٩'[d]);
const digits = (s) => parseInt(String(s || '').replace(/\D/g, ''), 10);
const until = async (fn, ms = 8000) => { const t = Date.now(); for (;;) { try { if (await fn()) return true; } catch { /* أعد المحاولة */ } if (Date.now() - t > ms) throw new Error('until: انتهت المهلة'); await new Promise((r) => setTimeout(r, 100)); } };
let secNo = 0;
async function section(name, page, fn) {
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
  const c1 = cfg.centers.find((c) => c.name === 'سنتر النور');
  const c2 = cfg.centers.find((c) => c.name === 'سنتر المستقبل');
  const g1 = cfg.groups.find((g) => g.name.startsWith('الثالث'));
  const g2 = cfg.groups.find((g) => g.name.startsWith('الثاني'));
  const g3 = cfg.groups.find((g) => g.name.startsWith('الأول'));
  const gen = await user.rpc('generate_cards', { p_start: 70001, p_count: 130 });
  const codes = gen.codes.map(String);
  const F = ['أحمد', 'محمد', 'محمود', 'مصطفى', 'عمر', 'يوسف', 'كريم', 'علي', 'حسن', 'إبراهيم'];
  const L = ['الطحان', 'البدري', 'القاضي', 'النجار', 'الحداد', 'المصري', 'الصاوي', 'عيسى'];
  const bulk = Array.from({ length: 80 }, (_, i) => ({ i, name: `${F[i % 10]} ${L[Math.floor(i / 10)]}`, phone: '010' + String(20000000 + i), code: codes[i] }));
  for (let k = 0; k < 80; k += 10) {
    await Promise.all(bulk.slice(k, k + 10).map((b) => user.rpc('register_student', { p_center_id: c1.id, p_group_id: g1.id, p_name: b.name, p_father_phone: b.phone, p_code: b.code })));
  }
  await user.rpc('void_cards', { p_codes: [codes[125]], p_reason: 'تالف' });
  const found = async (code) => (await user.rpc('search_students', { p_q: code, p_limit: 5 })).find((x) => x.code === code);
  const prof = async (id) => user.rpc('student_profile', { p_student_id: id });
  const victim = { ...bulk[3], id: (await found(bulk[3].code)).id };
  const victim2 = { ...bulk[4], id: (await found(bulk[4].code)).id };
  const owing = (await user.rpc('list_students', { p_order: 'balance', p_owes: true, p_limit: 1 })).rows[0];
  const forbidden = (await user.rpc('list_students', { p_center_id: c2.id, p_limit: 1 })).rows[0];
  const total0 = (await user.rpc('list_students', { p_status: 'active', p_limit: 1 })).total;
  const dupPhone = (await prof(owing.id)).student.student_phone;
  console.log(`بيانات: ${total0} طالب نشط، أكثر مدين: ${owing && owing.name}`);

  const bad = [];
  const track = (p) => p.on('response', (r) => { if (r.status() >= 400) bad.push((r.url().split('/rpc/')[1] || r.url()).split('?')[0]); });
  const O = await launch({ width: 390, height: 844 });
  const page = O.page; track(page);
  const allLogs = [O.logs];
  try {
    await login(page, user);

    // ====================================================== القائمة
    await section('A. قائمة الطلاب', page, async () => {
      await go(page, '/students', '.stu-count');
      const rows = page.locator('.list a.item');
      ok(total0 === 104, `إجمالي النشطين ${total0} (24 تجريبي + 80)`);
      ok((await rows.count()) === 60, 'الصفحة الأولى 60 طالبًا');
      ok(digits(await page.locator('.stu-count .num').first().innerText()) === total0, 'العدد المعروض = الإجمالي');
      await page.screenshot({ path: SH + 'list-390.png' });
      await page.getByRole('button', { name: 'عرض المزيد' }).click();
      await page.waitForFunction((n) => document.querySelectorAll('.list a.item').length === n, total0);
      ok((await page.getByRole('button', { name: 'عرض المزيد' }).count()) === 0, 'عرض المزيد يكمل القائمة ويختفي الزر');

      await page.getByRole('button', { name: 'موقوف', exact: true }).click();
      await page.waitForSelector('text=لا يوجد طلاب بهذه الفلاتر');
      ok(true, 'فلتر الموقوفين فارغ يعرض رسالة واضحة');
      await page.getByRole('button', { name: 'مسح البحث والفلاتر' }).click();
      await page.waitForSelector('.stu-count');
      ok(await page.getByRole('button', { name: 'نشط', exact: true }).evaluate((e) => e.classList.contains('on')), 'مسح الفلاتر يعيد النشطين');

      await page.getByRole('button', { name: 'عليه مبلغ' }).click();
      const owes = await user.rpc('list_students', { p_status: 'active', p_owes: true, p_limit: 1 });
      await page.waitForFunction((n) => { const el = document.querySelector('.stu-count .num'); return el && el.innerText.replace(/\D/g, '') === String(n); }, owes.total);
      ok(owes.total > 0 && owes.total < total0, `عليه مبلغ: ${owes.total} طالبًا`);
      await page.getByLabel('الترتيب').selectOption('balance');
      const exp = await user.rpc('list_students', { p_status: 'active', p_owes: true, p_order: 'balance', p_limit: 3 });
      await page.waitForFunction((n) => (document.querySelector('.list a.item .item-title')?.innerText || '').includes(n), exp.rows[0].name);
      ok(true, 'الترتيب بالأكبر مبلغًا يضع الأكثر مديونية أولًا');
      await page.getByRole('button', { name: 'عليه مبلغ' }).click();
      await page.getByLabel('الترتيب').selectOption('name');
      await page.getByLabel('المجموعة', { exact: true }).selectOption(g2.id);
      const inG2 = await user.rpc('list_students', { p_status: 'active', p_group_id: g2.id, p_limit: 1 });
      await page.waitForFunction((n) => { const el = document.querySelector('.stu-count .num'); return el && el.innerText.replace(/\D/g, '') === String(n); }, inG2.total);
      ok(true, `فلتر المجموعة: ${inG2.total} طلاب`);
      await page.reload(); await page.waitForSelector('.stu-count');
      ok((await page.getByLabel('المجموعة', { exact: true }).inputValue()) === g2.id, 'الفلاتر تُحفظ بعد إعادة التحميل');
      await page.evaluate(() => localStorage.removeItem('tp-stu-filters'));
      await page.reload(); await page.waitForSelector('.stu-count');
      await page.waitForFunction((n) => document.querySelectorAll('.list a.item').length === 60 && n > 0, total0);

      const box = page.getByLabel('بحث في الطلاب');
      await box.fill('يوسف');
      await page.waitForSelector('.stu-filters', { state: 'detached' });
      await page.waitForFunction(() => { const t = [...document.querySelectorAll('.list a.item .item-title')].map((e) => e.innerText); return t.length > 0 && t.every((x) => x.includes('يوسف')); });
      ok(true, 'البحث بالاسم يعرض المطابقين فقط ويخفي الفلاتر');
      await box.fill(bulk[5].phone);
      await page.waitForFunction((n) => { const t = [...document.querySelectorAll('.list a.item .item-title')].map((e) => e.innerText); return t.length === 1 && t[0].includes(n); }, bulk[5].name);
      ok(true, 'البحث برقم هاتف ولي الأمر');
      await box.fill(bulk[7].code);
      await page.waitForFunction((n) => { const t = [...document.querySelectorAll('.list a.item .item-title')].map((e) => e.innerText); return t.length === 1 && t[0].includes(n); }, bulk[7].name);
      ok(true, 'البحث بالكود');
      await box.fill('ءءءءء');
      await page.waitForSelector('text=لا توجد نتائج');
      ok(true, 'بحث بلا نتائج يعرض رسالة وزر مسح');
      await box.fill('');
      await page.waitForSelector('.stu-filters');

      await page.getByRole('button', { name: 'مراسلة هذه القائمة' }).click();
      await sheet(page).waitFor();
      await page.waitForFunction(() => (document.querySelector('.sheet')?.innerText || '').length > 60);
      ok((await sheet(page).locator('select').count()) >= 1, 'نافذة مراسلة القائمة تسمح باختيار نوع الرسالة');
      await page.screenshot({ path: SH + 'bulk-390.png' });
      await page.keyboard.press('Escape');
    });

    // ====================================================== التسجيل
    await section('B. تسجيل طالب بالكيبورد', page, async () => {
      await go(page, '/students/new', '.reg-strip');
      await page.locator('.reg-strip select').nth(0).selectOption(c1.id);
      await page.locator('.reg-strip select').nth(1).selectOption(g1.id);
      await page.locator('.reg-strip').getByRole('button', { name: 'تم', exact: true }).click();
      const nameFocused = () => page.waitForFunction(() => /اسم الطالب/.test(document.activeElement?.closest('label')?.innerText || ''));
      await nameFocused();
      ok(true, 'المؤشر على اسم الطالب بعد اختيار السنتر والمجموعة');
      const typeRow = async ({ name, sp = '', fp = '', mp = '', code }) => {
        await page.keyboard.type(name); await page.keyboard.press('Enter');
        if (sp) await page.keyboard.type(sp); await page.keyboard.press('Enter');
        if (fp) await page.keyboard.type(fp); await page.keyboard.press('Enter');
        if (mp) await page.keyboard.type(mp); await page.keyboard.press('Enter');
        await page.keyboard.type(code); await page.keyboard.press('Enter');
        await page.waitForSelector(`.toast.ok:has-text("${name}")`);
        await nameFocused();
      };
      await typeRow({ name: 'هاجر السيد', fp: '01066666666', code: codes[100] });
      ok(true, 'طالب 1 بالكيبورد فقط (Enter بين الحقول) ثم يعود المؤشر للاسم');
      const s1 = await found(codes[100]);
      ok(s1 && s1.name === 'هاجر السيد', 'الطالب 1 محفوظ بكوده');
      await page.screenshot({ path: SH + 'reg-after1-390.png' });
      await typeRow({ name: 'سلمى حسن', fp: toAr('01033333333'), code: toAr(codes[101]) });
      const s2 = await found(codes[101]);
      const p2 = s2 && (await prof(s2.id)).student;
      ok(p2 && p2.father_phone === '01033333333', 'الأرقام العربية تتحول إلى لاتينية في الهاتف والكود');
      await typeRow({ name: 'ندى عادل', mp: '01155555555', code: codes[102] });
      const s3 = await found(codes[102]);
      const p3 = s3 && (await prof(s3.id)).student;
      ok(p3 && p3.primary_guardian === 'mother', 'الأم فقط → ولي الأمر الافتراضي الأم');
      ok((await page.locator('.reg-grid .list .item').count()) === 3, 'قائمة «آخر المسجَّلين» فيها 3');

      // حالات الكارت
      await page.getByLabel('اسم الطالب').fill('اختبار كارت');
      const code = page.getByLabel('الكود المطبوع على الكارت');
      const save = page.locator('form').getByRole('button', { name: 'حفظ', exact: true });
      for (const [c, label] of [[codes[0], 'كارت مستخدم'], ['99999', 'كارت غير موجود'], [codes[125], 'كارت ملغى']]) {
        await code.fill(c);
        const r = await user.rpc('check_card', { p_code: c });
        await page.waitForFunction((m) => (document.querySelector('.stu-cardst.bad')?.innerText || '').includes(m), r.message);
        ok((await save.isDisabled()), `${label}: رسالة الخادم ويتعطل الحفظ`);
      }
      await code.fill(codes[0]);
      await page.waitForFunction(() => (document.querySelector('.stu-cardst.bad')?.innerText || '').includes('عرض الملف'));
      ok(true, 'الكارت المستخدم يعرض رابط ملف صاحبه');
      await code.fill(codes[106]);
      await page.waitForFunction(() => (document.querySelector('.stu-cardst.ok')?.innerText || '').includes('الكارت جاهز للتسجيل'));
      ok(!(await save.isDisabled()), 'كارت جديد: جاهز للتسجيل ويتفعّل الحفظ');
      await page.screenshot({ path: SH + 'reg-card-390.png' });

      // التحقق من الحقول
      await save.click();
      await page.waitForFunction(() => (document.querySelector('.field .err')?.innerText || '').includes('رقم هاتف واحدًا'));
      ok(true, 'بلا أي هاتف: رسالة تحت الحقل');
      await page.getByLabel('رقم الأب').fill('123');
      await save.click();
      await page.waitForFunction(() => (document.querySelector('.field .err')?.innerText || '').includes('غير صحيح'));
      ok(true, 'رقم قصير: رسالة «غير صحيح»');
      await page.getByLabel('رقم الأب').fill('01044444444');
      // تنبيه رقم مكرر + صورة + استثناء مجاني
      await page.getByLabel('رقم الطالب').fill(dupPhone);
      await page.getByLabel('رقم الطالب').press('Tab');
      await page.waitForFunction((n) => (document.querySelector('.callout.warn')?.innerText || '').includes(n), owing.name);
      ok(true, 'رقم الطالب المكرر يعرض تنبيهًا باسم صاحبه');
      await page.locator('input[type=file]').setInputFiles({ name: 'p.png', mimeType: 'image/png', buffer: PNG });
      await page.waitForSelector('.stu-photo .avatar img');
      ok(true, 'رفع صورة الطالب يعرض المعاينة');
      const openEx = async () => { if (!(await page.locator('.reg-ex').evaluate((e) => e.open))) await page.locator('.reg-ex summary').click(); };
      await openEx();
      await page.locator('.reg-ex').getByRole('button', { name: 'مجاني', exact: true }).click();
      await page.screenshot({ path: SH + 'reg-full-390.png', fullPage: true });
      await save.click();
      await page.waitForSelector('.toast.ok:has-text("اختبار كارت")');
      const s4 = await found(codes[106]);
      const pr4 = s4 && (await prof(s4.id));
      ok(pr4 && pr4.enrollments[0].is_free === true, 'الاستثناء «مجاني» محفوظ في التسجيل');
      ok(pr4 && !!pr4.student.photo_url, 'مسار الصورة محفوظ في ملف الطالب');
      ok((await page.locator('.reg-grid .list .item').first().innerText()).includes('مسجَّل لطالب آخر'), 'تحذير الرقم المكرر يظهر في قائمة آخر المسجَّلين');

      // سعر خاص
      await nameFocused();
      await page.getByLabel('اسم الطالب').fill('رنا مجدي');
      await page.getByLabel('رقم الأب').fill('01077777777');
      await code.fill(codes[105]);
      await openEx();
      await page.locator('.reg-ex').getByRole('button', { name: 'سعر خاص', exact: true }).click();
      await save.click();
      await page.waitForSelector('.field .err:has-text("السعر الخاص")');
      ok(true, 'سعر خاص بلا قيمة يُرفض');
      await page.getByLabel(/السعر الخاص/).fill('45');
      await save.click();
      await page.waitForSelector('.toast.ok:has-text("رنا مجدي")');
      const s5 = await found(codes[105]);
      ok(s5 && (await prof(s5.id)).enrollments[0].special_price === 45, 'السعر الخاص 45 محفوظ');

      // رسالة الترحيب من القائمة
      await page.getByRole('button', { name: 'رسالة الترحيب' }).first().click();
      await sheet(page).waitFor();
      await page.waitForFunction(() => (document.querySelector('.sheet')?.innerText || '').includes('رنا مجدي'));
      ok(true, 'زر رسالة الترحيب يفتح الطابور باسم الطالب');
      await page.keyboard.press('Escape');

      // بلا اتصال
      await nameFocused();
      await page.getByLabel('اسم الطالب').fill('تجربة');
      await code.fill(codes[107]);
      await page.waitForFunction(() => (document.querySelector('.stu-cardst.ok')?.innerText || '').includes('جاهز'));
      ok(!(await save.isDisabled()), 'الحفظ متاح مع الاتصال');
      await O.context.setOffline(true);
      await page.waitForSelector('.callout.warn:has-text("يحتاج اتصالًا")');
      ok(await save.isDisabled(), 'بلا اتصال: تنبيه ويتعطل الحفظ');
      await O.context.setOffline(false);
      await page.waitForSelector('.callout.warn:has-text("يحتاج اتصالًا")', { state: 'detached' });
      ok(!(await save.isDisabled()), 'عودة الاتصال تعيد تفعيل الحفظ');

      await go(page, '/students');
      await go(page, `/students/new?group=${g2.id}`, '.reg-strip');
      ok((await page.locator('.reg-strip').innerText()).includes('الثاني الثانوي'), 'رابط ?group= يحدد المجموعة مسبقًا');
    });

    // ====================================================== ملف الطالب
    await section('C. ملف الطالب (طالب بحركات)', page, async () => {
      const before = await prof(owing.id);
      await go(page, `/students/${owing.id}`, '.prf-head');
      ok((await page.locator('h1.h2').last().innerText()) === owing.name, 'اسم الطالب في الرأس');
      ok((await page.locator('.prf-phone').count()) === ['student_phone', 'father_phone', 'mother_phone'].filter((k) => before.student[k]).length, 'عدد الهواتف المعروضة');
      await page.screenshot({ path: SH + 'profile-390.png' });
      await page.getByRole('tab', { name: 'الواجب' }).click();
      await page.waitForSelector('.prf-stats .l:has-text("مش معمول")');
      await page.getByRole('tab', { name: 'الدرجات' }).click();
      await page.waitForSelector('.empty, .card .list .item');
      await page.getByRole('tab', { name: 'الحساب' }).click();
      await page.waitForSelector('.prf-stats .l:has-text("إجمالي المدفوع")');
      ok((await page.locator('.card .list .item').count()) > 0, 'تبويب الحساب يعرض حركات');
      await page.screenshot({ path: SH + 'profile-account-390.png' });
      await page.getByRole('tab', { name: 'الحضور' }).click();
      await page.waitForSelector('.prf-stats .l:has-text("نسبة الحضور")');
      ok((await page.locator('.card .list .item').count()) > 0, 'تبويب الحضور يعرض الحصص');

      // الصورة
      await page.locator('.prf-photo').click();
      await sheet(page).waitFor();
      await sheet(page).locator('input[type=file]').setInputFiles({ name: 'p.png', mimeType: 'image/png', buffer: PNG });
      await page.waitForSelector('.toast.ok:has-text("تم الحفظ")');
      await page.waitForSelector('.sheet', { state: 'detached' });
      ok(!!(await prof(owing.id)).student.photo_url, 'تغيير الصورة من الملف يحفظ المسار');

      // مستحق إضافي
      await page.getByRole('tab', { name: 'الحساب' }).click();
      const b0 = Number((await prof(owing.id)).balance.balance);
      await page.getByRole('button', { name: 'إضافة مستحق', exact: true }).click();
      await sheet(page).waitFor();
      await footBtn(page, 'حفظ').click();
      ok(await sheet(page).locator('.err').first().isVisible(), 'مستحق بلا بيان أو مبلغ يُرفض');
      await sheet(page).getByLabel('البيان').fill('ملزمة الفصل الأول');
      await sheet(page).getByLabel(/المبلغ/).fill('30');
      await footBtn(page, 'حفظ').click();
      await page.waitForSelector('.toast.ok:has-text("تم الحفظ")');
      await page.waitForSelector('.card .list .item:has-text("ملزمة الفصل الأول")');
      ok(Number((await prof(owing.id)).balance.balance) === b0 + 30, 'الرصيد زاد 30 وظهرت الحركة');

      // تحصيل
      const b1 = b0 + 30;
      await page.locator('.prf-actions').getByRole('button', { name: 'تحصيل', exact: true }).click();
      await sheet(page).waitFor();
      await sheet(page).getByLabel('المبلغ المحصَّل').fill('10');
      await sheet(page).getByRole('button', { name: /^تحصيل 10/ }).click();
      await sheet(page).locator('text=إيصال رقم').waitFor();
      await page.screenshot({ path: SH + 'collect-390.png' });
      await sheet(page).getByRole('button', { name: 'تم', exact: true }).click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      await page.waitForFunction(() => document.querySelector('.prf-head'));
      ok(Number((await prof(owing.id)).balance.balance) === b1 - 10, 'التحصيل خفض الرصيد 10');

      await go(page, '/students');
      await go(page, `/students/${owing.id}?tab=account`, '.prf-head');
      ok((await page.locator('[role=tab].on').innerText()) === 'الحساب', 'الرابط ?tab=account يفتح تبويب الحساب');
    });

    await section('D. ملف طالب جديد: تعديل، كارت، مجموعات، حالة', page, async () => {
      await go(page, `/students/${victim.id}`, '.prf-head');
      for (const t of ['الواجب', 'الدرجات', 'الحساب', 'الحضور']) { await page.getByRole('tab', { name: t }).click(); await page.waitForSelector('.empty'); }
      ok(true, 'حالات «لا يوجد بعد» في التبويبات الأربعة لطالب بلا حركات');
      const menu = async (item) => { await page.getByRole('button', { name: 'المزيد من الإجراءات' }).click(); await page.getByRole('button', { name: item, exact: true }).click(); };

      // تعديل
      await menu('تعديل البيانات');
      await sheet(page).getByLabel('اسم الطالب').fill('اسم معدَّل');
      await sheet(page).getByLabel('ملاحظات').fill('ملاحظة اختبار');
      await footBtn(page, 'حفظ').click();
      await page.waitForSelector('.prf-notes:has-text("ملاحظة اختبار")');
      ok((await page.locator('h1.h2').last().innerText()) === 'اسم معدَّل', 'تعديل الاسم والملاحظات يظهر فورًا');
      await menu('تعديل البيانات');
      await sheet(page).getByLabel('رقم الأم').fill('12');
      await footBtn(page, 'حفظ').click();
      ok(await sheet(page).locator('.err').first().isVisible(), 'تعديل برقم خاطئ يُرفض بلا إغلاق');
      await footBtn(page, 'إلغاء').click();

      // استبدال الكارت
      await menu('استبدال الكارت');
      await sheet(page).getByLabel('الكارت الجديد').fill(codes[110]);
      await page.waitForFunction(() => (document.querySelector('.sheet .stu-cardst.ok')?.innerText || '').includes('جاهز'));
      await footBtn(page, 'استبدال الكارت').click();
      await footBtn(page, 'استبدال').click();
      await page.waitForSelector('.toast.ok:has-text("تم استبدال الكارت")');
      await page.waitForFunction((c) => (document.querySelector('.prf-id .num')?.innerText || '').includes(c), codes[110]);
      ok((await user.rpc('check_card', { p_code: victim.code })).state === 'void', 'الكارت القديم ملغى والجديد ظاهر في الملف');

      // مجموعات: إضافة وتعديل سعر ونقل وإنهاء
      const grp = page.locator('section.stack-sm').filter({ hasText: 'المجموعات' }).first();
      await grp.getByRole('button', { name: 'إضافة' }).click();
      await sheet(page).locator('select').selectOption(g2.id);
      await footBtn(page, 'حفظ').click();
      await page.waitForSelector('.toast.ok:has-text("تم الحفظ")');
      await until(async () => (await grp.locator('.item').count()) === 2);
      ok(true, 'الطالب في مجموعتين');
      await grp.locator('.item', { hasText: g2.name }).click();
      await sheet(page).getByRole('button', { name: 'سعر خاص', exact: true }).click();
      await sheet(page).getByLabel(/السعر الخاص/).fill('250');
      await footBtn(page, 'حفظ').click();
      await page.waitForSelector('.item:has-text("سعر خاص")');
      ok(true, 'سعر خاص للتسجيل يظهر شارةً في صف المجموعة');
      await grp.locator('.item', { hasText: g2.name }).click();
      await sheet(page).locator('select').selectOption(g3.id);
      await sheet(page).getByRole('button', { name: 'نقل الطالب' }).click();
      await footBtn(page, 'نقل').click();
      await page.waitForSelector('.toast.ok:has-text("تم النقل")');
      await until(async () => (await grp.locator('.item', { hasText: g3.name }).count()) === 1);
      ok(true, 'نقل الطالب من مجموعة إلى أخرى');
      await grp.locator('.item', { hasText: g3.name }).click();
      await sheet(page).getByRole('button', { name: 'إنهاء التسجيل' }).click();
      await footBtn(page, 'إنهاء التسجيل').click();
      await page.waitForSelector('.toast.ok:has-text("تم إنهاء التسجيل")');
      await until(async () => (await grp.locator('.item').count()) === 1);
      ok(true, 'إنهاء تسجيل مجموعة');

      // الحالة
      await menu('إيقاف مؤقت');
      await footBtn(page, 'إيقاف').click();
      await page.waitForSelector('.prf-id .badge:has-text("موقوف")');
      ok(true, 'إيقاف الطالب مؤقتًا');
      await menu('تفعيل الطالب');
      await footBtn(page, 'تفعيل').click();
      await page.waitForSelector('.prf-id .badge:has-text("موقوف")', { state: 'detached' });
      ok(true, 'تفعيل الطالب');
      await menu('تسجيل انسحاب');
      await footBtn(page, 'تسجيل الانسحاب').click();
      await page.waitForSelector('.prf-id .badge:has-text("منسحب")');
      ok((await prof(victim.id)).student.status === 'withdrawn', 'انسحاب الطالب محفوظ');
      await page.screenshot({ path: SH + 'profile-withdrawn-390.png' });

      // حذف
      await go(page, `/students/${victim2.id}`, '.prf-head');
      await menu('حذف الطالب');
      await footBtn(page, 'حذف').click();
      await page.waitForFunction(() => location.hash.startsWith('#/students') && !/students\/[0-9a-f-]{20,}/.test(location.hash));
      ok((await user.rpc('search_students', { p_q: victim2.code, p_limit: 5 })).length === 0, 'الطالب المحذوف يختفي من البحث');
    });

    // ====================================================== سجل الرسائل
    await section('E. سجل الرسائل', page, async () => {
      for (const [k, body] of [['absent', 'غاب اليوم عن الحصة'], ['grade', 'درجة الامتحان ٨ من ١٠'], ['custom', 'رسالة مخصصة للاختبار']]) {
        await user.rpc('log_message', { p_student_id: owing.id, p_kind: k, p_ref: null, p_to: '01012345678', p_body: body });
      }
      await go(page, '/more/messages', '.msg-item');
      ok((await page.locator('.msg-item').count()) >= 3, 'السجل يعرض الرسائل المسجَّلة');
      await page.screenshot({ path: SH + 'messages-390.png' });
      await page.getByRole('button', { name: 'غياب', exact: true }).click();
      await page.waitForFunction(() => document.querySelectorAll('.msg-item').length === 1);
      ok(true, 'فلتر نوع الرسالة');
      const body = page.locator('.msg-body').first();
      await body.click();
      ok((await body.getAttribute('aria-expanded')) === 'true', 'الضغط على النص يوسّعه');
      await go(page, `/more/messages?student=${owing.id}`, '.msg-item');
      ok((await page.locator('.page-head .small').innerText()).includes(owing.name), 'فلتر الطالب يعرض اسمه');
      ok((await page.getByRole('link', { name: 'كل الرسائل' }).count()) === 1, 'رابط «كل الرسائل» ظاهر');
      await go(page, `/students/${owing.id}`, '.prf-head');
      ok((await page.locator('section:has-text("آخر الرسائل") .item').count()) >= 3, 'آخر الرسائل في ملف الطالب');
    });
  } finally { await O.browser.close(); }

  // ====================================================== مساعد بصلاحيات محدودة
  const A = await launch({ width: 390, height: 844 });
  track(A.page); allLogs.push(A.logs);
  try {
    await section('F. مساعد بصلاحية سنتر واحد دون تحصيل', A.page, async () => {
      const inv = await user.rpc('create_invite', { p_name: 'منى', p_centers: [c1.id], p_can_collect: false });
      const aEmail = `a${Date.now()}@test.dev`;
      const su = await api('/auth/v1/signup', { email: aEmail, password: 'secret123' }, null, user.anon);
      const red = await api('/rest/v1/rpc/redeem_invite', { p_code: inv.code, p_name: 'منى' }, su.access_token, user.anon);
      ok(red.ok === true, 'المساعد استخدم كود الدعوة');
      const asst = { email: aEmail, password: 'secret123', rpc: (fn, args) => api('/rest/v1/rpc/' + fn, args || {}, su.access_token, user.anon) };
      await login(A.page, asst);
      await go(A.page, '/students', '.stu-count');
      const ownTotal = (await asst.rpc('list_students', { p_status: 'active', p_limit: 1 })).total;
      ok(digits(await A.page.locator('.stu-count .num').first().innerText()) === ownTotal && ownTotal < (await user.rpc('list_students', { p_status: 'active', p_limit: 1 })).total, `المساعد يرى ${ownTotal} طالبًا (سنتره فقط)`);
      await go(A.page, `/students/${bulk[0].id || (await found(bulk[0].code)).id}`, '.prf-head');
      ok((await A.page.locator('.prf-actions').getByRole('button', { name: 'تحصيل' }).count()) === 0, 'لا زر تحصيل بدون الصلاحية');
      const grp = A.page.locator('section.stack-sm').filter({ hasText: 'المجموعات' }).first();
      ok((await grp.getByRole('button', { name: 'إضافة' }).count()) === 0 && (await grp.locator('button.item').count()) === 0, 'المجموعات للقراءة فقط (لا إضافة ولا تعديل)');
      await A.page.getByRole('button', { name: 'المزيد من الإجراءات' }).click();
      await sheet(A.page).waitFor();
      const labels = await sheet(A.page).locator('.item-title').allInnerTexts();
      ok(labels.includes('تعديل البيانات') && labels.includes('استبدال الكارت'), 'قائمة الإجراءات: تعديل واستبدال متاحان');
      ok(!labels.some((l) => /حذف|إيقاف|انسحاب|إضافة/.test(l)), `لا إجراءات المالك للمساعد (${labels.join('، ')})`);
      await A.page.screenshot({ path: SH + 'assistant-menu-390.png' });
      await A.page.keyboard.press('Escape');
      await go(A.page, `/students/${forbidden.id}`, '.empty');
      ok((await A.page.locator('.empty .t').innerText()).includes('تعذّر التحميل'), 'طالب من سنتر آخر: رسالة خطأ بدل البيانات');
      await go(A.page, '/students', '.stu-count');
      await go(A.page, '/students/new', '.reg-strip');
      ok((await A.page.locator('.reg-ex').count()) === 0, 'استثناء السعر غير ظاهر للمساعد');
      ok((await A.page.locator('.reg-strip select').count()) === 1, 'سنتر واحد: لا يظهر اختيار السنتر');
    });
  } finally { await A.browser.close(); }

  // ====================================================== شاشة كبيرة
  const D = await launch({ width: 1280, height: 820, scale: 1 });
  track(D.page); allLogs.push(D.logs);
  try {
    await section('G. شاشة 1280', D.page, async () => {
      await login(D.page, user);
      await go(D.page, '/students', '.stu-count');
      await D.page.screenshot({ path: SH + 'list-1280.png' });
      await go(D.page, '/students/new', '.reg-strip');
      await D.page.locator('.reg-strip select').nth(0).selectOption(c1.id);
      await D.page.locator('.reg-strip select').nth(1).selectOption(g1.id);
      await D.page.locator('.reg-strip').getByRole('button', { name: 'تم', exact: true }).click();
      await D.page.getByLabel('اسم الطالب').fill('سامح فتحي');
      await D.page.getByLabel('الكود المطبوع على الكارت').fill(codes[108]);
      await D.page.waitForSelector('.stu-cardst.ok');
      await D.page.screenshot({ path: SH + 'reg-1280.png' });
      await go(D.page, `/students/${owing.id}`, '.prf-head');
      await D.page.screenshot({ path: SH + 'profile-1280.png' });
      ok(true, 'لقطات الشاشة الكبيرة');
    });
  } finally { await D.browser.close(); }

  // ====================================================== الخلاصة
  const expectedBad = new Set(['student_profile', 'analytics_student']);
  const unexpected = bad.filter((b) => !expectedBad.has(b));
  ok(unexpected.length === 0, `لا استجابات فاشلة غير متوقعة ${unexpected.length ? JSON.stringify(unexpected) : ''}`);
  const logs = allLogs.flat().filter((l) => !/Failed to load resource|ERR_INTERNET_DISCONNECTED/.test(l));
  ok(logs.length === 0, `سجل المتصفح فارغ ${logs.length ? '\n' + logs.slice(0, 8).join('\n') : ''}`);
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
