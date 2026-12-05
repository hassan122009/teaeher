// اختبار وحدة لقارئ/كاتب xlsx وCSV داخل متصفح حقيقي، على ملفات من openpyxl وLibreOffice ومن كاتبنا نفسه.
const fs = require('fs');
const { launch, BASE } = require('./lib.cjs');
const fails = [];
const ok = (c, m) => { if (!c) { fails.push(m); console.log('  ✗', m); } else console.log('  ✓', m); };
const D = 'dev/out/xlsx/';
const b64 = (f) => fs.readFileSync(D + f).toString('base64');
(async () => {
  const { browser, page } = await launch({ width: 800, height: 600, scale: 1 });
  await page.goto(`${BASE}/config.js`);
  const run = (fn, arg) => page.evaluate(async ({ src, arg }) => {
    const m = await import('/js/lib/xlsx.js');
    const toBuf = (b) => Uint8Array.from(atob(b), (c) => c.charCodeAt(0)).buffer;
    // eslint-disable-next-line no-new-func
    return await new Function('m', 'toBuf', 'arg', `return (async () => { ${src} })()`)(m, toBuf, arg);
  }, { src: fn, arg });

  console.log('قراءة ملف كتبه كاتبنا (deflate)');
  let r = await run('const { sheets } = await m.readXlsx(toBuf(arg)); return sheets.map(s => ({ n: s.name, len: s.rows.length, r0: s.rows[0], r1: s.rows[1], r2: s.rows[2], last: s.rows[s.rows.length - 1] }));', b64('t1.xlsx'));
  ok(r.length === 2 && r[0].n === 'الطلاب' && r[1].n === 'ورقة 2', 'اسما الورقتين');
  ok(r[0].len === 303 && r[0].r0.join('|') === 'الاسم|الكود|رقم الأب|المبلغ|نشط', 'العناوين و303 صفوف');
  ok(JSON.stringify(r[0].r1) === JSON.stringify(['أحمد محمد <&> "x"', '10001', '01012345678', 150.5, true]), 'نص بحروف خاصة، كود ورقم وهاتف وقيمة منطقية');
  ok(JSON.stringify(r[0].r2) === JSON.stringify(['منى', '00123', '', 0, false]), 'الصفر البادئ محفوظ والخانة الفارغة فارغة');

  console.log('قراءة ملف openpyxl (نصوص مشتركة وأرقام)');
  r = await run('const { sheets } = await m.readXlsx(toBuf(arg)); return sheets;', b64('py.xlsx'));
  ok(r.length === 2 && r[0].name === 'طلاب', 'ورقتان');
  ok(JSON.stringify(r[0].rows[1]) === JSON.stringify(['سارة علي حسن', 1012345678, '01112345678', '10005', 'سنتر النور', 'الثالث الثانوي — مجموعة أ']), 'رقم بلا صفر بادئ يُقرأ رقمًا (يعالجه الاستيراد)');
  ok(r[0].rows[2][1] === '+201212345678' && r[0].rows[2][3] === 10006, 'هاتف بعلامة + وكود رقمي');
  ok(r[0].rows.length === 5 && r[0].rows[3].length === 0 && r[0].rows[4][0] === 'ليلى', 'الصف الفارغ يحفظ ترتيب الصفوف');
  ok(JSON.stringify(r[1].rows[1]) === JSON.stringify([1.5, true]), 'ورقة ثانية: عشري ومنطقي');

  console.log('قراءة ملف LibreOffice');
  r = await run('const { sheets } = await m.readXlsx(toBuf(arg)); return sheets[0].rows.slice(0,3);', b64('lo/t1.xlsx'));
  ok(r[0][0] === 'الاسم' && r[1][1] === '10001' && r[2][1] === '00123' && r[1][4] === true, 'ملف LibreOffice يُقرأ كما كُتب');

  console.log('كتابة ثم قراءة (رحلة كاملة) وملف كبير');
  r = await run(`const rows = [['a','b']]; for (let i = 0; i < 20000; i++) rows.push([ 'اسم ' + i, String(i).padStart(7, '0') ]);
    const t = performance.now(); const blob = await m.buildXlsx([{ name: 'x', rows }]); const back = await m.readXlsx(await blob.arrayBuffer());
    return { size: blob.size, rows: back.sheets[0].rows.length, last: back.sheets[0].rows[20000], ms: Math.round(performance.now() - t) };`);
  ok(r.rows === 20001 && r.last[1] === '0019999' && r.size < 800000, `20 ألف صف: ${Math.round(r.size / 1024)}KB في ${r.ms}ms`);

  console.log('CSV');
  r = await run('return m.parseCSV(new TextDecoder().decode(toBuf(arg)));', b64('semi.csv'));
  ok(JSON.stringify(r) === JSON.stringify([['اسم', 'رقم الأب', 'الكود'], ['محمد; علي', '01001234567', '10001'], ['مريم "م"', '01101234567', '']]), 'فاصلة منقوطة وعلامات اقتباس وBOM');
  r = await run('return m.parseCSV(m.decodeText(toBuf(arg)));', b64('cp1256.csv'));
  ok(JSON.stringify(r) === JSON.stringify([['الاسم', 'رقم الأب'], ['أحمد', '01001234567']]), 'ترميز windows-1256 يُكتشف');
  r = await run('try { await m.readXlsx(new TextEncoder().encode("not a zip at all, just text").buffer); return "no error"; } catch (e) { return e.message; }');
  ok(/ليس بصيغة xlsx/.test(r), 'ملف تالف: رسالة عربية');

  await browser.close();
  console.log(fails.length ? `\nفشل ${fails.length}:\n - ${fails.join('\n - ')}` : '\nكل الاختبارات نجحت');
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
