# دليل الواجهة (للمطوّرين)

منصة المعلم: تطبيق ويب عربي RTL للجوال أولًا، بلا خادم خاص. الواجهة = Preact + htm (بدون بناء/Bundler) تُحمَّل كوحدات ES مباشرة، والبيانات كلها عبر دوال RPC في Supabase (`docs/RPC.md`).

## 1) التشغيل والاختبار محليًا
```bash
cd /home/claude/platform/dev
./up.sh                  # Postgres 16 على 127.0.0.1:54329 + يشغّل القاعدة والبوابة إن لم تكونا تعملان (آمن للتكرار): http://127.0.0.1:8787 يخدم التطبيق ويحاكي Supabase
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8787/     # 200 = يعمل
```
`./db.sh reset` يعيد بناء قاعدة الاختبار المحلية من `supabase/src/*.sql` (يستخدمه اختبار قاعدة البيانات)، فلا تشغّله أثناء عمل اختبار متصفح. كل اختبار ينشئ حسابه ومساحته الخاصة (`seed()` أدناه) فلا تتعارض الاختبارات.

تجربة دالة سريعة: `node dev/rpc.mjs get_today` · `node dev/rpc.mjs search_students '{"p_q":"احمد"}'` · `--as=assistant` لمساعد مقيّد بسنتر واحد.

### اختبار المتصفح (Playwright)
```js
// ملف .cjs داخل dev/e2e/ (مثال: dev/e2e/session.cjs) — شغّله بـ: node dev/e2e/session.cjs
const { seed, launch, login, BASE } = require('./lib.cjs');
(async () => {
  const user = await seed({ demo: true });                    // حساب جديد + مساحة + بيانات تجريبية (طلاب/مجموعات/حصص)
  const { browser, page, logs } = await launch({ width: 390, height: 844 });   // 1280×800 للمكتب، dark:true للداكن
  await login(page, user);
  await page.goto(BASE + '/index.html#/today');
  await page.screenshot({ path: 'dev/shots/<area>/today.png' });
  console.log(logs);                                           // يجب أن تكون فارغة (لا أخطاء/تحذيرات كونسول)
  await browser.close();
})();
```
- `user.rpc('ensure_sessions', {...})` يستدعي أي دالة بهوية المالك لتجهيز حالات اختبار (مثلًا إنشاء تقييم أو فتح حصة).
- الكاميرا: `launch({permissions:['camera']})` يعطي كاميرا وهمية. لمحاكاة قارئ USB اكتب الكود ثم `Enter` في الحقل.
- لقطات الشاشة تُحفظ في `dev/shots/<مجالك>/` وتُراجَع بصريًا بأداة `Read` (حجم 390 للجوال و1280 للمكتب، فاتح وداكن عند الحاجة).
- بدون اتصال: `context.setOffline(true)` (انظر `dev/e2e/session-flow.cjs` و`dev/e2e/dist-smoke.cjs` للأمثلة).

## 2) هيكل الملفات
```
index.html  config.js  manifest.webmanifest  sw.js  portal.html (بوابة ولي الأمر)
css/app.css            نظام التصميم المشترك
css/<view>.css         ملف أنماط لكل مجال
js/main.js shell.js auth.js routes.js        الإقلاع والهيكل والمسارات
js/lib/*.js            المكتبة المشتركة 
js/views/*.js          الشاشات
js/portal.js           بوابة ولي الأمر
vendor/                مكتبات جاهزة (supabase, preact, htm, jsqr, qrcode, jspdf, الخطوط)
supabase/src/*.sql     مخطط القاعدة والدوال (مرجع فقط)
docs/RPC.md rpc-samples.json FRONTEND.md
```
المسارات في `js/routes.js` (hash router: `#/students/123?tab=attendance`). الشاشة = وحدة `export default function View({ params, query })`. شاشات الحصة تعمل في وضع `immersive` (بلا شريط علوي/سفلي).

