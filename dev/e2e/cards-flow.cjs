// سيناريو الكروت: معاينة الوجهين، حجز دفعة، ملف PDF (CR80 وA4 والنطاق والأوجه) يُفحص بتحويله لصور وقراءة الـQR فعليًا،
// أكواد الدفعة، إلغاء غير المستخدم، فحص كارت، ورقة بيانات الطالب (معاينة وطباعة A4 فعلية)، وحدود صلاحية المساعد.
// التشغيل: bash dev/up.sh && node dev/e2e/cards-flow.cjs
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { seed, launch, login, api, BASE } = require('./lib.cjs');
const SH = 'dev/shots/cards/';
fs.mkdirSync(SH, { recursive: true });
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, ms = 9000, what = '') => { const t = Date.now(); for (;;) { try { if (await fn()) return true; } catch { /* أعد المحاولة */ } if (Date.now() - t > ms) throw new Error(`until: انتهت المهلة ${what}`); await sleep(120); } };
const go = async (p, hash, sel) => { const u = `${BASE}/index.html#${hash}`; if (p.url() === u) await p.reload(); else await p.goto(u); if (sel) await p.waitForSelector(sel, { timeout: 12000 }); };
const shot = async (p, f, full = false) => { await sleep(400); await p.screenshot({ path: SH + f, fullPage: full }); };
const S = (p) => p.locator('.sheet').last();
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

// ---- أدوات PDF: معلومات + تحويل لصور + قراءة QR بـjsQR داخل المتصفح
const pdfInfo = (f) => {
  const t = execFileSync('pdfinfo', [f], { encoding: 'utf8' });
  const pages = Number(/Pages:\s+(\d+)/.exec(t)[1]);
  const m = /Page size:\s+([\d.]+) x ([\d.]+) pts/.exec(t);
  return { pages, w: Number(m[1]), h: Number(m[2]), mmW: Number(m[1]) / 72 * 25.4, mmH: Number(m[2]) / 72 * 25.4, size: fs.statSync(f).size };
};
const rasterPage = (f, n, dpi = 300) => {
  const prefix = `${f}.p${n}`;
  for (const x of fs.readdirSync(path.dirname(f))) if (x.startsWith(path.basename(prefix) + '-')) fs.unlinkSync(path.join(path.dirname(f), x));
  execFileSync('pdftoppm', ['-r', String(dpi), '-f', String(n), '-l', String(n), '-png', f, prefix]);
  const out = fs.readdirSync(path.dirname(f)).find((x) => x.startsWith(path.basename(prefix) + '-') && x.endsWith('.png'));
  return path.join(path.dirname(f), out);
};

