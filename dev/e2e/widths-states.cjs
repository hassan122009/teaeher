// فحص التجاوب للنوافذ المنبثقة وحالات تذكرة المسح على أضيق الهواتف (يكمّل widths.cjs الذي يفحص الشاشات فقط).
// لا مساحة أفقية زائدة ولا عنصر خارج الشاشة، ولا عنصر داخل النافذة يخرج من صندوقها (يُقصّ بصمت).
// التشغيل: bash dev/up.sh && node dev/e2e/widths-states.cjs      (WIDTHS=320,360 افتراضيًا، DARK=1 للداكن)
const fs = require('fs');
const path = require('path');
const { seed, launch, login, BASE } = require('./lib.cjs');

const WIDTHS = (process.env.WIDTHS || '320,360').split(',').map(Number);
const DARK = process.env.DARK === '1';
const OUT = path.join(__dirname, '..', 'shots', 'widths-states') + path.sep;
fs.mkdirSync(OUT, { recursive: true });
const todayCairo = () => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Africa/Cairo' }).format(new Date());
const rowsOf = (r) => (Array.isArray(r) ? r : (r && r.rows) || []);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function overflowOf(page) {
  return page.evaluate(() => {
    const W = document.documentElement.clientWidth;
    const inScroller = (el, stop) => { for (let e = el.parentElement; e && e !== stop; e = e.parentElement) { const ox = getComputedStyle(e).overflowX; if (ox === 'auto' || ox === 'scroll') return true; } return false; };
    const name = (el) => `${el.tagName.toLowerCase()}.${String(el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className).slice(0, 26)}`;
    const bad = [];
    document.querySelectorAll('body *').forEach((el) => {
      const r = el.getBoundingClientRect();
      if (r.width <= 1 || r.height <= 1) return;
      if ((r.right > W + 1 || r.left < -1) && !inScroller(el, document.body)) bad.push(`${name(el)} [${Math.round(r.left)},${Math.round(r.right)}] خارج الشاشة`);
    });
    const sheet = [...document.querySelectorAll('.sheet')].pop();
    if (sheet) {
      // جسم النافذة يتمرّر رأسيًا (فيصبح overflow-x تلقائيًا أيضًا وتُعدّ محتوياته «داخل حاوية تمرير»): نفحص تمرّره الأفقي مباشرة
      for (const e of [sheet, ...sheet.querySelectorAll('.sheet-body')]) if (e.scrollWidth > e.clientWidth + 1) bad.push(`${name(e)} يتمرّر أفقيًا (${e.scrollWidth}>${e.clientWidth})`);
      const s = sheet.getBoundingClientRect();
      sheet.querySelectorAll('*').forEach((el) => {
        const r = el.getBoundingClientRect();
        if (r.width <= 1 || r.height <= 1) return;
        if ((r.right > s.right + 1 || r.left < s.left - 1) && !inScroller(el, sheet.parentElement)) bad.push(`${name(el)} [${Math.round(r.left)},${Math.round(r.right)}] خارج النافذة [${Math.round(s.left)},${Math.round(s.right)}]`);
      });
    }
    return { W, sw: document.documentElement.scrollWidth, bad: bad.slice(0, 4) };
  });
}

