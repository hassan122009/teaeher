// عامل الخدمة: يجعل المنصة تعمل بعد أول تحميل حتى دون إنترنت (الملفات الثابتة فقط).
// بيانات Supabase (REST/Auth/Storage/Realtime) لا تُخزَّن هنا أبدًا: حفظ العمليات دون اتصال يتم في طابور التطبيق نفسه.
// قائمة PRECACHE تُولَّد تلقائيًا عند التعبئة (dev/build.mjs).
const VERSION = 'tp-bb3addd704';
const PRECACHE = ["./","css/accounts.css","css/app.css","css/cards.css","css/grades.css","css/more.css","css/portal.css","css/session.css","css/settings.css","css/students.css","icons/icon-192.png","icons/icon-512.png","icons/icon-maskable-512.png","icons/icon.svg","index.html","js/auth.js","js/lib/api.js","js/lib/cardgen.js","js/lib/charts.js","js/lib/collect.js","js/lib/fmt.js","js/lib/icons.js","js/lib/kit.js","js/lib/labels.js","js/lib/loader.js","js/lib/messages.js","js/lib/queue.js","js/lib/router.js","js/lib/scan.js","js/lib/search.js","js/lib/sound.js","js/lib/store.js","js/lib/ui.js","js/lib/xlsx.js","js/main.js","js/portal.js","js/routes.js","js/shell.js","js/views/acc-parts.js","js/views/accounts.js","js/views/alerts.js","js/views/analytics.js","js/views/cards.js","js/views/closing.js","js/views/data-tools.js","js/views/expenses.js","js/views/grade-results.js","js/views/grade-sheet.js","js/views/grades.js","js/views/message-log.js","js/views/more.js","js/views/overdue.js","js/views/payments.js","js/views/print-sheets.js","js/views/receipt.js","js/views/register.js","js/views/ses-parts.js","js/views/ses-ticket.js","js/views/session.js","js/views/set-forms.js","js/views/set-more.js","js/views/set-org.js","js/views/set-staff.js","js/views/settings.js","js/views/setup.js","js/views/stu-forms.js","js/views/student-profile.js","js/views/students.js","js/views/today.js","manifest.webmanifest","portal.html","vendor/fonts/ibm-plex-sans-arabic-arabic-400-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-arabic-500-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-arabic-600-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-arabic-700-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-latin-400-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-latin-500-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-latin-600-normal.woff2","vendor/fonts/ibm-plex-sans-arabic-latin-700-normal.woff2","vendor/htm.mjs","vendor/jspdf.min.js","vendor/jsqr.js","vendor/preact-hooks.mjs","vendor/preact.mjs","vendor/qrcode.js","vendor/supabase.js","config.js"];
const API = /\/(rest|auth|storage|realtime|functions)\/v1\//;

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(VERSION).then((c) => c.addAll(PRECACHE.map((u) => new Request(u, { cache: 'reload' }))).catch(() => {})).then(() => self.skipWaiting()));
});
self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== VERSION).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== location.origin || API.test(url.pathname)) return;
  // استراتيجية: الأحدث من الشبكة إن وُجدت، وإلا النسخة المحفوظة (تبقى المنصة تعمل دون اتصال)
  e.respondWith((async () => {
    const cache = await caches.open(VERSION);
    try {
      const fresh = await fetch(req);
      if (fresh && fresh.ok) cache.put(req, fresh.clone());
      return fresh;
    } catch {
      const hit = await cache.match(req, { ignoreSearch: true });
      if (hit) return hit;
      if (req.mode === 'navigate') { const idx = await cache.match('index.html') || await cache.match('./'); if (idx) return idx; }
      throw new Error('offline');
    }
  })());
});
