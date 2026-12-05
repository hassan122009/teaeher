// فحص التجاوب على أعرض الهواتف الشائعة: لا مساحة أفقية زائدة ولا عناصر خارج الشاشة (خارج الحاويات القابلة للتمرير)
// التشغيل: bash dev/up.sh && node dev/e2e/widths.cjs        (WIDTHS=320,360 لتحديد أعرض بعينها، DARK=1 للوضع الداكن)
const fs = require('fs');
const path = require('path');
const { seed, launch, login, BASE } = require('./lib.cjs');

const WIDTHS = (process.env.WIDTHS || '320,360,375,390,412').split(',').map(Number);
const DARK = process.env.DARK === '1';
const OUT = path.join(__dirname, '..', 'shots', 'widths') + path.sep;
fs.mkdirSync(OUT, { recursive: true });

const todayCairo = () => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Africa/Cairo' }).format(new Date());
const rowsOf = (r) => (Array.isArray(r) ? r : (r && r.rows) || []);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function overflowOf(page) {
  return page.evaluate(() => {
    const W = document.documentElement.clientWidth;
    const inScroller = (el) => { for (let e = el.parentElement; e && e !== document.body; e = e.parentElement) { const ox = getComputedStyle(e).overflowX; if (ox === 'auto' || ox === 'scroll') return true; } return false; };
    const bad = [];
    document.querySelectorAll('body *').forEach((el) => {
      const r = el.getBoundingClientRect();
      if (r.width <= 1 || r.height <= 1) return;
      if ((r.right > W + 1 || r.left < -1) && !inScroller(el)) bad.push(`${el.tagName.toLowerCase()}.${String(el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className).slice(0, 26)} [${Math.round(r.left)},${Math.round(r.right)}]`);
    });
    return { W, sw: document.documentElement.scrollWidth, bad: bad.slice(0, 4) };
  });
}

(async () => {
  const owner = await seed({ demo: true });
  const today = todayCairo();
  const cfg = await owner.rpc('get_config', {});
  const gA = cfg.groups.find((g) => g.name.startsWith('الثالث')) || cfg.groups[0];
  await owner.rpc('ensure_sessions', { p_date: today });
  let ts = (await owner.rpc('get_today', { p_date: today })).sessions;
  if (!ts.length) { await owner.rpc('add_exception', { p: { kind: 'extra', date: today, group_id: gA.id, start_time: '16:00', end_time: '18:00' } }); ts = (await owner.rpc('get_today', { p_date: today })).sessions; }
  const stuRows = rowsOf(await owner.rpc('list_students', { p_limit: 60 }));
  const stu = stuRows[0];
  // طالب عليه أكبر مديونية: شريط إجراءات ملفه فيه ثلاثة أزرار (إرسال/تحصيل/المزيد) وهو الأضيق تخطيطًا
  const owing = [...stuRows].sort((a, b) => Number(b.balance || 0) - Number(a.balance || 0))[0];
  const asmt = (await owner.rpc('list_assessments', {}))[0];
  const pay = (await owner.rpc('payments_log', {}));
  const payRows = rowsOf(pay.rows ? pay.rows : pay.payments ? pay.payments : pay);
  const routes = [
    '/today', `/session/${ts[0].id}`,
    '/students', '/students/new', `/students/${stu.id}`, `/students/${owing.id}`,
    '/grades', asmt && `/grades/${asmt.id}`, asmt && `/grades/${asmt.id}/results`,
    '/accounts', '/accounts/overdue', '/accounts/payments', '/accounts/closing', '/accounts/expenses', payRows[0] && `/receipt/${payRows[0].id}`,
    '/more', '/more/analytics?tab=today', '/more/analytics?tab=groups', '/more/analytics?tab=finance',
    '/more/alerts', '/more/cards', '/more/messages', '/more/print', '/more/data?tab=export', '/more/data?tab=import', '/more/data?tab=trash', '/more/data?tab=log',
    '/more/settings', ...['org', 'centers', 'groups', 'staff', 'templates', 'exceptions', 'terms', 'demo', 'appearance'].map((s) => `/more/settings/${s}`),
  ].filter(Boolean);

  const problems = [];
  let checks = 0;
  for (const w of WIDTHS) {
    const L = await launch({ width: w, height: 760, scale: 1, dark: DARK });
    try {
      await login(L.page, owner);
      for (const r of routes) {
        await L.page.goto(`${BASE}/index.html#${r}`);
        await L.page.waitForSelector('.view, .app', { timeout: 12000 });
        await sleep(700);
        const o = await overflowOf(L.page);
        checks++;
        const bad = o.sw > o.W + 1 || o.bad.length > 0;
        if (bad) {
          problems.push(`${w}px ${r}: scrollWidth=${o.sw}/${o.W} ${o.bad.join(' | ')}`);
          await L.page.screenshot({ path: `${OUT}${w}-${r.replace(/[^a-z0-9]+/gi, '_')}.png` }).catch(() => {});
        }
      }
    } finally {
      const errs = L.logs.filter((l) => !/Failed to load resource/.test(l));
      if (errs.length) problems.push(`${w}px سجل المتصفح: ${errs.slice(0, 3).join(' | ')}`);
      await L.browser.close();
    }
  }
  console.log(problems.length ? `✗ ${problems.length} مشكلة من ${checks} فحصًا:\n - ${problems.join('\n - ')}` : `✓ لا تجاوز أفقي في ${checks} فحصًا (${routes.length} شاشة × ${WIDTHS.length} أعرض: ${WIDTHS.join('/')})`);
  process.exit(problems.length ? 1 : 0);
})().catch((e) => { console.error('FATAL', e); process.exit(2); });