(async () => {
  const owner = await seed({ demo: true });
  const today = todayCairo();
  const cfg = await owner.rpc('get_config', {});
  const cN = cfg.centers.find((c) => c.name === 'سنتر النور') || cfg.centers[0];
  const gA = cfg.groups.find((g) => g.name.startsWith('الثالث')) || cfg.groups[0];
  const gC = cfg.groups.find((g) => g.name.startsWith('الأول')) || cfg.groups[1];
  await owner.rpc('ensure_sessions', { p_date: today });
  let ts = (await owner.rpc('get_today', { p_date: today })).sessions;
  for (const [g, st, en] of [[gA, '16:00', '18:00'], [gC, '17:00', '19:00']]) {
    if (!ts.find((s) => s.group_id === g.id)) await owner.rpc('add_exception', { p: { kind: 'extra', date: today, group_id: g.id, start_time: st, end_time: en } });
  }
  ts = (await owner.rpc('get_today', { p_date: today })).sessions;
  const sA = ts.find((s) => s.group_id === gA.id);
  const sC = ts.find((s) => s.group_id === gC.id);
  const roster = async (sid) => owner.rpc('session_roster', { p_session_id: sid });
  const rA = (await roster(sA.id)).rows;
  const Wlist = [...rA].filter((r) => r.code && !r.status).sort((a, b) => Number(b.balance) - Number(a.balance));   // عليهم مديونية ولم يحضروا بعد (طالب لكل عرض كي لا يتكرر حضوره)
  const G = (await roster(sC.id)).rows.find((r) => r.enrolled);                            // ضيف من مجموعة أخرى
  const stuRows = rowsOf(await owner.rpc('list_students', { p_limit: 60 }));
  const owing = [...stuRows].sort((a, b) => Number(b.balance || 0) - Number(a.balance || 0))[0];
  const gen = await owner.rpc('generate_cards', { p_start: 81001, p_count: 8 });
  const codes = gen.codes.map(String);
  const V = await owner.rpc('register_student', { p_center_id: cN.id, p_group_id: gA.id, p_name: 'ملك أسامة البحيري', p_father_phone: '01012345701', p_code: codes[0] });
  await owner.rpc('replace_card', { p_student_id: V.student_id, p_new_code: codes[1] });
  const NEWCODE = codes[3];

  const problems = [];
  let checks = 0;
  const closeSheets = async (p) => { for (let i = 0; i < 4 && (await p.locator('.sheet').count()) > 0; i++) { await p.keyboard.press('Escape'); await sleep(250); } };

  for (const [wi, w] of WIDTHS.entries()) {
    const W1 = Wlist[wi % Wlist.length];
    const L = await launch({ width: w, height: 760, scale: 1, dark: DARK });
    const p = L.page;
    await L.context.addInitScript(() => { try { localStorage.setItem('tp-cam', 'off'); } catch (e) { /* تجاهل */ } });
    p.setDefaultTimeout(8000);
    const check = async (label) => {
      await sleep(450);
      const o = await overflowOf(p);
      checks++;
      if (o.sw > o.W + 1 || o.bad.length) {
        problems.push(`${w}px ${label}: scrollWidth=${o.sw}/${o.W} ${o.bad.join(' | ')}`);
        await p.screenshot({ path: `${OUT}${w}-${label.replace(/[^a-z0-9؀-ۿ]+/gi, '_')}.png` }).catch(() => {});
      }
    };
    const step = async (label, fn) => {
      try { await fn(); await check(label); } catch (e) { problems.push(`${w}px ${label}: تعذّر تنفيذ الخطوة — ${String(e.message).split('\n')[0]}`); await p.screenshot({ path: `${OUT}${w}-ERR-${label.replace(/[^a-z0-9؀-ۿ]+/gi, '_')}.png` }).catch(() => {}); }
      await closeSheets(p);
    };
    const go = async (hash, sel) => { await p.goto(`${BASE}/index.html#${hash}`); await p.waitForSelector(sel || '.view, .app', { timeout: 12000 }); await sleep(500); };
    const btn = (name, scope) => (scope ? p.locator(scope) : p).getByRole('button', { name, exact: true }).first();
    try {
      await login(p, owner);

      // ---------------- نوافذ من الشاشات
      await step('بحث موحّد', async () => { await go('/students', '.search-trigger'); await p.click('.search-trigger'); await p.waitForSelector('.sheet input[type=search]'); await p.fill('.sheet input[type=search]', 'محمد'); await p.waitForSelector('.sheet .item'); });
      await step('اختيار السنتر', async () => { await go('/students', '.center-chip'); await p.click('.center-chip'); await p.waitForSelector('.sheet .item'); });
      await step('ملف الطالب: إجراءات', async () => { await go(`/students/${owing.id}`, '.prf-actions'); await p.click('[aria-label="المزيد من الإجراءات"]'); await p.waitForSelector('.sheet'); });
      await step('ملف الطالب: تحصيل', async () => { await go(`/students/${owing.id}`, '.prf-actions'); await btn('تحصيل', '.prf-actions').click(); await p.waitForSelector('.sheet'); });
      await step('ملف الطالب: إرسال لولي الأمر', async () => { await go(`/students/${owing.id}`, '.prf-actions'); await btn('إرسال لولي الأمر', '.prf-actions').click(); await p.waitForSelector('.sheet'); });
      await step('ملف الطالب: مستحق إضافي', async () => { await go(`/students/${owing.id}`, '.prf-actions'); await p.getByRole('tab', { name: 'الحساب' }).click(); await btn('إضافة مستحق').click(); await p.waitForSelector('.sheet'); });
      for (const item of ['تعديل البيانات', 'استبدال الكارت', 'إضافة مستحق أو خصم', 'إضافة إلى مجموعة']) {
        await step(`ملف الطالب: ${item}`, async () => { await go(`/students/${owing.id}`, '.prf-actions'); await p.click('[aria-label="المزيد من الإجراءات"]'); await p.waitForSelector('.sheet'); await p.locator('.sheet').getByText(item, { exact: true }).click(); await p.waitForSelector('.sheet .sheet-body, .sheet .stack, .sheet form, .sheet input, .sheet select', { timeout: 8000 }); });
      }
      await step('ملف الطالب: إضافة إلى مجموعة', async () => { await go(`/students/${owing.id}`, '.prf-actions'); await btn('إضافة').click(); await p.waitForSelector('.sheet'); });
      await step('الحسابات: بحث التحصيل', async () => { await go('/accounts', '.acc-quick'); await p.getByLabel('بحث عن طالب للتحصيل').fill('م'); await p.waitForSelector('.acc-quick-res .item'); });
      await step('الحسابات: نافذة التحصيل', async () => { await go('/accounts', '.acc-quick'); await p.getByLabel('بحث عن طالب للتحصيل').fill('م'); await p.locator('.acc-quick-res .item').first().click(); await p.waitForSelector('.sheet'); });
      await step('الحسابات: مستحق إضافي', async () => { await go('/accounts', '.acc-quick'); await btn('مستحق إضافي').click(); await p.waitForSelector('.sheet'); });
      await step('الحسابات: خصم/تسوية', async () => { await go('/accounts', '.acc-quick'); await btn('خصم / تسوية').click(); await p.waitForSelector('.sheet'); });
      await step('المصروفات: مصروف جديد', async () => { await go('/accounts/expenses'); await btn('مصروف جديد').click(); await p.waitForSelector('.sheet'); });
      await step('الدرجات: تقييم جديد', async () => { await go('/grades'); await btn('تقييم جديد').click(); await p.waitForSelector('.sheet'); });
      await step('الإعدادات: إضافة سنتر', async () => { await go('/more/settings/centers', '.page .btn.primary'); await btn('إضافة سنتر').click(); await p.waitForSelector('.sheet'); });
      await step('الإعدادات: تعديل سنتر', async () => { await go('/more/settings/centers', '.page .item'); await p.locator('.page .item').first().click(); await p.waitForSelector('.sheet'); });
      await step('الإعدادات: مجموعة جديدة', async () => { await go('/more/settings/groups', '.page .section-title'); await btn('مجموعة').click(); await p.waitForSelector('.sheet'); });
      await step('الإعدادات: تعديل مجموعة', async () => { await go('/more/settings/groups', '.page .item'); await p.locator('.page .item').first().click(); await p.waitForSelector('.sheet'); });
      await step('الإعدادات: إجازة أو تغيير', async () => { await go('/more/settings/exceptions', '.page .btn.primary'); await btn('إضافة إجازة أو تغيير').click(); await p.waitForSelector('.sheet'); });
      await step('الإعدادات: المساعدون', async () => { await go('/more/settings/staff', '.page .btn'); await p.locator('.page .btn.primary').first().click(); await p.waitForSelector('.sheet'); });

      // ---------------- شاشة الحصة: حالات التذكرة والنوافذ
      await go(`/session/${sA.id}`, '.ses-input');
      const inp = p.locator('.ses-input');
      const scan = async (code) => { await inp.fill(String(code)); await inp.press('Enter'); };
      const wait = (lv, re) => p.waitForFunction(([l, src]) => { const t = document.querySelector('.ses-ticket'); if (!t) return false; if (l && !t.classList.contains(l)) return false; const b = t.querySelector('.ses-band-t'); return !src || new RegExp(src).test(b ? b.innerText : ''); }, [lv, re ? re.source : ''], { timeout: 8000 });
      await step('الحصة: الشاشة الأولى', async () => { await sleep(300); });
      await step('الحصة: تذكرة خضراء بمديونية', async () => { await scan(W1.code); await wait('green', /تم تسجيل الحضور/); });
      await step('الحصة: نافذة التحصيل من التذكرة', async () => { await p.locator('.ses-actions').getByRole('button', { name: /تحصيل/ }).click(); await p.waitForSelector('.sheet'); });
      await step('الحصة: تذكرة مكرّرة', async () => { await scan(W1.code); await wait('yellow', /حضوره من قبل/); });
      await step('الحصة: كود مجهول', async () => { await scan('99999999'); await wait('red', /غير معروف/); });
      await step('الحصة: كارت ملغى', async () => { await scan(codes[0]); await wait('red', /ملغى/); });
      await step('الحصة: كارت غير مسجّل', async () => { await scan(NEWCODE); await wait('', /غير مسج/); });
      await step('الحصة: تسجيل سريع', async () => { await p.getByRole('button', { name: 'تسجيل طالب بهذا الكارت' }).click(); await p.locator('.sheet').last().getByPlaceholder('الاسم الثلاثي').waitFor(); });
      await step('الحصة: تسجيل سريع بأخطاء', async () => { await p.getByRole('button', { name: 'تسجيل طالب بهذا الكارت' }).click(); await p.locator('.sheet').last().getByPlaceholder('الاسم الثلاثي').waitFor(); await p.locator('.sheet-foot').last().getByRole('button', { name: 'تسجيل وحضور', exact: true }).click(); await p.waitForSelector('.sheet .err'); });
      if (G) await step('الحصة: ضيف يحتاج تأكيدًا', async () => { await scan(G.code); await wait('yellow', /يحتاج تأكيدك/); });
      await step('الحصة: درج الطالب', async () => { await p.locator('.ses-row').first().click(); await p.waitForSelector('.sheet'); });
      await step('الحصة: إجراءات الحصة', async () => { await p.getByRole('button', { name: 'إجراءات الحصة' }).click(); await p.waitForSelector('.sheet'); });
    } catch (e) {
      problems.push(`${w}px استثناء: ${String(e.message).split('\n')[0]}`);
    } finally {
      const errs = L.logs.filter((l) => !/Failed to load resource/.test(l));
      if (errs.length) problems.push(`${w}px سجل المتصفح: ${errs.slice(0, 3).join(' | ')}`);
      await L.browser.close();
    }
  }
  console.log(problems.length ? `✗ ${problems.length} مشكلة من ${checks} فحصًا:\n - ${problems.join('\n - ')}` : `✓ لا تجاوز أفقي في ${checks} فحصًا (نوافذ وحالات تذكرة على ${WIDTHS.join('/')}px)`);
  process.exit(problems.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
