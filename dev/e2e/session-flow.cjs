// سيناريو شاشتي «اليوم» و«وضع الحصة»: كل نتائج المسح، الواجب، التحصيل، التراجع، الإغلاق، بلا إنترنت، جهازان، كاميرا، ومساعد.
// التشغيل: bash dev/up.sh && node dev/e2e/session-flow.cjs
const fs = require('fs');
const { seed, launch, login, api, BASE } = require('./lib.cjs');
const SH = 'dev/shots/session/';
fs.mkdirSync(SH, { recursive: true });
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sheet = (p) => p.locator('.sheet').last();
const footBtn = (p, name) => p.locator('.sheet-foot').last().getByRole('button', { name, exact: true });
const go = async (p, hash, sel) => { await p.goto(`${BASE}/index.html#${hash}`); if (sel) await p.waitForSelector(sel, { timeout: 10000 }); };
const digits = (s) => parseInt(String(s || '').replace(/\D/g, ''), 10);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, ms = 9000) => { const t = Date.now(); for (;;) { try { if (await fn()) return true; } catch { /* أعد المحاولة */ } if (Date.now() - t > ms) throw new Error('until: انتهت المهلة'); await sleep(120); } };
const plus = (iso, n) => { const d = new Date(iso + 'T12:00:00Z'); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const today = new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Cairo' }).format(new Date());
let secNo = 0;
const ONLY = (process.env.ONLY || '').split('').filter(Boolean);
async function section(name, page, fn) {
  if (ONLY.length && !ONLY.includes(name[0])) return;
  console.log(name);
  try { await fn(); } catch (e) {
    fails.push(`${name}: ${String(e.message).split('\n')[0]}`);
    console.log('  ✗ استثناء:', String(e.message).split('\n').slice(0, 3).join(' | '));
    try { await page.screenshot({ path: `${SH}ERR-${++secNo}.png` }); } catch { /* تجاهل */ }
  }
}

// ---------- مساعدات شاشة الحصة
const inp = (p) => p.locator('.ses-input');
const scan = async (p, v) => { await inp(p).fill(String(v)); await inp(p).press('Enter'); };
const waitBand = (p, level, re) => p.waitForFunction(([lv, src]) => {
  const t = document.querySelector('.ses-ticket'); if (!t) return false;
  if (lv && !t.classList.contains(lv)) return false;
  const b = t.querySelector('.ses-band-t');
  return !src || new RegExp(src).test(b ? b.innerText : '');
}, [level, re ? re.source : ''], { timeout: 9000 });
const tName = (p) => p.locator('.ses-ticket .ses-name').innerText();
const shot = async (p, f) => { await sleep(280); await p.screenshot({ path: SH + f }); };
const hereN = async (p) => digits(await p.locator('.ses-count b').innerText());

(async () => {
  // ====================================================== بيانات
  const user = await seed({ demo: true });
  const cfg = await user.rpc('get_config', {});
  const cN = cfg.centers.find((c) => c.name === 'سنتر النور');
  const gA = cfg.groups.find((g) => g.name.startsWith('الثالث'));
  const gB = cfg.groups.find((g) => g.name.startsWith('الثاني'));
  const gC = cfg.groups.find((g) => g.name.startsWith('الأول'));
  await user.rpc('ensure_sessions', { p_date: today });
  let ts = (await user.rpc('get_today', { p_date: today })).sessions;
  for (const [g, st, en] of [[gA, '16:00', '18:00'], [gB, '18:30', '20:30'], [gC, '17:00', '19:00']]) {
    if (!ts.find((s) => s.group_id === g.id)) await user.rpc('add_exception', { p: { kind: 'extra', date: today, group_id: g.id, start_time: st, end_time: en } });
  }
  ts = (await user.rpc('get_today', { p_date: today })).sessions;
  const sA = ts.find((s) => s.group_id === gA.id);
  const sC = ts.find((s) => s.group_id === gC.id);
  const roster = async (sid) => user.rpc('session_roster', { p_session_id: sid || sA.id });
  const rowOf = async (code, sid) => (await roster(sid)).rows.find((r) => String(r.code) === String(code));
  const r0 = await roster();
  console.log('counts', JSON.stringify(r0.counts));
  // الأكثر مديونية أولًا (W1 للتحصيل، W2 للمساعد)، والباقي بأي ترتيب
  const byDebt = [...r0.rows].sort((a, b) => Number(b.balance) - Number(a.balance));
  const [W1, W2, ...rest] = byDebt;
  const [P1, P2, P3, P4, W3, W4] = rest;
  const gen = await user.rpc('generate_cards', { p_start: 80001, p_count: 20 });
  const codes = gen.codes.map(String);
  const mk = async (name, i, code, group) => { const r = await user.rpc('register_student', { p_center_id: cN.id, p_group_id: (group || gA).id, p_name: name, p_father_phone: `01012345${String(600 + i)}`, p_code: code }); return { id: r.student_id, name, code }; };
  const E = [];
  for (const [i, n] of ['عمرو فاروق الشناوي', 'هدى سامي عبد الغني', 'بلال رضا السيد', 'دينا وائل الجمال'].entries()) E.push(await mk(n, i, codes[i]));
  const V = await mk('ملك أسامة البحيري', 7, codes[6]);
  await user.rpc('replace_card', { p_student_id: V.id, p_new_code: codes[7] });
  await user.rpc('set_student_status', { p_student_id: P4.student_id, p_status: 'paused' });
  const G = (await roster(sC.id)).rows.find((r) => r.enrolled);
  const NEWCODE = codes[4];
  console.log(`بيانات: ${r0.rows.length} طالب في الحصة، حصص اليوم ${ts.length}`);

  const bad = [];
  const track = (p) => p.on('response', async (r) => { if (r.status() >= 400) { let b = ''; try { b = (await r.text()).slice(0, 140); } catch { /* تجاهل */ } bad.push(`${(r.url().split('/rpc/')[1] || r.url()).split('?')[0]} ${r.status()} ${b}`); } });
  const allLogs = [];
  const camOff = (ctx) => ctx.addInitScript(() => { try { localStorage.setItem('tp-cam', 'off'); } catch (e) { /* تجاهل */ } });

  // ====================================================== الهاتف (390)
  const O = await launch({ width: 390, height: 844 });
  await camOff(O.context);
  const page = O.page; track(page); allLogs.push(O.logs);
  page.setDefaultTimeout(9000);
  try {
    await login(page, user);

    // ---------------------------------------------------- اليوم
    await section('A. اليوم', page, async () => {
      await go(page, '/today', '.tdy-card');
      ok((await page.locator('.tdy-card').count()) === ts.length, `بطاقات الحصص = ${ts.length}`);
      ok(digits(await page.locator('.tdy-sum .v').first().innerText()) === ts.length, 'عدّاد الحصص في الشريط');
      ok((await page.locator('.tdy-sum .l', { hasText: 'المحصَّل' }).count()) === 1, 'المالك يرى المحصَّل');
      await shot(page, 'today-390.png');

      // اختيار الحصة الحالية (وحدة)
      const pc = await page.evaluate(async () => {
        const m = await import('/js/views/today.js');
        const S = [{ id: 'a', status: 'open', start_time: '16:00', end_time: '18:00', present: 0 }, { id: 'b', status: 'open', start_time: '17:00', end_time: '19:00', present: 3 }, { id: 'c', status: 'cancelled', start_time: '16:00', end_time: '18:00', present: 0 }];
        return { both: m.pickCurrent(S, true, 1030), first: m.pickCurrent(S, true, 990), far: m.pickCurrent(S, true, 840), soon: m.pickCurrent(S, true, 910), late: m.pickCurrent(S, true, 1160), notToday: m.pickCurrent(S, false, 990), empty: m.pickCurrent([], true, 990) };
      });
      ok(pc.both === 'b' && pc.first === 'a' && pc.far === null && pc.soon === 'a' && pc.late === 'b' && pc.notToday === null && pc.empty === null, `pickCurrent ${JSON.stringify(pc)}`);
      const curExp = await page.evaluate(async (S) => { const m = await import('/js/views/today.js'); const d = new Date(); return m.pickCurrent(S, true, d.getHours() * 60 + d.getMinutes()); }, ts);
      const curHref = (await page.locator('.tdy-card.cur a.tdy-open').count()) ? await page.locator('.tdy-card.cur a.tdy-open').getAttribute('href') : null;
      ok(curExp ? !!curHref && curHref.endsWith('/session/' + curExp) : curHref === null, `الحصة الحالية المبرزة تطابق pickCurrent (${curExp ? 'موجودة' : 'لا حالية الآن'})`);

      // فتح حصة والعودة
      await page.locator('.tdy-card', { hasText: gA.name }).locator('a.tdy-open').click();
      await page.waitForSelector('.ses-input');
      ok(page.url().includes(`/session/${sA.id}`), 'فتح الحصة من البطاقة');
      await page.getByRole('button', { name: 'رجوع إلى اليوم' }).click();
      await page.waitForSelector('.tdy-card');
      ok(page.url().includes('/today'), 'الرجوع إلى اليوم');

      // التنقل بين الأيام
      const h0 = await page.locator('.tdy-date .h3').innerText();
      const tmr = plus(today, 1);
      await user.rpc('ensure_sessions', { p_date: tmr });
      const tmrN = (await user.rpc('get_today', { p_date: tmr })).sessions.length;
      await page.getByRole('button', { name: 'اليوم التالي' }).click();
      await until(async () => (await page.locator('.tdy-date .h3').innerText()) !== h0);
      await page.waitForFunction((n) => (n === 0 ? !!document.querySelector('.empty') : document.querySelectorAll('.tdy-card').length === n), tmrN);
      ok(true, `يوم الغد يعرض ${tmrN} حصة`);
      await page.getByRole('button', { name: 'العودة لليوم' }).click();
      await until(async () => (await page.locator('.tdy-date .h3').innerText()) === h0);
      ok(true, '«العودة لليوم» تعيد التاريخ');
      await go(page, `/today?date=${plus(today, -1)}`, '.tdy-date');
      ok((await page.locator('.tdy-date .h3').innerText()) !== h0, 'رابط ?date= يفتح اليوم السابق');
      await go(page, '/today', '.tdy-card');

      // حصة إضافية من يوم فارغ (المالك)
      if (tmrN === 0) {
        await page.getByRole('button', { name: 'اليوم التالي' }).click();
        await page.waitForSelector('.empty');
        await page.getByRole('button', { name: 'حصة إضافية أو تعويضية' }).first().click();
        await footBtn(page, 'حفظ').waitFor();
        await sheet(page).getByLabel('النطاق').selectOption(`g:${gA.id}`);
        await footBtn(page, 'حفظ').click();
        try { await footBtn(page, 'لاحقًا').click({ timeout: 4000 }); } catch { /* لا تنبيه */ }
        await page.waitForSelector('.tdy-card');
        const t2 = (await user.rpc('get_today', { p_date: tmr })).sessions;
        ok(t2.length === 1 && t2[0].kind === 'extra', 'حصة إضافية في الغد أُنشئت وظهرت');
        ok((await page.locator('.tdy-card .badge', { hasText: 'حصة إضافية' }).count()) === 1, 'شارة «حصة إضافية» على البطاقة');
        await page.getByRole('button', { name: 'العودة لليوم' }).click();
        await page.waitForSelector('.tdy-card');
      }

      // إلغاء حصة من قائمتها
      const cardC = page.locator('.tdy-card', { hasText: gC.name });
      await cardC.locator('.tdy-more').click();
      await sheet(page).locator('.item', { hasText: 'إلغاء هذه الحصة' }).click();
      await footBtn(page, 'حفظ').waitFor();
      await footBtn(page, 'حفظ').click();
      await footBtn(page, 'إبلاغ').waitFor();
      await footBtn(page, 'إبلاغ').click();
      await page.waitForSelector('.sheet');
      await sleep(600);
      await shot(page, 'today-cancel-notify-390.png');
      await page.keyboard.press('Escape');
      await page.waitForSelector('.tdy-card.cancelled');
      ok(true, 'الحصة الملغاة تظهر بحالتها');
      ok((await cardC.locator('.tdy-more').count()) === 0, 'لا قائمة إجراءات على الحصة الملغاة');
      const tn = (await user.rpc('get_today', { p_date: today })).sessions.find((s) => s.id === sC.id);
      ok(tn.status === 'cancelled', 'الخادم: الحصة ملغاة');
      ok(digits(await page.locator('.tdy-sum .v').first().innerText()) === ts.length - 1, 'عدّاد الحصص نقص واحدة');
    });

    // ---------------------------------------------------- نتائج المسح
    await section('B. نتائج المسح', page, async () => {
      await go(page, `/session/${sA.id}`, '.ses-input');
      ok((await page.locator('.ses-gname').innerText()) === gA.name, 'عنوان الحصة');
      ok((await hereN(page)) === 0 && (await page.locator('.ses-idle').count()) === 1, 'العدّاد صفر وحالة الانتظار ظاهرة');
      await shot(page, 'ses-idle-390.png');

      await scan(page, P1.code);
      await waitBand(page, 'green', /تم تسجيل الحضور/);
      ok((await tName(page)) === P1.name, 'الاسم على التذكرة الخضراء');
      await until(async () => (await rowOf(P1.code)).status === 'present');
      ok((await hereN(page)) === 1, 'العدّاد 1');
      ok((await page.locator('.ses-ticket .ses-chips', { hasText: 'استُحق' }).count()) === 1, 'شارة المستحق على التذكرة');
      await shot(page, 'ses-green-390.png');

      await scan(page, P1.code);
      await waitBand(page, 'yellow', /حضوره من قبل/);
      ok((await hereN(page)) === 1, 'التكرار لا يزيد العدّاد');

      await scan(page, '99999999');
      await waitBand(page, 'red', /غير معروف/);
      ok((await page.locator('.ses-ticket .ses-who').count()) === 1, 'الكود المجهول يظهر على التذكرة');
      await shot(page, 'ses-red-390.png');

      await scan(page, codes[6]);
      await waitBand(page, 'red', /ملغى/);
      await page.getByRole('button', { name: 'تسجيل الحضور بالكارت الحالي' }).click();
      await waitBand(page, 'green', /تم تسجيل الحضور/);
      ok((await tName(page)) === V.name, 'الكارت الملغى يحوّل إلى الكارت الحالي');

      await scan(page, NEWCODE);
      await waitBand(page, '', /غير مسج/);
      await shot(page, 'ses-unreg-390.png');
      await page.getByRole('button', { name: 'تسجيل طالب بهذا الكارت' }).click();
      await sheet(page).getByPlaceholder('الاسم الثلاثي').waitFor();
      await sheet(page).getByPlaceholder('الاسم الثلاثي').fill('يوسف نبيل عزمي');
      await sheet(page).getByPlaceholder('01xxxxxxxxx').first().fill('01055551234');
      await shot(page, 'ses-quickreg-390.png');
      await footBtn(page, 'تسجيل وحضور').click();
      await waitBand(page, '', /تم تسجيل الحضور/);
      ok((await tName(page)) === 'يوسف نبيل عزمي', 'تسجيل طالب جديد من الحصة ثم حضوره');
      const found = (await user.rpc('search_students', { p_q: NEWCODE, p_limit: 3 })).find((x) => x.code === NEWCODE);
      ok(!!found, 'الطالب الجديد موجود بكوده في قاعدة البيانات');

      await scan(page, G.code);
      await waitBand(page, 'yellow', /يحتاج تأكيدك/);
      await shot(page, 'ses-confirm-390.png');
      await page.getByRole('button', { name: 'تأكيد التسجيل' }).click();
      await waitBand(page, '', /تم تسجيل الحضور/);
      ok((await page.locator('.ses-warns', { hasText: 'ضيف' }).count()) === 1, 'التأكيد يسجّل ضيفًا مع تنبيه');
      await until(async () => !!(await rowOf(G.code)));
      ok((await page.getByRole('tab', { name: /^ضيوف/ }).count()) === 1, 'تبويب الضيوف ظهر');

      await scan(page, P4.code);
      await waitBand(page, 'yellow', /يحتاج تأكيدك/);
      await page.locator('.ses-ticket').getByRole('button', { name: 'إلغاء', exact: true }).click();
      await page.waitForFunction(() => !document.querySelector('.ses-ticket'));
      { const pr = await rowOf(P4.code); ok(!pr || pr.status === null, 'الموقوف لا يُسجَّل بعد «إلغاء»'); }
    });

    // ---------------------------------------------------- الواجب
    await section('C. الواجب (فأرة + لوحة مفاتيح)', page, async () => {
      await scan(page, P3.code);
      await waitBand(page, 'green', /تم تسجيل الحضور/);
      await page.locator('.ses-hwb.complete').click();
      await page.waitForFunction(() => !document.querySelector('.ses-ticket'));
      await until(async () => (await rowOf(P3.code)).homework === 'complete');
      ok((await page.locator('.ses-last .badge', { hasText: 'كامل' }).count()) === 1, 'كامل بالنقر: تختفي التذكرة ويظهر ملخص «آخر عملية»');
      await shot(page, 'ses-last-390.png');
      await scan(page, P3.code);
      await waitBand(page, 'yellow', /حضوره من قبل/);
      ok((await page.locator('.ses-hwb.complete.on').count()) === 1, 'التذكرة المكررة تُظهر الواجب المسجَّل');
      await page.locator('.ses-hwb.partial').click();
      await until(async () => (await rowOf(P3.code)).homework === 'partial');
      ok(true, 'ناقص بالنقر (تغيير الاختيار)');
      await scan(page, P3.code);
      await waitBand(page, 'yellow', /حضوره من قبل/);
      await scan(page, '3');
      await until(async () => (await rowOf(P3.code)).homework === 'none');
      ok(true, 'الرقم 3 ثم Enter = «مش معمول»');
      ok((await inp(page).inputValue()) === '', 'الحقل يفرغ بعد الواجب');
      await page.getByRole('tab', { name: /^حضروا/ }).click();
      await page.waitForFunction((n) => [...document.querySelectorAll('.ses-row')].some((r) => r.innerText.includes(n) && r.innerText.includes('مش معمول')), P3.name);
      ok(true, 'القائمة تعرض حالة الواجب');
    });

    // ---------------------------------------------------- بحث بالاسم
    await section('D. البحث بالاسم', page, async () => {
      const q = P2.name.split(' ').slice(0, 2).join(' ');
      await inp(page).fill(q);
      await page.waitForSelector('.ses-sugg .ses-sg');
      await shot(page, 'ses-suggest-390.png');
      await page.locator('.ses-sg', { hasText: P2.name }).first().click();
      await waitBand(page, '', /تم تسجيل الحضور/);
      ok((await tName(page)) === P2.name, 'الاقتراح يسجّل الطالب المختار');
      await until(async () => (await rowOf(P2.code)).status === 'present');
      ok((await inp(page).inputValue()) === '' && (await page.locator('.ses-sugg').count()) === 0, 'الحقل والاقتراحات تفرغ');
      // واجب الحصة القادمة
      await page.locator('.ses-nhw').click();
      await sheet(page).locator('textarea').fill('حل تمارين الفصل الرابع ص 60');
      await footBtn(page, 'حفظ').click();
      await until(async () => (await roster()).session.next_homework === 'حل تمارين الفصل الرابع ص 60');
      await page.waitForFunction(() => (document.querySelector('.ses-nhw') || {}).innerText?.includes('الفصل الرابع'));
      ok(true, 'تعديل واجب الحصة القادمة يُحفظ ويظهر');
    });

    // ---------------------------------------------------- التحصيل
    await section('E. التحصيل من التذكرة + التراجع', page, async () => {
      await scan(page, W1.code);
      await waitBand(page, 'green', /تم تسجيل الحضور/);
      const before = Number((await rowOf(W1.code)).balance);
      ok(before > 0 && (await page.locator('.ses-ticket .ses-chips .badge.bad').count()) === 1, `شارة المديونية ظاهرة (${before})`);
      const btn = page.locator('.ses-actions').getByRole('button', { name: /تحصيل/ });
      ok((await btn.count()) === 1, 'زر التحصيل ظاهر للمالك');
      await btn.click();
      await sheet(page).getByRole('button', { name: /^تحصيل \d/ }).waitFor();
      await sheet(page).getByRole('button', { name: /^تحصيل \d/ }).click();
      await sheet(page).getByText('تم تحصيل').waitFor();
      await sheet(page).getByRole('button', { name: 'تم', exact: true }).click();
      await until(async () => Number((await rowOf(W1.code)).balance) === 0);
      ok(true, 'التحصيل الكامل صفّر الرصيد');
      await page.waitForSelector('.ses-undo');
      ok(/تحصيل/.test(await page.locator('.ses-undo').innerText()), 'التراجع يعرض آخر عملية (تحصيل)');
      await page.locator('.ses-undo').click();
      await until(async () => Number((await rowOf(W1.code)).balance) === before);
      ok(true, 'التراجع عن التحصيل أعاد الرصيد');

      await scan(page, E[0].code);
      await waitBand(page, 'green', /تم تسجيل الحضور/);
      await page.waitForSelector('.ses-undo');
      await page.locator('.ses-undo').click();
      await until(async () => (await rowOf(E[0].code)).status === null);
      ok((await rowOf(E[0].code)).status === null, 'التراجع عن تسجيل الحضور');
    });

    // ---------------------------------------------------- درج الطالب
    await section('F. درج الطالب', page, async () => {
      await page.getByRole('tab', { name: /^حضروا/ }).click();
      await page.locator('.ses-row', { hasText: P1.name }).click();
      const dr = page.locator('.sheet.drawer');
      await dr.waitFor();
      await shot(page, 'ses-drawer-390.png');
      await dr.locator('.segmented button', { hasText: 'غائب' }).click();
      await dr.waitFor({ state: 'detached' });
      await until(async () => (await rowOf(P1.code)).status === 'absent');
      ok(true, 'غائب من الدرج: يُغلق الدرج وتتحول الحالة');
      await page.getByRole('tab', { name: /^غياب/ }).click();
      await page.locator('.ses-row', { hasText: P1.name }).click();
      await dr.waitFor();
      await dr.locator('.segmented button', { hasText: 'حاضر' }).click();
      await dr.waitFor({ state: 'detached' });
      await until(async () => (await rowOf(P1.code)).status === 'present');
      ok(true, 'العودة إلى حاضر من تبويب الغياب');
    });

    // ---------------------------------------------------- إغلاق الحصة
    await section('G. إغلاق وإعادة فتح', page, async () => {
      await page.getByRole('button', { name: 'إجراءات الحصة' }).click();
      await sheet(page).locator('.item', { hasText: 'إغلاق الحصة' }).click();
      await footBtn(page, 'إغلاق الحصة').waitFor();
      ok(/غائبين/.test(await sheet(page).locator('.dialog-msg').innerText()), 'التأكيد يذكر عدد من سيُسجَّل غائبًا');
      await footBtn(page, 'إغلاق الحصة').click();
      await page.waitForSelector('.ses-banner.closed');
      ok((await page.locator('.ses-scanbar').count()) === 0, 'خانة المسح تختفي في الحصة المغلقة');
      const after = await roster();
      const absent = after.rows.filter((r) => r.status === 'absent');
      ok(absent.length > 0, `من لم يحضر سُجِّل غائبًا (${absent.length})`);
      await page.waitForFunction((n) => document.querySelectorAll('.ses-row').length === n, absent.length);
      ok(true, 'تبويب الغياب يعرض الغائبين');
      await shot(page, 'ses-closed-390.png');
      const first = page.locator('.ses-row').first();
      const firstName = (await first.locator('.item-title').innerText()).trim();
      await first.getByRole('button', { name: 'بعذر', exact: true }).click();
      await page.waitForSelector('.ses-row .btn:has-text("إلغاء العذر")');
      await until(async () => (await roster()).rows.some((r) => r.name === firstName && r.status === 'excused'));
      ok(true, '«بعذر» تحوّل الغائب إلى بعذر');
      await page.getByRole('button', { name: 'راسل أولياء الغائبين' }).click();
      await page.waitForSelector('.sheet');
      await sleep(500);
      await shot(page, 'ses-absent-msg-390.png');
      await page.keyboard.press('Escape');
      await page.getByRole('button', { name: 'إعادة فتح الحصة' }).click();
      await page.waitForSelector('.ses-scanbar');
      await until(async () => (await roster()).session.status === 'open');
      ok(true, 'إعادة فتح الحصة');
    });

    // ---------------------------------------------------- بلا اتصال
    await section('H. بلا إنترنت ثم عودة الاتصال', page, async () => {
      await O.context.setOffline(true);
      try { await page.waitForSelector('.ses-sync:has-text("بلا اتصال")', { timeout: 5000 }); } catch (e) { console.log('  تشخيص: onLine=', await page.evaluate(() => navigator.onLine), 'chips=', await page.locator('.sync-chip').count(), 'url=', page.url()); throw e; }
      await scan(page, W3.code);
      await waitBand(page, 'yellow', /محفوظ على الجهاز/);
      ok((await tName(page)) === W3.name, 'الاسم يظهر من الذاكرة المحلية');
      await scan(page, W4.code);
      await waitBand(page, 'yellow', /محفوظ على الجهاز/);
      await page.locator('.ses-hwb.partial').click();
      await page.waitForFunction(() => !document.querySelector('.ses-ticket'));
      await page.waitForSelector('.ses-sync:has-text("محفوظة على الجهاز")');
      const q = digits(await page.locator('.ses-sync').innerText());
      ok(q === 3, `3 عمليات بانتظار الإرسال (${q})`);
      await page.getByRole('tab', { name: /^حضروا/ }).click();
      ok((await page.locator('.ses-row .badge', { hasText: 'على الجهاز' }).count()) >= 2, 'القائمة تعلّم من هم على الجهاز');
      await shot(page, 'ses-offline-390.png');
      await O.context.setOffline(false);
      await page.waitForFunction(() => !document.querySelector('.ses-sync'), null, { timeout: 25000 });
      await until(async () => { const a = await rowOf(W3.code), b = await rowOf(W4.code); return a.status === 'present' && b.status === 'present' && b.homework === 'partial'; }, 15000);
      const a = await rowOf(W3.code), b = await rowOf(W4.code);
      ok(new Date(a.scanned_at) < new Date(b.scanned_at), 'أُرسلت العمليات بترتيبها مرة واحدة');
      await until(async () => (await page.locator('.ses-row .badge', { hasText: 'على الجهاز' }).count()) === 0);
      ok(true, 'شارات «على الجهاز» اختفت بعد المزامنة');
    });

    // ---------------------------------------------------- إغلاق من جهاز آخر
    await section('M. الحصة أُغلقت من جهاز آخر', page, async () => {
      await go(page, `/session/${sA.id}`, '.ses-input');
      await user.rpc('close_session', { p_session_id: sA.id });
      await scan(page, W2.code);
      await waitBand(page, 'red', /مغلقة/);
      await shot(page, 'ses-closed-by-other-390.png');
      await page.locator('.ses-ticket').getByRole('button', { name: 'إعادة فتح الحصة' }).click();
      await until(async () => (await roster()).session.status === 'open');
      await page.waitForSelector('.ses-scanbar');
      ok(true, 'مسح بعد إغلاق الحصة من جهاز آخر ينبّه ويتيح إعادة الفتح');
    });

    // ---------------------------------------------------- جهازان: الحصة نفسها
    const D = await launch({ width: 1280, height: 820, scale: 1 });
    await camOff(D.context);
    track(D.page); allLogs.push(D.logs);
    const dp = D.page; dp.setDefaultTimeout(9000);
    try {
      await login(dp, user);
      await section('I. سطح المكتب + جهاز ثانٍ', dp, async () => {
        await go(page, `/session/${sA.id}`, '.ses-input');
        await go(dp, `/session/${sA.id}`, '.ses-input');
        await until(async () => dp.evaluate(() => document.activeElement && document.activeElement.classList.contains('ses-input')));
        ok(true, 'حقل المسح مفعَّل تلقائيًا في سطح المكتب');
        const a = await dp.locator('.ses-main').boundingBox(), b = await dp.locator('.ses-side').boundingBox();
        ok(Math.abs(a.y - b.y) < 6 && a.x !== b.x, 'عمودان متجاوران');
        ok(await dp.locator('.ses-keys').isVisible(), 'شريط الاختصارات ظاهر');
        const before = await hereN(page);
        await scan(dp, E[1].code);
        await waitBand(dp, 'green', /تم تسجيل الحضور/);
        await shot(dp, 'ses-1280.png');
        await dp.keyboard.type('1');
        await dp.keyboard.press('Enter');
        await until(async () => (await rowOf(E[1].code)).homework === 'complete');
        ok(true, 'اكتب 1 ثم Enter = كامل (سطح المكتب)');
        ok((await dp.locator('.ses-last .badge', { hasText: 'كامل' }).count()) === 1, 'ملخص «آخر عملية» يعرض الواجب');
        await until(async () => (await hereN(page)) === before + 1, 40000);
        ok(true, 'الجهاز الآخر (الهاتف) رأى الحضور دون إعادة تحميل');

        await scan(dp, E[2].code);
        await waitBand(dp, 'green', /تم تسجيل الحضور/);
        await dp.keyboard.press('c');
        await sheet(dp).getByRole('button', { name: /^تحصيل/ }).waitFor();
        ok(true, 'مفتاح C يفتح التحصيل');
        await shot(dp, 'ses-collect-1280.png');
        await dp.keyboard.press('Escape');
        await sheet(dp).waitFor({ state: 'detached' });
        await sleep(250);
        await dp.keyboard.press('u');
        await until(async () => (await rowOf(E[2].code)).status === null);
        ok(true, 'مفتاح U يتراجع عن آخر تسجيل');
        ok((await inp(dp).inputValue()) === '', 'الحقل فارغ بعد اختصار لوحة المفاتيح');
      });
    } finally { await D.browser.close(); }
  } finally { /* الهاتف يبقى لاختبار الجهاز الثاني ثم يُغلق أدناه */ }

  // ====================================================== مساعد دون تحصيل
  const A = await launch({ width: 390, height: 844 });
  await camOff(A.context);
  track(A.page); allLogs.push(A.logs);
  A.page.setDefaultTimeout(9000);
  try {
    await section('J. مساعد بلا صلاحية التحصيل', A.page, async () => {
      const inv = await user.rpc('create_invite', { p_name: 'منى', p_centers: [cN.id], p_can_collect: false });
      const aEmail = `a${Date.now()}@test.dev`;
      const su = await api('/auth/v1/signup', { email: aEmail, password: 'secret123' }, null, user.anon);
      await api('/rest/v1/rpc/redeem_invite', { p_code: inv.code, p_name: 'منى' }, su.access_token, user.anon);
      const asst = { email: aEmail, password: 'secret123', rpc: (fn, args) => api('/rest/v1/rpc/' + fn, args || {}, su.access_token, user.anon) };
      await login(A.page, asst);
      await go(A.page, '/today', '.tdy-card');
      const mine = (await asst.rpc('get_today', { p_date: today })).sessions.length;
      ok((await A.page.locator('.tdy-card').count()) === mine, `المساعد يرى ${mine} حصص (سنتره فقط)`);
      ok((await A.page.locator('.tdy-more').count()) === 0 && (await A.page.locator('.tdy-extra').count()) === 0, 'لا إجراءات المالك على اليوم');
      ok((await A.page.locator('.tdy-sum .l', { hasText: 'المحصَّل' }).count()) === 0, 'لا مبالغ للمساعد بلا صلاحية');
      await go(A.page, `/session/${sA.id}`, '.ses-input');
      await scan(A.page, W2.code);
      await waitBand(A.page, 'green', /تم تسجيل الحضور/);
      ok((await A.page.locator('.ses-ticket .ses-chips .badge.bad').count()) === 1, 'المديونية تظهر كشارة');
      ok((await A.page.locator('.ses-actions').getByRole('button', { name: /تحصيل/ }).count()) === 0, 'لا زر تحصيل للمساعد');
      ok((await A.page.locator('.ses-hwb').count()) === 3, 'أزرار الواجب متاحة');
      await shot(A.page, 'ses-assistant-390.png');
    });
  } finally { await A.browser.close(); }

  // ====================================================== كاميرا (جهاز وهمي)
  const C = await launch({ width: 390, height: 844, permissions: ['camera'] });
  track(C.page); allLogs.push(C.logs);
  C.page.setDefaultTimeout(10000);
  try {
    await section('K. الكاميرا', C.page, async () => {
      await login(C.page, user);
      await go(C.page, `/session/${sA.id}`, '.ses-input');
      await C.page.waitForSelector('.ses-cam video');
      await C.page.waitForFunction(() => { const v = document.querySelector('.ses-cam video'); return v && v.videoWidth > 0; }, null, { timeout: 12000 });
      ok(true, 'الكاميرا تعمل على اللمس افتراضيًا');
      await sleep(400);
      await shot(C.page, 'ses-camera-390.png');
      await C.page.getByRole('button', { name: 'إيقاف الكاميرا' }).click();
      await C.page.waitForFunction(() => !document.querySelector('.ses-cam'));
      await C.page.reload();
      await C.page.waitForSelector('.ses-input');
      await sleep(500);
      ok((await C.page.locator('.ses-cam').count()) === 0, 'تفضيل إيقاف الكاميرا يُحفظ');
      await C.page.getByRole('button', { name: 'تشغيل الكاميرا' }).click();
      await C.page.waitForSelector('.ses-cam video');
      ok(true, 'إعادة تشغيل الكاميرا');
    });
  } finally { await C.browser.close(); }

  // ====================================================== داكن
  const K = await launch({ width: 390, height: 844, dark: true });
  await camOff(K.context);
  track(K.page); allLogs.push(K.logs);
  K.page.setDefaultTimeout(9000);
  try {
    await section('L. الوضع الداكن', K.page, async () => {
      await login(K.page, user);
      await go(K.page, `/session/${sA.id}`, '.ses-input');
      await scan(K.page, E[3].code);
      await waitBand(K.page, 'green', /تم تسجيل الحضور/);
      await shot(K.page, 'ses-dark-390.png');
      await scan(K.page, '99999999');
      await waitBand(K.page, 'red', /غير معروف/);
      await shot(K.page, 'ses-dark-red-390.png');
      await go(K.page, '/today', '.tdy-card');
      await shot(K.page, 'today-dark-390.png');
      ok(true, 'لقطات داكنة');
    });
  } finally { await K.browser.close(); await O.browser.close(); }

  // ====================================================== الخلاصة
  const unexpected = bad.filter((b) => !/^student_profile /.test(b));
  ok(unexpected.length === 0, `لا استجابات فاشلة غير متوقعة ${unexpected.length ? JSON.stringify(unexpected) : ''}`);
  const logs = allLogs.flat().filter((l) => !/Failed to load resource|ERR_INTERNET_DISCONNECTED/.test(l));
  ok(logs.length === 0, `سجل المتصفح فارغ ${logs.length ? '\n' + logs.slice(0, 10).join('\n') : ''}`);
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