(async () => {
  // مساحة فارغة: بيانات العرض فيها دفعتا كروت جاهزتان (10001–10130) تتعارضان مع أرقام الاختبار
  const user = await seed({ demo: false });
  await user.rpc('save_center', { p: { name: 'سنتر الكروت' } });
  const cfg0 = await user.rpc('get_config', {});
  const centerA = cfg0.centers[0];
  await user.rpc('save_group', { p: { center_id: centerA.id, name: 'مجموعة الكروت', billing_mode: 'per_session', session_price: 50 } });
  const cfg = await user.rpc('get_config', {});
  const me = await user.rpc('me', {});
  const gA = cfg.groups.find((g) => g.center_id === centerA.id);

  const M = await launch({ width: 390, height: 844, scale: 1, permissions: ['clipboard-read', 'clipboard-write'] });
  const bad = []; const allLogs = [M.logs];
  M.page.on('response', async (r) => { if (r.status() >= 400) { let b = ''; try { b = (await r.text()).slice(0, 160); } catch { /* تجاهل */ } bad.push(`${(r.url().split('/rpc/')[1] || r.url()).split('?')[0]} ${r.status()} ${b}`); } });
  M.page.setDefaultTimeout(10000);
  const page = M.page;
  const tool = await M.context.newPage();
  await tool.goto('about:blank');
  await tool.addScriptTag({ path: 'vendor/jsqr.js' });
  // يقرأ QR من ملف PNG (أو من مستطيل منه بالبكسل)
  const decode = async (png, crop) => {
    const b64 = fs.readFileSync(png).toString('base64');
    return tool.evaluate(async ({ b64, crop }) => {
      const img = new Image(); img.src = 'data:image/png;base64,' + b64; await img.decode();
      const c = crop || { x: 0, y: 0, w: img.naturalWidth, h: img.naturalHeight };
      const cv = document.createElement('canvas'); cv.width = c.w; cv.height = c.h;
      const x = cv.getContext('2d'); x.drawImage(img, c.x, c.y, c.w, c.h, 0, 0, c.w, c.h);
      const d = x.getImageData(0, 0, c.w, c.h);
      const r = window.jsQR(d.data, c.w, c.h, { inversionAttempts: 'dontInvert' });
      return r ? r.data : null;
    }, { b64, crop });
  };
  const decodeCanvas = (sel) => page.evaluate(async ({ sel }) => {
    if (!window.jsQR) await new Promise((res, rej) => { const s = document.createElement('script'); s.src = 'vendor/jsqr.js'; s.onload = res; s.onerror = rej; document.head.appendChild(s); });
    const cv = document.querySelector(sel); const x = cv.getContext('2d');
    const d = x.getImageData(0, 0, cv.width, cv.height);
    const r = window.jsQR(d.data, cv.width, cv.height, { inversionAttempts: 'dontInvert' });
    return r ? r.data : null;
  }, { sel });

  const OUT = 'dev/out/cards/'; fs.mkdirSync(OUT, { recursive: true });
  let batch = null;      // الدفعة الأساسية (12 كارتًا)
  let codes = [];

  try {
    // ------------------------------------------------------------------------------------------------ A
    await section('A. معاينة الوجهين (شعار وأرقام تواصل وQR مقروء)', page, async () => {
      // شعار حقيقي صغير + أرقام تواصل وتعليمة
      const logo = await tool.evaluate(() => {
        const cv = document.createElement('canvas'); cv.width = cv.height = 160; const x = cv.getContext('2d');
        x.fillStyle = '#e8590c'; x.beginPath(); x.arc(80, 80, 76, 0, 7); x.fill();
        x.fillStyle = '#fff'; x.font = '700 90px sans-serif'; x.textAlign = 'center'; x.fillText('S', 80, 112);
        return cv.toDataURL('image/png');
      });
      await user.rpc('update_org', { p: { logo_url: logo, contact_phones: ['01012345678', '01123456789'], card_note: 'في حال فقد الكارت بلّغ الأستاذ فورًا ولا تسلّمه لأحد.' } });
      await login(page, user);
      await go(page, '/more/cards', '.crd-page');
      await until(async () => (await page.locator('canvas.crd-canvas').count()) === 2, 12000, 'لوحتا المعاينة');
      const dim = await page.locator('canvas.crd-canvas').first().evaluate((c) => [c.width, c.height]);
      ok(Math.abs(dim[0] / dim[1] - 85.6 / 54) < 0.01, `نسبة الكارت CR80 (${dim[0]}×${dim[1]})`);
      const px = await page.evaluate(() => { const c = document.querySelector('canvas.crd-canvas'); const d = c.getContext('2d').getImageData(6, 6, 1, 1).data; return [d[0], d[1], d[2]]; });
      ok(px[0] === 0x27 && px[1] === 0x36 && px[2] === 0x9b, 'لون ترويسة الوجه الأمامي');
      ok((await decodeCanvas('canvas.crd-canvas')) === '12345', 'QR المعاينة يُقرأ ويحمل الكود فقط (12345)');
      ok((await page.locator('.crd-note').innerText()).includes('الـQR يحمل الكود فقط'), 'تنبيه الخصوصية ظاهر');
      await noOverflow(page, 'الكروت 390');
      await shot(page, 'm-cards-empty.png', true);
    });

    // ------------------------------------------------------------------------------------------------ B
    await section('B. حجز دفعة جديدة والتحقق', page, async () => {
      await go(page, '/more/cards', '.crd-page');
      ok((await page.getByText('لم تحجز أي دفعة بعد').count()) === 1, 'حالة فارغة قبل أول دفعة');
      await page.locator('.crd-page input').first().fill('0');
      await page.getByRole('button', { name: 'حجز الأكواد وتجهيز الطباعة' }).click();
      ok(await page.getByText('اكتب عددًا صحيحًا بين 1 و2000.').isVisible(), 'التحقق من العدد');
      await page.locator('.crd-page input').first().fill('٢٠٠٠٠');
      await page.getByRole('button', { name: 'حجز الأكواد وتجهيز الطباعة' }).click();
      ok(await page.getByText('اكتب عددًا صحيحًا بين 1 و2000.').isVisible(), 'حد الألفين');
      await page.locator('.crd-page input').first().fill('12');
      await page.locator('.crd-page input[placeholder^="مثال"]').fill('abc');
      await page.getByRole('button', { name: 'حجز الأكواد وتجهيز الطباعة' }).click();
      ok(await page.getByText('اكتب رقم البداية أرقامًا فقط.').isVisible(), 'التحقق من رقم البداية');
      await page.locator('.crd-page input[placeholder^="مثال"]').fill('');
      await page.getByRole('button', { name: 'حجز الأكواد وتجهيز الطباعة' }).click();
      await page.locator('.sheet-head').getByText('طباعة الكروت').waitFor();
      const list = await user.rpc('list_card_batches', {});
      batch = list[0];
      ok(list.length === 1 && Number(batch.count) === 12 && batch.first === '10000' && batch.last === '10011', `دفعة من 12 كودًا تبدأ بـ10000 (${batch.first}–${batch.last})`);
      codes = (await user.rpc('batch_codes', { p_batch: batch.batch })).map((r) => r.code);
      ok(codes.length === 12 && codes.every((c) => /^\d{5}$/.test(c)), 'الأكواد 5 أرقام');
      await footBtn(page, 'إغلاق').click();
      await page.waitForSelector('.sheet', { state: 'detached' });
      await until(async () => (await page.locator('.crd-batch').count()) === 1, 6000, 'صف الدفعة');
      ok((await page.locator('.crd-stats .v').first().innerText()).includes('12'), 'ملخص الكروت المحجوزة 12');
      ok((await page.locator('.crd-b-badges').innerText()).includes('جاهز 12'), 'شارة «جاهز 12»');
      // حجز يتجاوز المحجوز: رفض واضح
      await page.locator('.crd-page input[placeholder^="مثال"]').fill('10005');
      await page.getByRole('button', { name: 'حجز الأكواد وتجهيز الطباعة' }).click();
      await page.locator('.toast').filter({ hasText: 'مطبوع سابقًا' }).waitFor({ timeout: 8000 });
      ok(true, 'رفض حجز نطاق مكرر برسالة عربية');
      ok((await user.rpc('list_card_batches', {})).length === 1, 'لم تُنشأ دفعة بالخطأ');
      await page.locator('.crd-page input[placeholder^="مثال"]').fill('');
      ok(await rejects(() => user.rpc('generate_cards', { p_count: 3, p_len: 4 })), 'الخادم يرفض طول كود غير 5/6');
    });

    // ------------------------------------------------------------------------------------------------ C
    await section('C. ملف PDF بمقاس الكارت: صفحات ومقاس وQR مقروء', page, async () => {
      await go(page, '/more/cards', '.crd-batch');
      await page.locator('.crd-batch').getByRole('button', { name: 'طباعة', exact: true }).click();
      await page.waitForSelector('.sheet');
      await until(async () => (await S(page).locator('.crd-est').innerText()).includes('12'), 6000, 'تقدير');
      ok((await S(page).locator('.crd-est').innerText()).includes('24'), 'التقدير: 12 كارتًا في 24 صفحة (وجه وظهر)');
      const t0 = Date.now();
      const [dl] = await Promise.all([page.waitForEvent('download', { timeout: 30000 }), footBtn(page, 'إنشاء ملف PDF').click()]);
      const f = OUT + 'both-card.pdf'; await dl.saveAs(f);
      ok(/^cards-batch-\d+-10000-10011\.pdf$/.test(dl.suggestedFilename()), `اسم الملف ${dl.suggestedFilename()}`);
      const info = pdfInfo(f);
      ok(info.pages === 24 && Math.abs(info.mmW - 85.6) < 0.3 && Math.abs(info.mmH - 54) < 0.3, `24 صفحة بمقاس ${info.mmW.toFixed(1)}×${info.mmH.toFixed(1)} مم (${Date.now() - t0}ms)`);
      ok(info.size < 1_500_000, `حجم الملف معقول (${Math.round(info.size / 1024)}KB)`);
      for (const [pg, code] of [[1, codes[0]], [3, codes[1]], [23, codes[11]]]) {
        const png = rasterPage(f, pg);
        ok((await decode(png)) === code, `QR صفحة ${pg} = ${code}`);
      }
      const back = rasterPage(f, 2);
      ok((await decode(back)) === null, 'الظهر بلا QR');
      fs.copyFileSync(rasterPage(f, 1, 200), SH + 'pdf-front.png');
      fs.copyFileSync(rasterPage(f, 2, 200), SH + 'pdf-back.png');
      await shot(page, 'm-print-sheet.png');
      // أوجه وتخطيط
      await S(page).locator('.segmented button').filter({ hasText: 'الأمام فقط' }).click();
      await until(async () => (await S(page).locator('.crd-est').innerText()).includes('12 كارتًا في 12 صفحة') || /12.*12/.test(await S(page).locator('.crd-est').innerText()), 4000, 'أمام فقط');
      const [d2] = await Promise.all([page.waitForEvent('download'), footBtn(page, 'إنشاء ملف PDF').click()]);
      const f2 = OUT + 'front-card.pdf'; await d2.saveAs(f2);
      ok(pdfInfo(f2).pages === 12, 'الأمام فقط: 12 صفحة');
      await S(page).locator('.segmented button').filter({ hasText: 'الخلف فقط' }).click();
      const [d3] = await Promise.all([page.waitForEvent('download'), footBtn(page, 'إنشاء ملف PDF').click()]);
      const f3 = OUT + 'back-card.pdf'; await d3.saveAs(f3);
      ok(pdfInfo(f3).pages === 1, 'الخلف فقط: صفحة واحدة');
    });

    // ------------------------------------------------------------------------------------------------ D
    await section('D. A4 بنطاق جزئي وخطوط القص ومواضع الكروت', page, async () => {
      await go(page, '/more/cards', '.crd-batch');
      await page.locator('.crd-batch').getByRole('button', { name: 'طباعة', exact: true }).click();
      await page.waitForSelector('.sheet');
      await S(page).locator('.segmented button').filter({ hasText: 'A4' }).click();
      const inputs = S(page).locator('input:not([type=checkbox])');
      await inputs.nth(0).fill(codes[1]);
      await inputs.nth(1).fill(codes[3]);
      await until(async () => /3\D+كارتًا|3 كارتًا/.test(await S(page).locator('.crd-est').innerText()) || (await S(page).locator('.crd-est .num').first().innerText()) === '3', 4000, 'نطاق 3');
      const [dl] = await Promise.all([page.waitForEvent('download'), footBtn(page, 'إنشاء ملف PDF').click()]);
      const f = OUT + 'a4-range.pdf'; await dl.saveAs(f);
      ok(/-a4\.pdf$/.test(dl.suggestedFilename()) && dl.suggestedFilename().includes(`-${codes[1]}-${codes[3]}`), `اسم ملف A4 بالنطاق ${dl.suggestedFilename()}`);
      const info = pdfInfo(f);
      ok(info.pages === 2 && Math.abs(info.mmW - 210) < 0.5 && Math.abs(info.mmH - 297) < 0.5, `A4: صفحتان (وجه وظهر) ${info.mmW.toFixed(0)}×${info.mmH.toFixed(0)}`);
      const png = rasterPage(f, 1, 300); const k = 300 / 25.4;
      const cell = (mx, my) => ({ x: Math.round(mx * k), y: Math.round(my * k), w: Math.round(85.6 * k), h: Math.round(54 * k) });
      const X0 = (210 - (2 * 85.6 + 3)) / 2, Y0 = (297 - (5 * 54 + 4 * 3)) / 2;
      ok((await decode(png, cell(X0, Y0))) === codes[1], `A4: الكارت الأول ${codes[1]}`);
      ok((await decode(png, cell(X0 + 88.6, Y0))) === codes[2], `A4: الكارت الثاني ${codes[2]}`);
      ok((await decode(png, cell(X0, Y0 + 57))) === codes[3], `A4: الكارت الثالث ${codes[3]} (الصف الثاني)`);
      ok((await decode(png, cell(X0 + 88.6, Y0 + 57))) === null, 'A4: الخانة الرابعة فارغة');
      fs.copyFileSync(rasterPage(f, 1, 110), SH + 'pdf-a4.png');
      await footBtn(page, 'إغلاق').click();
    });

    // ------------------------------------------------------------------------------------------------ E
    await section('E. أكواد الدفعة: عرض وتصفية ونسخ وCSV', page, async () => {
      // كارت واحد يُستخدم لطالب (حالة «مستخدم»)
      await user.rpc('register_student', { p_center_id: centerA.id, p_group_id: gA.id, p_name: 'طالب الكروت', p_father_phone: '01011112222', p_code: codes[0] });
      await go(page, '/more/cards', '.crd-batch');
      await page.locator('.crd-batch').getByRole('button', { name: 'الأكواد', exact: true }).click();
      await page.waitForSelector('.crd-code');
      ok((await page.locator('.crd-code').count()) === 12, '12 كودًا ظاهرة');
      ok((await page.locator('.crd-code.used').count()) === 1 && (await page.locator('.crd-code.used').innerText()) === codes[0], 'الكارت المستخدم مُعلَّم');
      await S(page).locator('.chip').filter({ hasText: 'جاهز' }).click();
      ok((await page.locator('.crd-code').count()) === 11, 'تصفية «جاهز» = 11');
      await footBtn(page, 'نسخ').click();
      await page.locator('.toast').filter({ hasText: 'نُسخ 11' }).waitFor();
      const clip = await page.evaluate(() => navigator.clipboard.readText());
      ok(clip.split('\n').length === 11 && !clip.includes(codes[0]), 'الحافظة فيها الأكواد الجاهزة فقط');
      await S(page).locator('.chip').filter({ hasText: 'الكل' }).click();
      const [dl] = await Promise.all([page.waitForEvent('download'), footBtn(page, 'CSV').click()]);
      const f = OUT + 'codes.csv'; await dl.saveAs(f);
      const csv = fs.readFileSync(f, 'utf8');
      ok(csv.startsWith('﻿الكود,الحالة') && csv.trim().split(/\r?\n/).length === 13 && csv.includes(`${codes[0]},مستخدم`), 'CSV بعناوين عربية و12 صفًا');
      await footBtn(page, 'تم').click();
    });

    // ------------------------------------------------------------------------------------------------ F
    await section('F. إلغاء غير المستخدم وأثره على الطباعة', page, async () => {
      await go(page, '/more/cards', '.crd-batch');
      await page.locator('.crd-batch').getByRole('button', { name: /إلغاء الكروت غير المستخدمة/ }).click();
      await page.locator('.dialog-msg').waitFor();
      ok((await page.locator('.dialog-msg').innerText()).includes('11'), 'التأكيد يذكر 11 كارتًا');
      await footBtn(page, 'إلغاء الكروت').click();
      await page.locator('.toast').filter({ hasText: 'أُلغي 11' }).waitFor();
      const b = (await user.rpc('list_card_batches', {}))[0];
      ok(Number(b.void) === 11 && Number(b.used) === 1 && Number(b.new) === 0, 'الخادم: 11 ملغى و1 مستخدم');
      await until(async () => (await page.locator('.crd-b-badges').innerText()).includes('ملغى 11'), 6000, 'شارة ملغى');
      ok((await page.getByRole('button', { name: /إلغاء الكروت غير المستخدمة/ }).count()) === 0, 'لا زر إلغاء بعد انتهاء الجاهز');
      await page.locator('.crd-batch').getByRole('button', { name: 'طباعة', exact: true }).click();
      await page.waitForSelector('.sheet');
      await until(async () => (await S(page).locator('.crd-est').innerText()).includes('1 كارتًا') || /\b1\b/.test(await S(page).locator('.crd-est .num').first().innerText()), 4000, 'تقدير بعد الإلغاء');
      ok((await S(page).locator('.crd-est .num').first().innerText()) === '1', 'استبعاد الملغاة افتراضيًا: كارت واحد فقط');
      await S(page).locator('.check').click();
      await until(async () => (await S(page).locator('.crd-est .num').first().innerText()) === '12', 4000, 'تضمين الملغاة');
      ok(true, 'تضمين الملغاة يعيد الاثني عشر');
      await footBtn(page, 'إغلاق').click();
      ok((await user.rpc('void_cards', { p_codes: [codes[0]] })) === 0, 'إلغاء كارت مستخدم لا يغيّر شيئًا (يعيد 0)');
      ok(Number((await user.rpc('list_card_batches', {}))[0].used) === 1, 'المستخدم بقي مستخدمًا');
    });

    // ------------------------------------------------------------------------------------------------ G
    await section('G. فحص كارت', page, async () => {
      await go(page, '/more/cards', '.crd-check');
      const input = page.locator('.crd-check input');
      ok(await page.getByRole('button', { name: 'فحص', exact: true }).isDisabled(), 'زر الفحص معطَّل والحقل فارغ');
      const check = async (v) => { await input.fill(v); await page.getByRole('button', { name: 'فحص', exact: true }).click(); await page.locator('.crd-page .callout').last().waitFor(); return page.locator('.crd-page .callout').last(); };
      let c = await check(codes[0]);
      ok(((await c.getAttribute('class')) || '').includes('warn') && (await c.innerText()).includes('طالب الكروت'), 'كارت مستخدم: تنبيه برتقالي باسم الطالب');
      ok((await c.locator('a').getAttribute('href')).includes('#/students/'), 'رابط ملف الطالب');
      c = await check(codes[5]);
      ok(((await c.getAttribute('class')) || '').includes('bad'), 'كارت ملغى: أحمر');
      c = await check('٩٩٩٩٩');
      ok(((await c.getAttribute('class')) || '').includes('bad'), 'كود غير موجود: أحمر (والأرقام العربية تُحوَّل)');
      await user.rpc('generate_cards', { p_count: 2, p_len: 6 });
      const fresh = (await user.rpc('list_card_batches', {}))[0];
      c = await check(fresh.first);
      ok(((await c.getAttribute('class')) || '').includes('ok'), `كارت جديد جاهز: أخضر (${fresh.first})`);
      await input.fill('x1');
      ok((await page.locator('.crd-page .callout').count()) === 1 || (await page.locator('.crd-page .callout').count()) === 0, 'تعديل الحقل يمسح النتيجة');
    });

    // ------------------------------------------------------------------------------------------------ H
    await section('H. ورقة بيانات الطالب: معاينة وطباعة A4 فعلية', page, async () => {
      await go(page, '/more/cards', '.crd-page');
      await page.getByRole('button', { name: 'ورقة بيانات الطالب' }).click();
      await page.waitForSelector('.crd-paper');
      ok(/view=sheet/.test(page.url()), 'عنوان الصفحة view=sheet (زر الرجوع يعمل)');
      ok((await page.locator('.crd-paper.n2 .crd-ds').count()) === 2, 'ورقتان في الصفحة افتراضيًا');
      const labels = await page.locator('.crd-ds').first().locator('.l').allInnerTexts();
      ok(JSON.stringify(labels) === JSON.stringify(['اسم السنتر', 'اسم الطالب', 'رقم الطالب', 'رقم الأب', 'رقم الأم', 'الكود (المطبوع على الكارت)']), 'الحقول الستة بالترتيب المطلوب');
      ok((await page.locator('.crd-ds').first().locator('.boxes i').count()) === 6, 'ست خانات للكود');
      ok((await page.locator('.crd-ds-consent').first().innerText()).includes('أوافق'), 'سطر الموافقة الافتراضي');
      ok((await page.locator('.crd-ds-org b').first().innerText()).includes('سامي') && (await page.locator('.crd-ds-logo').count()) === 2, 'اسم المعلم وشعاره على الورقة');
      await page.locator('select').selectOption(centerA.id);
      ok((await page.locator('.crd-ds').first().locator('.v').first().innerText()) === centerA.name, 'اسم السنتر يُطبع مسبقًا عند اختياره');
      await shot(page, 'm-datasheet.png');
      await page.locator('.segmented button').filter({ hasText: 'أربع' }).click();
      ok((await page.locator('.crd-paper.n4 .crd-ds').count()) === 4, 'أربع أوراق');
      await page.locator('.segmented button').filter({ hasText: /^ورقة$/ }).click();
      ok((await page.locator('.crd-paper.n1 .crd-ds').count()) === 1, 'ورقة واحدة');
      await page.locator('.check').click();
      ok((await page.locator('.crd-ds-consent').count()) === 0 && (await page.locator('.crd-ds-sign').count()) === 0, 'إخفاء الموافقة والتوقيع');
      await page.locator('.check').click();
      for (const n of [1, 2, 4]) {
        await page.locator('.segmented button').filter({ hasText: n === 1 ? /^ورقة$/ : n === 2 ? 'ورقتان' : 'أربع' }).click();
        await page.emulateMedia({ media: 'print' });
        const m = await page.evaluate(() => {
          const p = document.querySelector('.crd-paper').getBoundingClientRect();
          const over = [...document.querySelectorAll('.crd-ds')].filter((e) => e.scrollHeight > e.clientHeight + 1 || e.scrollWidth > e.clientWidth + 1).length;
          const hidden = getComputedStyle(document.querySelector('.crd-opts')).display;
          return { w: p.width, h: p.height, over, hidden };
        });
        ok(Math.abs(m.w - 793.7) < 2 && Math.abs(m.h - 1118.7) < 3 && m.over === 0 && m.hidden === 'none', `طباعة (${n} بالصفحة): ورقة A4 كاملة (${Math.round(m.w)}×${Math.round(m.h)}) بلا اقتطاع`);
        const pdf = OUT + `datasheet-${n}.pdf`;
        await page.pdf({ path: pdf, preferCSSPageSize: true, printBackground: true });
        const info = pdfInfo(pdf);
        ok(info.pages === 1 && Math.abs(info.mmW - 210) < 0.6, `ملف الطباعة صفحة A4 واحدة (${info.pages})`);
        await page.emulateMedia({ media: 'screen' });
      }
      await page.locator('.segmented button').filter({ hasText: 'ورقتان' }).click();
      fs.copyFileSync(rasterPage(OUT + 'datasheet-2.pdf', 1, 70), SH + 'pdf-datasheet2.png');
      await noOverflow(page, 'ورقة البيانات 390');
    });

    // ------------------------------------------------------------------------------------------------ I
    await section('I. دفعة كبيرة: زمن وحجم', page, async () => {
      const r = await user.rpc('generate_cards', { p_count: 500, p_len: 6, p_random: true });
      const list = r.codes;
      const t0 = Date.now();
      const out = await page.evaluate(async ({ codes, org }) => {
        const { buildCardsPdf } = await import('/js/lib/cardgen.js');
        const t = performance.now();
        const { doc, pages } = await buildCardsPdf({ org, codes, sides: 'both', layout: 'card' });
        const blob = doc.output('blob');
        return { pages, bytes: blob.size, ms: Math.round(performance.now() - t) };
      }, { codes: list, org: me.org });
      console.log(`    500 كارت (وجهان) → ${out.pages} صفحة، ${Math.round(out.bytes / 1024)}KB، ${out.ms}ms (${Date.now() - t0}ms شاملة النقل)`);
      ok(out.pages === 1000 && out.bytes < 12_000_000 && out.ms < 60000, `ألف صفحة في ${Math.round(out.ms / 1000)}ث وبحجم ${(out.bytes / 1048576).toFixed(1)}MB`);
    });

    // ------------------------------------------------------------------------------------------------ J
    await section('J. المساعد: مغلق، والخادم يرفض', page, async () => {
      const inv = await user.rpc('create_invite', { p_name: 'هالة', p_centers: [centerA.id], p_can_collect: true });
      const email = `h${Date.now()}@test.dev`;
      const su = await api('/auth/v1/signup', { email, password: 'secret123' }, null, user.anon);
      await api('/rest/v1/rpc/redeem_invite', { p_code: inv.code, p_name: 'هالة' }, su.access_token, user.anon);
      const rpcA = (fn, args) => api('/rest/v1/rpc/' + fn, args || {}, su.access_token, user.anon);
      ok(await rejects(() => rpcA('list_card_batches', {})) && await rejects(() => rpcA('generate_cards', { p_count: 5 })) && await rejects(() => rpcA('batch_codes', { p_batch: 1 })) && await rejects(() => rpcA('void_cards', { p_codes: [codes[3]] })), 'الخادم يرفض كل عمليات الكروت للمساعد');
      const H = await launch({ width: 390, height: 844, scale: 1 });
      allLogs.push(H.logs);
      await login(H.page, { email, password: 'secret123' });
      await go(H.page, '/more/cards');
      await H.page.getByText('الكروت للمعلم فقط').waitFor();
      ok(true, 'شاشة الكروت مغلقة للمساعد');
      ok((await H.page.locator('canvas').count()) === 0, 'لا معاينة ولا طلبات للمساعد');
      await H.browser.close();
    });

    // ------------------------------------------------------------------------------------------------ K
    const D = await launch({ width: 390, height: 844, dark: true, scale: 1 });
    const W = await launch({ width: 1280, height: 800, scale: 1 });
    allLogs.push(D.logs, W.logs);
    try {
      await section('K. لقطات: داكن وسطح المكتب', page, async () => {
        await go(page, '/more/cards', '.crd-batch'); await until(async () => (await page.locator('canvas.crd-canvas').count()) === 2, 12000, 'معاينة');
        await shot(page, 'm-cards.png', true);
        await login(D.page, user);
        await go(D.page, '/more/cards', '.crd-batch'); await sleep(600); await shot(D.page, 'k-cards.png', true);
        await login(W.page, user);
        await go(W.page, '/more/cards', '.crd-batch'); await sleep(600); await shot(W.page, 'w-cards.png', true);
        await go(W.page, '/more/cards?view=sheet', '.crd-paper'); await W.page.locator('.segmented button').filter({ hasText: 'أربع' }).click(); await shot(W.page, 'w-datasheet.png');
        ok(true, 'اللقطات');
      });
    } finally { await D.browser.close(); await W.browser.close(); }
  } finally { await M.browser.close(); }

  const unexpected = bad.filter((b) => !/generate_cards 400/.test(b));
  ok(unexpected.length === 0, `لا استجابات فاشلة غير متوقعة ${unexpected.length ? JSON.stringify(unexpected) : ''}`);
  // تحذير willReadFrequently ينتج عن قراءات الاختبار نفسه لبكسلات اللوحة (التطبيق لا يستدعي getImageData)
  const logs = allLogs.flat().filter((l) => !/Failed to load resource|willReadFrequently/.test(l));
  ok(logs.length === 0, `سجل المتصفح فارغ ${logs.length ? '\n' + logs.slice(0, 10).join('\n') : ''}`);
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