## 3) عقد الشاشة
```js
import { html, useState, useEffect, useMemo, useRef } from '../lib/kit.js';
import { PageHead, Button, Item, Empty, Loading, ErrorBox, useAsync, toast, showError, openSheet } from '../lib/ui.js';
import { rpc } from '../lib/api.js';

export default function View({ params, query }) {
  const { data, error, loading, reload, refresh } = useAsync(() => rpc('get_today', {}), []);
  if (loading) return html`<div class="page"><${Loading} /></div>`;
  if (error) return html`<div class="page"><${ErrorBox} error=${error} onRetry=${reload} /></div>`;
  return html`<div class="page">…</div>`;
}
```
- الغلاف `.page` (أو `.page.wide` للجداول والشاشات الكبيرة). العناوين بـ`PageHead({ title, back, backTo, actions, sub })`.
- **فلتر السنتر**: `const centerId = useApp((s) => s.centerId)` (null = كل السناتر). التزم به في القوائم (مجموعات/طلاب/حصص) وأدخله في deps التحميل.
- **الإعدادات** في `useApp((s) => s.config)` (centers, groups, terms, templates, staff, invites, exceptions). بعد أي تعديل إعدادات: `await refreshConfig()` من `lib/api.js`.
- **الصلاحيات**: `isOwner()` و`canCollect()` من `lib/store.js`. أخفِ ما هو للمالك فقط عن المساعد (والخادم يرفضه على أي حال برسالة عربية).
- **أخطاء الإجراءات**: `try { await rpc(...) } catch (e) { showError(e) }` — الرسالة عربية جاهزة. أخطاء التحميل: `ErrorBox` مع إعادة المحاولة. الحالات الفارغة: `Empty` مع زر لإجراء مفيد.
- **التحديث اللحظي** للشاشات التي تعرض بيانات حية: `useLiveRefresh(refresh, { tables: ['attendance','payments'] })`. Realtime مجرد إشارة؛ والاستطلاع الدوري احتياطي.
- لا تستعلم الجداول مباشرة ولا تستخدم `sb.from`. كل شيء `rpc()`.
- `localStorage` فقط لتفضيلات الجهاز (داخل try/catch) مثل آخر فلتر أو إعداد الصوت.

## 4) المكتبة المشتركة (`js/lib`)
| الملف | أهم ما فيه |
|---|---|
| `kit.js` | `html, h, Fragment, useState, useEffect, useLayoutEffect, useRef, useMemo, useCallback, useContext, useReducer, useId, useErrorBoundary, createContext` — استورد منه فقط |
| `store.js` | `app` (store: `phase, me, config, centerId, online, queueCount, theme`) · `useApp(selector)` · `isOwner() canCollect() currency() orgId()` · `setCenter(id)` · `useCenters()` · `createStore/useStore` |
| `api.js` | `rpc(name,args)` · `ApiError{message,code}` · `isNetworkError(e)` · `refreshConfig()` · `uploadPhoto(fileOrBlob,key)` → مسار Storage · `photoUrl(path)` → رابط مؤقت (async) · `compressImage(file)` · `subscribeChanges(tables,cb)` · `authApi` |
| `queue.js` | `rpcOrQueue(fn,args,label)` → `{queued,data,itemId}` · `ref(itemId,'attendance.id')` لعملية تعتمد على نتيجة سابقة في الطابور · `queue.count()/list()/flush()` |
| `ui.js` | مكوّنات: `Icon Button Field Input Textarea Select Switch Check Segmented Chips SearchBox Badge Dot Spinner Loading Skeleton SkeletonList Money Stat Callout Empty ErrorBox Avatar Item Tabs PageHead` · طبقات: `openSheet(Comp,{title,size:'sm|md|lg|full',kind:'sheet|drawer',props,dismissable})` → Promise بقيمة `close(value)` · `closeAllOverlays` · `confirmDialog alertDialog promptDialog` · `toast(msg,{kind,ms,action})` + `toast.ok/warn/error` · `showError(e)` · خُطّافات: `useAsync useDebounced useLiveRefresh useInterval useHotkeys` |
| `fmt.js` | `num money pct` · تواريخ ISO: `todayISO addDays dayName dateLong dateFull dateShort dateNum relDay timeAr timeRange ago timeOfTs parseISO toISO` · `phoneFmt waNumber waLink telLink` · `initials plural renderTemplate normalizeText uuid toLatin` · `downloadBlob toCSV downloadCSV` |
| `router.js` | `navigate(path,{replace})` · `back(fallback)` · `href(path,query)` (للروابط `<a href=${href('/students/1')}>`) · `useRoute()` · `match` |
| `search.js` | `openSearch(initialText)` (البحث الموحّد: اسم/كود/أي هاتف) |
| `messages.js` | `openSendQueue({ kind, ref, studentIds, params, pickKind, title })` → عدد من أُرسلت لهم · `portalUrl()` |
| `collect.js` | `openCollect({ student:{id,name,code}, balance, sessionId })` → نتيجة التحصيل أو `{queued:true}` |
| `scan.js` | `createScanner(videoEl, onCode, opts)` → `{start,stop,torch}` · `cameraAvailable()` · `cameraErrorMessage(e)` · `codeFromQR(raw)` |
| `sound.js` | `beep('ok'|'warn'|'bad'|'tick')` · `isSoundOn() setSoundOn()` · `unlockAudio()` |
| `labels.js` | **مسميات موحّدة** لكل القيم الثابتة — استخدمها دائمًا بدل كتابة نصوص يدوية: `ATT` (حاضر/متأخر/غائب/بعذر) · `HW` (كامل/ناقص/مش معمول) · `STUDENT_STATUS SESSION_STATUS SESSION_KIND EXCEPTION_KIND BILLING ASSESS_KIND MSG_KIND PAY_METHOD CHARGE_KIND CARD_STATUS GUARDIAN ROLE` (كل عنصر `{label,kind}` أو نص) · `balanceInfo(balance)` → `{kind,owes,label:'عليه 480 ج'\|'مدفوع بالكامل'\|'له 50 ج'}` · `label(map,key)` |
| `loader.js` | `loadJsPDF() loadQRCode() loadJsQR()` (تحميل كسول) · `vendor(file)` |
| `icons.js` | أسماء الأيقونات: today students grades accounts more search plus minus check x back forward chev chev-start chev-down chev-up qr camera keyboard undo phone chat print download upload trash edit settings bell alert info clock calendar book card image user-plus user refresh wifi-off filter send star flag moon sun logout lock key copy eye file chart trend swap receipt percent gift home list link volume volume-off flash move pause play cash building shield database history tag mail warning check-circle x-circle dots-v scan |

