// سيناريو الإعدادات + معالج الإعداد الأول (مساحة جديدة فارغة). التشغيل: node dev/e2e/settings-flow.cjs
const { seed, launch, login, api, anonKey, BASE } = require('./lib.cjs');
const SH = 'dev/shots/settings/';
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sheet = (p) => p.locator('.sheet').last();
const saveBtn = (p) => p.locator('.sheet-foot').last().getByRole('button', { name: 'حفظ', exact: true });
const go = async (p, hash, sel) => { await p.goto(`${BASE}/index.html#${hash}`); if (sel) await p.waitForSelector(sel, { timeout: 8000 }); };
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64');

(async () => {
  const user = await seed({ demo: false });
  const me0 = await user.rpc('me', {});
  const dow = new Date(me0.today + 'T12:00:00').getDay();
  const { browser, page, logs } = await launch({ width: 390, height: 844 });
  const bad = [];
  try {
    page.on('response', (r) => { if (r.status() >= 400) bad.push((r.url().split('/rpc/')[1] || r.url()).split('?')[0]); });
    await login(page, user);

    // ================= المعالج
    console.log('المعالج');
    await go(page, '/setup', '.wiz-steps');
    ok(await page.locator('.wiz-step.on .l').innerText() === 'السناتر', 'يبدأ من خطوة السناتر');
    await page.getByLabel('اسم السنتر').fill('سنتر النور');
    await page.getByLabel('اسم السنتر').press('Enter');
    await page.waitForSelector('.wiz-card .item-title:has-text("سنتر النور")');
    await page.screenshot({ path: SH + 'wiz1-390.png' });
    await page.getByRole('button', { name: 'التالي' }).click();
    await page.waitForSelector('text=أضف مجموعاتك');

    await page.getByRole('button', { name: 'إضافة مجموعة', exact: true }).click();
    await sheet(page).waitFor();
    await page.getByLabel('اسم المجموعة').fill('الثالث الثانوي — أ');
    await page.getByLabel(/سعر الحصة/).fill('60');
    await page.getByRole('button', { name: 'إضافة موعد' }).click();
    await page.getByRole('button', { name: 'إضافة موعد' }).click();
    const rows = page.locator('.set-sched-row');
    await rows.nth(0).locator('select').selectOption(String(dow));
    await rows.nth(1).locator('select').selectOption(String((dow + 3) % 7));
    await page.screenshot({ path: SH + 'wiz2-group-390.png' });
    await saveBtn(page).click();
    await page.waitForSelector('.wiz-card .item-title:has-text("الثالث الثانوي")');
    ok(true, 'تمت إضافة مجموعة بيومين');
    await page.getByRole('button', { name: 'التالي' }).click();

    await page.waitForSelector('text=جهّز الكروت');
    await page.getByLabel('عدد الكروت').fill('20');
    await page.getByRole('button', { name: 'إنشاء الكروت' }).click();
    await page.waitForSelector('text=تم إنشاء');
    const firstCode = (await page.locator('.callout strong.ltr').first().innerText()).trim();
    ok(/^\d{5}$/.test(firstCode), `كود أول كارت ${firstCode}`);
    await page.screenshot({ path: SH + 'wiz3-cards-390.png' });
    await page.getByRole('button', { name: 'التالي' }).click();

    await page.waitForSelector('text=ادعُ مساعدًا');
    await page.getByRole('button', { name: 'دعوة مساعد' }).click();
    await sheet(page).waitFor();
    await page.getByLabel('اسم المساعد').fill('منى');
    await page.getByRole('button', { name: 'إنشاء كود الدعوة' }).click();
    await page.waitForSelector('.set-code');
    const code = (await page.locator('.set-code').innerText()).trim();
    ok(/^[A-Z0-9]{8}$/.test(code), `كود الدعوة ${code}`);
    await page.screenshot({ path: SH + 'wiz4-invite-390.png' });
    await sheet(page).getByRole('button', { name: 'تم' }).click();
    // المساعد يستعمل الكود
    const aEmail = `a${Date.now()}@test.dev`;
    const anon = await anonKey();
    const su = await api('/auth/v1/signup', { email: aEmail, password: 'secret123' }, null, anon);
    const red = await api('/rest/v1/rpc/redeem_invite', { p_code: code, p_name: 'منى' }, su.access_token, anon);
    ok(red.ok === true, 'redeem_invite بالكود الذي أنشأه المعالج');
    await page.getByRole('button', { name: 'التالي' }).click();
    await page.waitForSelector('text=كل شيء جاهز');
    await page.screenshot({ path: SH + 'wiz5-done-390.png' });
    await page.getByRole('button', { name: 'ابدأ اليوم' }).click();
    await page.waitForFunction(() => location.hash.startsWith('#/today'));
    const today = await user.rpc('get_today', {});
    ok(today.sessions.length >= 1, `حصص اليوم المولّدة من الجدول: ${today.sessions.length}`);

    // طالب مسجّل ليظهر في قوائم الإبلاغ
    const cfg0 = await user.rpc('get_config', {});
    await user.rpc('register_student', { p_center_id: cfg0.centers[0].id, p_group_id: cfg0.groups[0].id, p_name: 'طالب اختبار', p_father_phone: '01012345678', p_code: firstCode });

    // ================= الإعدادات
    console.log('الإعدادات');
    await go(page, '/more/settings', '.page .card .item');
    ok((await page.locator('.page .card .item').count()) === 9, 'قائمة الإعدادات فيها 9 أقسام');
    await page.screenshot({ path: SH + 'home-390.png' });

    // المساحة
    await go(page, '/more/settings/org', '.set-savebar');
    await page.getByLabel('الاسم الظاهر').fill('أ/ سامي — فيزياء');
    await page.getByLabel(/التأخير التلقائي/).fill('١٠');
    await page.getByLabel('رقم التواصل 1').fill('٠١٠١٢٣٤٥٦٧٨');
    await page.locator('input[type=file]').setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: PNG });
    await page.waitForSelector('.set-logo img');
    await page.screenshot({ path: SH + 'org-390.png' });
    await page.locator('.set-savebar').getByRole('button', { name: 'حفظ' }).click();
    await page.waitForSelector('.toast.ok:has-text("تم الحفظ")');
    const me1 = await user.rpc('me', {});
    ok(me1.org.name === 'أ/ سامي — فيزياء' && me1.org.settings.late_minutes === 10 && me1.org.contact_phones[0] === '01012345678' && /^data:image\/png/.test(me1.org.logo_url || ''), 'حفظ بيانات المساحة (اسم، تأخير 10، هاتف لاتيني، شعار)');
    await page.getByLabel(/التأخير التلقائي/).fill('999');
    await page.locator('.set-savebar').getByRole('button', { name: 'حفظ' }).click();
    ok(await page.locator('.field .err').first().isVisible(), 'رفض تأخير خارج المدى برسالة تحت الحقل');

    // السناتر
    await go(page, '/more/settings/centers', '.page .btn.primary');
    await page.getByRole('button', { name: 'إضافة سنتر' }).click();
    await sheet(page).waitFor();
    await page.waitForFunction(() => document.activeElement && document.activeElement.getAttribute('placeholder') === 'مثال: سنتر النور', null, { timeout: 4000 });
    ok(true, 'نافذة السنتر تضع التركيز على حقل الاسم');
    await sheet(page).getByRole('button', { name: 'إلغاء' }).click();
    await page.locator('.sheet').waitFor({ state: 'detached' });
    // سباق التركيز (كان يُدخل رقم الهاتف في خانة الاسم): نضع التركيز على حقل آخر لحظة ظهور النافذة، قبل أول إطار
    // (مراقب التغييرات يعمل قبل تأثيرات ما بعد الرسم)، ثم ننتظر انتهاء التأثير المؤجَّل ونتحقق أن التركيز لم يُسرق
    const race = await page.evaluate(() => new Promise((resolve) => {
      const mo = new MutationObserver(() => {
        const other = document.querySelector('.sheet input[placeholder="اختياري"]');
        if (!other) return;
        mo.disconnect();
        other.focus();
        setTimeout(() => resolve({ kept: document.activeElement === other, active: document.activeElement && (document.activeElement.getAttribute('placeholder') || document.activeElement.tagName) }), 900);
      });
      mo.observe(document.body, { childList: true, subtree: true });
      [...document.querySelectorAll('button')].find((b) => b.textContent.includes('إضافة سنتر')).click();
    }));
    ok(race.kept, `التركيز الذي سبق النافذة إلى حقل آخر لا يُسرق منه (الآن على: ${race.active})`);
    await sheet(page).waitFor();
    await saveBtn(page).click();
    ok(await sheet(page).locator('.err').first().isVisible(), 'سنتر بلا اسم يُرفض');
    await page.getByLabel('اسم السنتر').fill('سنتر الأمل');
    await page.getByLabel(/نسبة السنتر/).fill('١٥');
    await page.getByLabel(/إيجار/).fill('500');
    await saveBtn(page).click();
    await page.waitForSelector('.page .item-title:has-text("سنتر الأمل")');
    let cfg = await user.rpc('get_config', {});
    const amal = cfg.centers.find((c) => c.name === 'سنتر الأمل');
    ok(amal && amal.share_pct === 15 && amal.rent_monthly === 500, 'سنتر بنسبة 15% وإيجار 500');
    await page.screenshot({ path: SH + 'centers-390.png' });
    await page.locator('.page .item', { hasText: 'سنتر الأمل' }).click();
    await sheet(page).getByRole('button', { name: 'حذف' }).click();
    await page.locator('.sheet-foot').last().getByRole('button', { name: 'حذف', exact: true }).click();
    await page.waitForFunction(() => !document.body.innerText.includes('سنتر الأمل'));
    ok(true, 'حذف سنتر فارغ');
    await page.locator('.page .item', { hasText: 'سنتر النور' }).click();
    await sheet(page).getByRole('button', { name: 'حذف' }).click();
    await page.locator('.sheet-foot').last().getByRole('button', { name: 'حذف', exact: true }).click();
    await page.waitForSelector('.toast.bad');
    ok((await page.locator('.toast.bad').first().innerText()).length > 5, 'حذف سنتر فيه مجموعات يظهر رسالة الخادم');
    await page.keyboard.press('Escape'); await page.keyboard.press('Escape');

    // المجموعات
    await go(page, '/more/settings/groups', '.page .item');
    await page.locator('.page .item', { hasText: 'الثالث الثانوي' }).click();
    await sheet(page).waitFor();
    await page.screenshot({ path: SH + 'group-form-390.png' });
    await sheet(page).getByRole('button', { name: 'اشتراك شهري' }).click();
    await saveBtn(page).click();
    ok(await sheet(page).locator('.err').first().isVisible(), 'اشتراك شهري بلا سعر يُرفض');
    await page.getByLabel(/سعر الاشتراك الشهري/).fill('300');
    await saveBtn(page).click();
    await page.waitForSelector('.toast.ok:has-text("تم حفظ المجموعة")');
    cfg = await user.rpc('get_config', {});
    ok(cfg.groups[0].billing_mode === 'monthly' && cfg.groups[0].monthly_price === 300 && cfg.groups[0].schedule.length === 2, 'تعديل المجموعة إلى اشتراك شهري 300 مع بقاء جدولها');
    await page.screenshot({ path: SH + 'groups-390.png' });

    // المساعدون
    await go(page, '/more/settings/staff', '.page .card .item');
    await page.locator('.page .item', { hasText: 'منى' }).click();
    await sheet(page).waitFor();
    await sheet(page).getByLabel('يقدر يحصّل مبالغ من الطلاب').uncheck();
    await saveBtn(page).click();
    await page.waitForSelector('.toast.ok');
    cfg = await user.rpc('get_config', {});
    ok(cfg.staff.find((s) => s.name === 'منى').can_collect === false, 'سحب صلاحية التحصيل من المساعد');
    await page.getByRole('button', { name: 'دعوة مساعد' }).first().click();
    await sheet(page).getByRole('button', { name: 'إنشاء كود الدعوة' }).click();
    await page.waitForSelector('.set-code');
    await sheet(page).getByRole('button', { name: 'تم' }).click();
    await page.waitForSelector('.set-code-sm');
    await page.screenshot({ path: SH + 'staff-390.png' });
    await page.locator('.page .item', { hasText: 'مساعد جديد' }).click();
    await sheet(page).getByRole('button', { name: 'إلغاء الدعوة' }).click();
    await page.locator('.sheet-foot').last().getByRole('button', { name: 'إلغاء الدعوة', exact: true }).click();
    await page.waitForSelector('.toast.ok:has-text("تم إلغاء الدعوة")');
    cfg = await user.rpc('get_config', {});
    ok(cfg.invites.length === 0, 'إلغاء دعوة معلّقة');

    // قوالب الرسائل
    await go(page, '/more/settings/templates', '.page .card .item');
    await page.locator('.page .item').first().click();
    await sheet(page).waitFor();
    await sheet(page).locator('textarea').fill('');
    await sheet(page).locator('.set-var', { hasText: 'اسم الطالب' }).click();
    ok((await sheet(page).locator('textarea').inputValue()) === '{اسم_الطالب}', 'الضغط على متغيّر يدرجه في النص');
    await sheet(page).locator('textarea').press('End');
    await sheet(page).locator('.set-var', { hasText: 'المتبقي' }).click();
    ok((await sheet(page).locator('textarea').inputValue()) === '{اسم_الطالب}{المتبقي}', 'الإدراج عند موضع المؤشر');
    await sheet(page).locator('textarea').fill('{اسم_الطالب} {متغير_غلط}');
    ok((await sheet(page).locator('.set-preview').innerText()).includes('أحمد محمد'), 'المعاينة تستبدل المتغيّر بقيمة تجريبية');
    ok(await sheet(page).locator('.callout.warn').waitFor({ timeout: 2000 }).then(() => true).catch(() => false), 'تنبيه متغيّر غير معروف');
    await page.screenshot({ path: SH + 'template-390.png' });
    await sheet(page).locator('textarea').fill('مرحبا {اسم_الطالب} — {الدرجة} من {الدرجة_الكلية}');
    await saveBtn(page).click();
    await page.waitForSelector('.toast.ok');
    cfg = await user.rpc('get_config', {});
    ok(cfg.templates.some((t) => t.body.startsWith('مرحبا {اسم_الطالب}')), 'حفظ نص القالب');

    // إجازات
    await go(page, '/more/settings/exceptions', '.page .btn.primary');
    await page.getByRole('button', { name: 'إضافة إجازة أو تغيير' }).click();
    await sheet(page).waitFor();
    await sheet(page).getByRole('button', { name: 'إجازة', exact: true }).click();
    await page.screenshot({ path: SH + 'exception-390.png' });
    await saveBtn(page).click();
    await page.waitForSelector('text=إبلاغ أولياء الأمور؟');
    ok(true, 'عرض إبلاغ أولياء الأمور بعد إضافة الإجازة');
    await page.getByRole('button', { name: 'إبلاغ', exact: true }).click();
    await page.waitForSelector('.sheet');
    await page.keyboard.press('Escape');
    cfg = await user.rpc('get_config', {});
    ok(cfg.exceptions.length === 1 && cfg.exceptions[0].kind === 'holiday', 'استثناء إجازة محفوظ');
    await page.waitForSelector('.page .item .item-title:has-text("إجازة")');
    await page.locator('.page .item', { hasText: 'إجازة' }).getByRole('button', { name: 'حذف الاستثناء' }).click();
    await page.locator('.sheet-foot').last().getByRole('button', { name: 'حذف', exact: true }).click();
    await page.waitForSelector('.toast.ok:has-text("تم الحذف")');
    cfg = await user.rpc('get_config', {});
    ok(cfg.exceptions.length === 0, 'حذف الاستثناء');

    // المظهر
    await go(page, '/more/settings/appearance', '.segmented');
    await page.getByRole('button', { name: 'داكن' }).click();
    ok(await page.evaluate(() => document.documentElement.dataset.theme) === 'dark', 'الوضع الداكن');
    await page.screenshot({ path: SH + 'appearance-dark-390.png' });
    await page.getByRole('button', { name: 'تلقائي' }).click();

    // البيانات التجريبية (المساحة فيها بيانات → غير متاحة)
    await go(page, '/more/settings/demo', '.empty');
    ok((await page.locator('.empty').innerText()).includes('التحميل غير متاح'), 'البيانات التجريبية غير متاحة في مساحة فيها بيانات');

    // العام الدراسي
    await go(page, '/more/settings/terms', '.page .btn.primary');
    await page.getByRole('button', { name: 'فتح عام دراسي جديد' }).click();
    await sheet(page).getByRole('button', { name: 'متابعة' }).click();
    await page.getByRole('button', { name: 'فتح العام الجديد' }).click();
    await page.waitForSelector('.toast.ok:has-text("تم فتح العام الجديد")');
    cfg = await user.rpc('get_config', {});
    ok(cfg.terms.length === 2 && cfg.groups.filter((g) => !g.archived_at).length === 1, 'فتح عام جديد ونقل المجموعة');

    // سطح المكتب
    await page.setViewportSize({ width: 1280, height: 800 });
    await go(page, '/more/settings', '.page .card .item');
    await page.screenshot({ path: SH + 'home-1280.png' });
    await go(page, '/more/settings/groups', '.page .item');
    await page.screenshot({ path: SH + 'groups-1280.png' });
    await go(page, '/setup', '.wiz-steps');
    await page.screenshot({ path: SH + 'wiz-1280.png' });
    ok(await page.locator('.wiz-step.on .l').innerText() === 'الكروت', 'المعالج يستأنف من الكروت بعد اكتمال السناتر والمجموعات');

    // المساعد: محجوب عن الإعدادات والمعالج
    console.log('المساعد');
    const b2 = await launch({ width: 390, height: 844 });
    await login(b2.page, { email: aEmail, password: 'secret123' });
    await go(b2.page, '/more/settings', '.empty');
    ok((await b2.page.locator('.empty').innerText()).includes('للمعلم فقط'), 'المساعد يرى «للمعلم فقط» في الإعدادات');
    await b2.page.screenshot({ path: SH + 'assistant-blocked-390.png' });
    await go(b2.page, '/setup');
    await b2.page.waitForFunction(() => location.hash.startsWith('#/today'));
    ok(true, 'المساعد يُحوَّل من /setup إلى اليوم');
    logs.push(...b2.logs);
    await b2.browser.close();
  } catch (e) {
    fails.push('استثناء: ' + e.message.split('\n')[0]);
    console.log('  ✗ استثناء:', e.message.split('\n').slice(0, 4).join(' | '));
    await page.screenshot({ path: SH + 'FAIL.png' }).catch(() => {});
  }
  // أخطاء الخادم المقصودة (حذف سنتر فيه مجموعات) تظهر في الكونسول كـ«Failed to load resource» ولا تُعدّ فشلًا
  const expected = bad.filter((u) => u === 'delete_center');
  for (let i = 0; i < expected.length; i++) { const k = logs.findIndex((l) => /Failed to load resource.*(400|409)/.test(l)); if (k >= 0) logs.splice(k, 1); }
  console.log('استجابات خطأ:', bad.join(', ') || 'لا شيء');
  console.log('الكونسول:', logs.length ? logs : 'فارغ');
  if (logs.length) fails.push('كونسول غير فارغ');
  await browser.close();
  console.log(fails.length ? `فشل: ${fails.length}` : 'كل الفحوص نجحت');
  process.exit(fails.length ? 1 : 0);
})();