أنواع قوالب الرسائل (`kind`): `welcome absent late_payment grade monthly schedule_change homework`.

## 5) نظام التصميم (`css/app.css`)
اتجاه "دفتر التحضير المعاصر": ورق محايد `--paper`، حبر `--ink`، لون العلامة الأزرق `--brand`. **ألوان الحالة محجوزة للمعنى**: أخضر `--ok` = تمام، كهرماني `--warn` = انتبه، أحمر `--bad` = قف. لا تستخدمها للزينة.

مفردات الأصناف الجاهزة (استخدمها قبل ابتكار جديد):
- **تخطيط**: `.page .page.wide .stack .stack-sm .stack-lg .row .row.between .row.wrap .grow .grid-2 .grid-3 .sep .section-title`
- **نص**: `.h1 .h2 .h3 .muted .faint .small .tiny .num .ltr .strong .t-ok .t-warn .t-bad .t-brand .ellipsis`
- **أزرار**: `.btn` + (`.primary .ok .warn .bad .ghost .quiet`) + (`.sm .lg .block .icon`) — الأفضل مكوّن `Button`
- **حقول**: `.field` (label + `.input/.select/.textarea`) · `.hint .err` · `.switch .segmented .chips .chip.on .check .input-group .search-box`
- **قوائم**: `.list > .item (.tap) > .item-main (.item-title .item-sub) + .item-end` — الأفضل مكوّن `Item`
- **أسطح**: `.card .panel .callout (.info .ok .warn .bad)`
- **شارات**: `.badge (.ok .warn .bad .brand .mute) .dot .avatar`
- **جداول**: `.tbl-wrap > .tbl`
- **تبويبات**: `.tabs > .tab.on` — الأفضل مكوّن `Tabs`
- **طبقات**: `.sheet-body` و`.sheet-foot` داخل `openSheet` (الأزرار في `.sheet-foot`، الإجراء الرئيسي آخرًا)
- **حالات**: `.empty .skeleton .spin .stat .loading-center`

قواعد إضافية:
- أنماط شاشتك في ملف CSS الذي تملكه فقط، بأصناف تبدأ ببادئة مجالك (`.ses-…`, `.stu-…`, `.grd-…`, `.acc-…`, `.mor-…`, `.set-…`, `.crd-…`, `.ptl-…`). **استخدم المتغيّرات فقط** (`var(--surface)`, `var(--line)`, `var(--r-md)`…) ولا ألوانًا ثابتة، فيعمل الوضع الداكن تلقائيًا.
- خصائص **منطقية** للـRTL: `margin-inline-start`, `padding-inline`, `inset-inline-end`, `text-align: start`… لا `left/right`.
- الأرقام: لاتينية دائمًا. أضف `.num` لأي رقم يُعرض، و`.ltr` للهاتف والكود. حقول الكود/الهاتف/المبلغ بـ`<Input digits ltr>` فتتحوّل الأرقام العربية تلقائيًا.
- أهداف اللمس ≥ 44px. زر رئيسي واحد في كل مقطع. النماذج في ورقة سفلية (`openSheet`). الحذف/الإلغاء بتأكيد `confirmDialog({danger:true})`.
- **لا إيموجي** في الواجهة؛ استخدم `Icon`. لا ألوان إضافية ولا تدرّجات ولا ظلال ثقيلة. الجرأة البصرية تُصرف في مكان واحد لكل شاشة (في وضع الحصة: بطاقة نتيجة المسح).
- حركة قليلة ومعبّرة فقط (استجابة لفعل المستخدم). `prefers-reduced-motion` محترم عالميًا.
- الشاشات الكبيرة (≥ 960px): يظهر شريط جانبي بدل الشريط السفلي؛ صمّم الشاشة لتتسع (أعمدة/جداول) دون كسر الجوال.

## 6) نصوص الواجهة (عربي)
عربية بسيطة وواضحة بصيغة المخاطَب؛ أفعال مباشرة ("احفظ"، "أضف طالبًا"، "تسجيل الحضور"). الزر يصف ما سيحدث، وتكرر نفس الكلمة في التوست ("حفظ" ← "تم الحفظ"). الأخطاء تقول ما حدث وكيف يُصلَح، بلا اعتذار. الفراغ دعوة لفعل ("لا يوجد طلاب بعد — أضف أول طالب"). لا شرح لآلية النظام للمستخدم. استخدم مصطلحات المعلم: سنتر، مجموعة، حصة، كارت، واجب، تحصيل، متأخرات، ولي الأمر.

## 7) العمل دون اتصال
- العمليات الآمنة المتكررة (`checkin`, `set_homework`, `collect_payment` بـ`p_client_id`, `save_score`, `log_message`) تمر عبر `rpcOrQueue`. إن رجعت `queued:true` فاعرضها بحالة "محفوظ على الجهاز — سيُرسل عند عودة الاتصال" (كهرماني) وليس نجاحًا كاملًا، وحدّث الواجهة تفاؤليًا.
- كل ما عداها عبر `rpc` ويعرض خطأ الشبكة العربي عند الانقطاع.
- بيانات `me/config` مخزّنة للإقلاع بلا إنترنت؛ شاشة الحصة (`session_roster`) يجب أن تحتفظ بآخر قائمة محمّلة وتعمل عليها محليًا عند الانقطاع.

## 8) معايير الجودة عند إضافة شاشة أو تعديلها
1. تعمل على 360 و390 (جوال) و1280 (مكتب)، فاتح وداكن، بلا تمرير أفقي (`node dev/e2e/widths.cjs` يفحص 35 شاشة على 320/360/375/390/412).
2. لا أخطاء/تحذيرات في الكونسول أثناء السيناريوهات (`logs` فارغة).
3. كل حقل له `label`، وأزرار الأيقونات لها `aria-label`، والتركيز مرئي، والتنقل بلوحة المفاتيح ممكن.
4. كل حالة: تحميل (Skeleton/Loading)، فارغ (Empty)، خطأ (ErrorBox/توست)، نجاح.
5. الصلاحيات تُفرض في الخادم دائمًا؛ إخفاء الزر في الواجهة للراحة فقط. المساعد بلا `can_collect` لا يطلب أي دالة مالية أصلًا (تظهر له شاشة مقفلة).
6. أي دالة جديدة في قاعدة البيانات: تحقّق من `org_id` (والمركز للمساعد) في **كل** جملة `update/delete` تعتمد على معرّف من الطلب، ثم شغّل `dev/tests/isolation.test.mjs` فهو يستدعي كل الدوال بمعرّفات مساحة أخرى ويكشف أي تسرب أو تعديل.
7. جرّب السيناريو الأساسي بـPlaywright مقابل `dev/up.sh` وراجع اللقطات بصريًا.

## 9) خريطة الملفات حسب المجال
| المجال | الملفات |
|---|---|
| الحصة | `js/views/today.js` `js/views/session.js` `ses-parts.js` `ses-ticket.js` `css/session.css` |
| الطلاب | `js/views/students.js` `register.js` `student-profile.js` `message-log.js` `stu-forms.js` `css/students.css` |
| الدرجات والحسابات | `js/views/grades.js` `grade-sheet.js` `grade-results.js` `accounts.js` `acc-parts.js` `overdue.js` `payments.js` `closing.js` `receipt.js` `expenses.js` `css/grades.css` `css/accounts.css` |
| المزيد والتحليلات والبوابة | `js/views/more.js` `analytics.js` `alerts.js` `print-sheets.js` `data-tools.js` `css/more.css` + `portal.html` `js/portal.js` `css/portal.css` |
| الكروت والإعدادات | `js/views/cards.js` `settings.js` `set-*.js` `setup.js` `css/cards.css` `css/settings.css` `js/lib/cardgen.js` |
