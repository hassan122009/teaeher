# مرجع دوال قاعدة البيانات (RPC)

كل تعامل مع البيانات يتم عبر `rpc(name, args)` من `js/lib/api.js`. لا توجد استعلامات جداول مباشرة.
المصدر الحاكم هو ملفات `supabase/src/*.sql`. أمثلة حقيقية لمخرجات دوال القراءة في `docs/rpc-samples.json` (المفتاح = اسم الدالة).
لتجربة أي دالة من سطر الأوامر على بيانات تجريبية: `node dev/rpc.mjs <fn> '<json>'` (أو `--as=assistant` لمساعد مقيّد بسنتر واحد).

## قواعد عامة
- **الوسائط**: أسماء `p_*` تمامًا كما في الجدول. احذف المفتاح لاستخدام القيمة الافتراضية (لا تمرّر `null` لوسيط له قيمة افتراضية غير null).
- **الأخطاء**: `rpc` يرمي `ApiError` فيه `message` عربي جاهز للعرض و`code` برمجي (انظر القائمة أسفل). الأكواد `network` و`auth` و`forbidden` و`unexpected` يضيفها العميل.
- **التواريخ** نصوص `YYYY-MM-DD` (بتوقيت المساحة). **الأوقات** `HH:MM`. أيام الأسبوع `0=الأحد … 6=السبت`.
- **الأرقام العشرية** (المبالغ/الدرجات) تأتي أرقامًا JSON.
- **الصلاحيات**: المالك `owner` يرى كل شيء. المساعد `assistant` محصور في `allowed_centers`، لا يرى الكروت ولا سجل التدقيق ولا الدعوات، ولا يفعل عمليات "للمالك فقط".
- **الأموال**: الدوال `void_payment` `overdue_list` `daily_summary` `list_closings` `closing_preview` `payments_log` `receipt_data` `close_day` `analytics_finance` و`alert_list(p_kind='owes')` ترفض المساعد بلا `can_collect` بالخطأ `no_collect`، و`analytics_today` تُرجع `null` في حقول المبالغ (`collected` و`outstanding_*`) له. رصيد الطالب نفسه يبقى ظاهرًا في ملفه وبطاقة المسح ليعرف المساعد ما يطلبه. الواجهة لا تطلب هذه الدوال أصلًا من حساب بلا الصلاحية.
- **العمليات المتكررة الآمنة** (`checkin`, `set_homework`, `collect_payment`, `save_score`, `log_message`) تُمرَّر عبر `rpcOrQueue` من `js/lib/queue.js` لتعمل دون إنترنت.
- كل ما يُحذف "حذفًا ناعمًا" يمكن استرجاعه من المزيد ← المحذوفات (`list_trash` / `restore_item`).

## الإعدادات والمساحة
| الدالة | الوسائط | ما تفعله / ما تعيده |
|---|---|---|
| `me()` | — | `{ user_id, email, today, staff:{id,name,role,can_collect,allowed_centers}, org:{id,name,subject,logo_url,contact_phones,card_note,timezone,currency,settings} }` — `staff` و`org` = `null` لحساب بلا مساحة |
| `get_config()` | — | `{ centers[], terms[], groups[], templates[], staff[], invites[], exceptions[] }`. المجموعة: `{id,center_id,center_name,name,grade,billing_mode,session_price,monthly_price,package_sessions,package_price,next_homework,active,archived_at,term_id,student_count,schedule:[{weekday,start_time,end_time}]}`. القالب: `{id,kind,name,body,active,sort}`. المساعد لا يرى `invites` ولا `share_pct`/`rent_monthly` للسناتر (شروط المعلم المالية). محمّلة تلقائيًا في `app.get().config` ويُحدَّث بـ`refreshConfig()` بعد أي تعديل في الإعدادات |
| `create_org(p_name, p_owner_name?, p_subject?)` | | يعيد uuid المساحة (يُنشئ العام الدراسي الحالي وقوالب الرسائل السبعة) |
| `update_org(p)` | `p`: `name, subject, logo_url, contact_phones[], card_note, currency, timezone, settings{}` (يُدمج) | void |
| `save_center(p)` | `id?` (للتعديل), `name`, `address`, `share_pct` (نسبة السنتر من الإيراد %), `rent_monthly`, `sort`, `active` | uuid. خطأ `duplicate_name` |
| `delete_center(p_id)` | | void. خطأ `center_has_groups` |
| `save_group(p)` | `id?`, `center_id`, `name`, `grade`, `billing_mode` (`per_session`\|`monthly`\|`package`), `session_price`, `monthly_price`, `package_sessions`, `package_price`, `next_homework`, `active`, `schedule:[{weekday,start_time,end_time}]` (يستبدل الجدول كله) | uuid |
| `delete_group(p_id)` | | void. خطأ `group_has_students` |
| `set_group_homework(p_group_id, p_text)` | واجب الحصة القادمة | void |
| `update_staff(p_staff_id, p)` | `name, can_collect, active, allowed_centers[]` | void. خطأ `owner_locked` على حساب المالك |
| `create_invite(p_name?, p_centers[]?, p_can_collect?)` | للمالك | `{ code (8 حروف), expires_at (7 أيام) }` |
| `revoke_invite(p_id)` | | void |
| `redeem_invite(p_code, p_name?)` | يستدعيه المساعد بعد إنشاء حسابه | `{ ok:true }` أو `{ ok:false, error }` (لا يرمي عند الكود الخاطئ) |
| `save_template(p)` / `delete_template(p_id)` | `id?, kind, name, body, active` | uuid / void |
| `open_term(p_name, p_starts_on, p_ends_on?, p_carry=true)` | يفتح عامًا جديدًا ويرحّل المجموعات والطلاب | `{term_id, groups, students}` |
| `add_exception(p)` | `kind` (`cancel`\|`holiday`\|`move`\|`extra`\|`makeup`), `group_id` أو `center_id`, `date`, `new_date` (للنقل), `start_time`, `end_time`, `note` | `{ id, student_ids[], text, skipped_sessions }` — `text` جاهز لرسالة "تغيير موعد" و`student_ids` للمتأثرين. `skipped_sessions` = حصص عليها حضور لم تُلغَ تلقائيًا |
| `delete_exception(p_id)` | | void |
| `load_demo_data()` / `clear_demo_data()` | للمالك، في مساحة فارغة فقط | ملخص / void |
| `list_trash()` / `restore_item(p_entity, p_id)` | المحذوفات (للمالك) | قائمة / void |

## الحصص والحضور (وضع الحصة)
| الدالة | الوسائط | ما تعيده |
|---|---|---|
| `ensure_sessions(p_date?)` | **استدعها قبل `get_today`** — تولّد حصص اليوم من جداول المجموعات (آمنة للتكرار، تطبّق الاستثناءات). النطاق: −60…+30 يومًا | عدد الحصص الجديدة |
| `get_today(p_date?)` | قراءة فقط (لا تولّد حصصًا) | `{ date, sessions:[{id,group_id,group_name,grade,center_id,center_name,start_time,end_time,status('open'\|'closed'\|'cancelled'),kind('regular'\|'extra'\|'makeup'),price,note,expected,present,collected,next_homework}], collected_today }` |
| `session_roster(p_session_id)` | قائمة الحصة: المتوقعون + من حضر + الضيوف | `{ session:{…,billing_mode,next_homework}, rows:[{student_id,name,code,photo_url,enrolled,is_guest,student_status,attendance_id,status(null\|'present'\|'late'\|'absent'\|'excused'),homework(null\|'complete'\|'partial'\|'none'),method,scanned_at,balance}], counts:{expected,present,late,absent,excused,guests,collected} }` |
| `checkin(p_session_id, p_code?, p_student_id?, p_method='qr', p_at?, p_force=false)` | تسجيل حضور بالكود (أو بـ`p_student_id` من القائمة/البحث). `p_method`: `qr` (كاميرا) \| `code` (كتابة أو ماسح USB) \| `manual` (من القائمة أو بحث بالاسم). أي قيمة أخرى تُعامل `manual`. `p_at` وقت المسح الفعلي عند الإرسال المتأخر | `{ level:'green'\|'yellow'\|'red', result, message, student:{id,code,name,status,photo_url}, group, attendance:{id,status,homework,is_guest,scanned_at}, billed, balance, late, warnings[], last_homework:{date,status} }` — `result` ∈ `ok` \| `duplicate` (مسجّل مسبقًا) \| `needs_confirm` (+`reason`: `other_group`\|`paused`… أعد النداء بـ`p_force:true` بعد موافقة المستخدم) \| `unregistered` (كارت جديد غير مسجّل لأحد → وجّه لتسجيل طالب بالكود) \| `void_card` (كارت ملغى، +`current_code`) \| `unknown_code` \| `session_closed` \| `session_cancelled` \| `student_not_found` \| `no_input` |
| `set_homework(p_attendance_id, p_status)` | `complete`\|`partial`\|`none` | `{ok, attendance_id, homework, previous}` |
| `uncheckin(p_attendance_id)` | تراجع عن الحضور (يلغي المستحق). المساعد: خلال 15 دقيقة فقط (`undo_window`) | `{ok}` |
| `set_attendance_status(p_attendance_id, p_status)` | `present`\|`late`\|`absent`\|`excused` (بعذر: بلا مستحق) | `{ok,status,billed}` |
| `close_session(p_session_id)` | يغلق الحصة ويحوّل غير الممسوحين إلى غائبين تلقائيًا | `{ok, auto_absent, present, absent}` |
| `reopen_session(p_session_id)` | | void |
| `collect_payment(p_student_id, p_amount, p_session_id?, p_client_id?, p_note?, p_method='cash')` | تحصيل. **مرّر `p_client_id` (uuid) ثابتًا لكل محاولة** فلا يُسجَّل مرتين. يحتاج `me.staff.can_collect` | `{ ok, payment_id, receipt_no, amount, student_name, balance_after, duplicate }` |
| `void_payment(p_payment_id, p_reason?)` | إلغاء دفعة (المساعد: لإيصالاته خلال 15 دقيقة، وقبل أن يرسل إقفال ذلك اليوم وإلا `day_closed`) | `{ok, balance_after}` |

قواعد المحاسبة: حصة بالسعر `session_price` تُستحق عند الحضور (`present`/`late`) بعد تطبيق: مجاني (`is_free`) أو سعر خاص (`special_price`) أو خصم (`discount_pct`) لكل تسجيل. الاشتراك الشهري يُستحق مرة واحدة في الشهر عند أول حصة. الباقة (`package`) تُستحق عند أول حضور وتُخصم حصصها ثم تتجدد تلقائيًا. الضيف (طالب من مجموعة أخرى) يُحاسَب بسعر حصة الحصة الحالية.

## الطلاب
| الدالة | الوسائط | ما تعيده |
|---|---|---|
| `search_students(p_q, p_limit=20)` | بالاسم (يتجاهل الهمزات والتشكيل) أو الكود أو أي رقم هاتف. حتى 50 نتيجة. استعلام فارغ = `[]` (للتصفح استخدم `list_students`) | `[{id,code,name,phone,groups,center_id,center_name,status,balance,matched('code'\|'phone'\|'name'),rank}]` |
| `list_students(p_group_id?, p_center_id?, p_status?, p_owes=false, p_order='name', p_limit=60, p_offset=0)` | تصفح الطلاب بفلاتر وترقيم صفحات (حتى 200 للصفحة). `p_center_id`: مسجَّلون في السنتر أو لهم تسجيل في إحدى مجموعاته. `p_status`: `active`\|`paused`\|`withdrawn` (null = الكل). `p_order`: `name`\|`recent`\|`balance` (الأكبر مبلغًا أولًا)\|`code`. المساعد يرى طلاب سناتره فقط | `{ total, limit, offset, rows:[{id,code,name,status,photo_url,center_id,center_name,balance,joined_on,groups('أ، ب'),group_ids[]}] }` — `total` إجمالي المطابقين قبل الترقيم |
| `check_card(p_code)` | فحص كارت قبل التسجيل (عند المسح في شاشة التسجيل) | `{ state:'new'\|'used'\|'void'\|'unknown'\|'empty', code, message (عربي جاهز), student?:{id,name} }` — `student` فقط مع `used` وإن كان يحق للمستخدم رؤيته (وإلا `null`) |
| `student_profile(p_student_id)` | ملف الطالب الكامل | `{ student, enrollments[], balance, attendance:{summary,homework,rows[]}, scores[], ledger[], messages[], cards[] }` (انظر العينة) |
| `register_student(p_center_id, p_group_id, p_name, p_student_phone?, p_father_phone?, p_mother_phone?, p_code?, p_primary='father', p_photo_path?, p_special_price?, p_is_free=false, p_discount_pct=0)` | تسجيل طالب بكارت جاهز. الأسعار الخاصة للمالك فقط | `{ student_id, enrollment_id, code, name, group, center, warnings:[{type:'dup_student_phone'\|'dup_name', student_id,name,code}] }`. أخطاء: `code_used`, `code_unknown`, `invalid_phone`, `phone_required`, `invalid_name`, `center_forbidden` |
| `update_student(p_student_id, p)` | `name, student_phone, father_phone, mother_phone, primary_guardian('father'\|'mother'), photo_url (مسار Storage), notes` | `{ok}` |
| `replace_card(p_student_id, p_new_code)` | كارت بدل فاقد (القديم يُلغى فورًا) | `{ok, old_code, new_code}` |
| `enroll_student(p_student_id, p_group_id, p)` | `p`: `special_price, is_free, discount_pct, note` | uuid |
| `update_enrollment(p_enrollment_id, p)` | نفس مفاتيح `p` | void |
| `end_enrollment(p_enrollment_id)` / `move_student(p_student_id, p_from_group_id, p_to_group_id)` | | void / uuid |
| `set_student_status(p_student_id, p_status)` | **للمالك فقط.** `active`\|`paused` (يوقف تسجيلاته مؤقتًا)\|`withdrawn` (ينهي كل تسجيلاته). `active` يعيد المتوقفة فقط؛ لإرجاع منسحب سجّله في مجموعة بـ`enroll_student` | void |
| `delete_student(p_student_id)` | حذف ناعم (للمالك) | void |
| `import_students(p_rows[], p_center_id, p_group_id?, p_auto_cards=false)` | ≤500 صف `{name,student_phone,father_phone,mother_phone,code}` | `{ ok, failed, rows:[{row,ok,error?,student_id?,code?}] }` |

حالات الطالب: `active` نشط، `paused` موقوف (يحتاج تأكيدًا عند المسح)، `withdrawn` منسحب. تغيير الحالة والنقل بين المجموعات وإنهاء التسجيل وحذف الطالب للمالك فقط.

## الكروت (للمالك)
| الدالة | ما تفعله |
|---|---|
| `generate_cards(p_start?, p_count=100, p_len=5, p_random=false)` | يحجز دفعة أكواد (تسلسلية من `p_start` أو عشوائية). يعيد `{ batch, count, first, last, codes[] }`. أخطاء: `range_taken`, `range_overflow` (الأكواد تتجاوز الطول المختار), `invalid_count`, `invalid_length`, `random_exhausted` |
| `list_card_batches()` / `batch_codes(p_batch)` | سجل الدفعات وأكواد دفعة |
| `void_cards(p_codes[], p_reason?)` | يلغي كروتًا (يعيد عدد الملغى) |

## الدرجات
| الدالة | الوسائط | ما تعيده |
|---|---|---|
| `create_assessment(p_group_id, p_title, p_kind, p_total, p_date?)` | `p_kind`: `exam`\|`quiz`\|`homework`… | uuid |
| `update_assessment(p_id, p)` / `delete_assessment(p_id)` | `p`: `title,total,held_on,status` | void |
| `list_assessments(p_group_id?, p_limit=40)` | | قائمة التقييمات مع إحصاءات الرصد |
| `assessment_sheet(p_assessment_id)` | ورقة الرصد: الطلاب + الدرجات الحالية + عدّادات (`entered`,`remaining`,`absent`) | |
| `save_score(p_assessment_id, p_student_id, p_score?, p_absent=false)` | `p_score=null` يمسح الدرجة. أخطاء: `score_over_total`, `invalid_score` | `{ ok, entered, remaining, … }` |
| `assessment_results(p_assessment_id)` | | `{ stats:{count,avg,max,min}, ranking[], missing[] }` |

## الحسابات
| الدالة | ما تعيده |
|---|---|
| `overdue_list(p_center_id?, p_group_id?, p_min=0.01, p_limit=500)` | `{ rows:[{student_id,name,code,center_id,…,balance,last_payment_at,groups}], total, count }` مرتبة بالمبلغ تنازليًا؛ `total` و`count` لكل المطابقين للفلاتر (لا للصفوف المقطوعة بـ `p_limit`) |
| `payments_log(p_from?, p_to?, p_center_id?, p_limit=300)` | سجل الإيصالات |
| `daily_summary(p_date?)` | `{ total_collected, centers:[{center_id,collected,receipts,voided}] }` |
| `receipt_data(p_payment_id)` | بيانات إيصال للطباعة: `{receipt_no, amount, student, org, balance_after, …}` |
| `add_charge(p_student_id, p_amount, p_description, p_kind='extra', p_group_id?)` | مستحق إضافي (ملزمة…). `adjustment` (تسوية/خصم، مبلغ سالب) للمالك فقط → `{ok,charge_id,balance_after}` |
| `add_group_charge(p_group_id, p_amount, p_description, p_kind='extra')` | للمالك: مستحق إضافي (ملزمة/كتاب) على **كل** المسجَّلين النشطين في المجموعة دفعة واحدة | `{ ok, count, amount, total }`. أخطاء: `owner_only`, `invalid_amount`, `invalid_description`, `group_not_found` |
| `void_charge(p_charge_id, p_reason?)` | للمالك → `{ok,balance_after}` |
| `closing_preview(p_date?)` / `close_day(p_date?, p_counted?, p_note?)` / `confirm_closing(p_closing_id, p_status='confirmed')` / `list_closings(p_from?, p_to?)` | إقفال اليوم وعهدة النقد: المساعد يسلّم المبلغ المعدود، والمعلم يؤكد الاستلام (`closing_confirmed` يمنع التعديل بعدها). `list_closings` تُرجع مع كل إقفال `live_expected` (النقد الحيّ الآن لنفس اليوم) ليُنبَّه المعلم إن خالف `expected_cash` بعد الإقفال؛ وللمعلم إعادة فتح إقفال مؤكَّد بـ`confirm_closing(id,'rejected')` ليُعاد إرساله. الجدول `day_closings` ضمن Realtime |
| `add_expense(p)` / `delete_expense(p_id)` / `list_expenses(p_from?, p_to?)` | `p`: `center_id, amount, title, spent_on` (للمالك) |

## الرسائل (واتساب)
| الدالة | ما تفعله |
|---|---|
| `build_queue(p_kind, p_ref?, p_student_ids[], p_params{})` | يجهّز لكل طالب `{student_id,name,code,to_phone,guardian('father'\|'mother'\|'student'),center_id,sent,vars{…}}`. المتغيّرات العربية (`اسم_الطالب`, `المتبقي`, `الدرجة`…) تُملأ في نص القالب بـ`renderTemplate`. استخدم `openSendQueue` من `js/lib/messages.js` بدل استدعائها مباشرة |
| `log_message(p_student_id, p_kind, p_ref, p_to, p_body, p_status='sent')` | يسجّل الرسالة (يعلّم "أُرسل") |
| `message_history(p_student_id?, p_kind?, p_limit=100)` | `[{id,student_id,student_name,kind,to_phone,body,status,created_at,sent_by_name}]` |

## التحليلات والتنبيهات والتصدير
| الدالة | ما تعيده |
|---|---|
| `analytics_today(p_date?)` | ملخص اليوم: حاضرون/غائبون/المحصَّل/المتأخرات وحصص اليوم |
| `analytics_group(p_group_id, p_from?, p_to?)` | نسب الحضور والواجب ومتوسط الدرجات لمجموعة وطلابها |
| `analytics_student(p_student_id)` | `{attendance_pct, absence_streak, scores[], trend('up'\|'down'\|'flat'\|'unknown'), recent_avg, previous_avg}` |
| `analytics_finance(p_from?, p_to?, p_center_id?)` | التحصيل والمصروفات وصافي الربح (حصة السنتر والإيجار) لكل سنتر — الصافي للمالك فقط (`is_owner`) |
| `alert_list(p_kind, p_group_id?, p_center_id?, p_threshold?)` | `p_kind`: `absent2` (غاب آخر حصتين)\|`owes`\|`homework`\|`low_scores` → `{ rows:[{student_id,name,code,center_name,groups,detail,value}] }` ثم يمكن إرسال رسائل جماعية بـ`openSendQueue` |
| `export_page(p_kind, p_from?, p_to?, p_limit=1000, p_offset=0)` | للمالك: `students`\|`attendance`\|`scores`\|`payments` → مصفوفة صفوف مسطّحة للتصدير CSV |
| `audit_recent(p_entity?, p_limit=100)` | سجل التدقيق (للمالك) |

## بوابة ولي الأمر (بلا تسجيل دخول)
`portal_data(p_phone, p_code)` — متاحة للزائر (`anon`) ولا ترمي أخطاء عند الكود الخاطئ. تعيد `{ ok:true, results:[…] }` (حتى 5 طلاب بنفس الرقم والكود) أو `{ ok:false, error:'invalid' }` (رسالة واحدة عامة) أو `{ ok:false, error:'locked', retry_after:900 }` (بعد 5 محاولات خاطئة للرقم أو للكود في 15 دقيقة، أو 30 محاولة خاطئة من عنوان واحد). عنوان العميل يُؤخذ من `cf-connecting-ip` ثم `x-real-ip` ثم أول عنصر في `x-forwarded-for`؛ الحد لكل عنوان طبقة إضافية فقط (قد يُزوَّر في بعض البنى)، والحماية الأساسية هي الحدّ لكل رقم ولكل كود. تنبيه: من يعرف رقم ولي أمر يستطيع إقفال دخوله 15 دقيقة بمحاولات خاطئة — مقايضة مقصودة مقابل منع التخمين. كل عنصر في `results`: `{ teacher:{name,subject,logo_url,currency}, student:{name,code,status,center_name}, groups:[{id,name,grade,center_name,next_homework,schedule:[{weekday,day,start_time,end_time}]}], next_session, attendance:{summary:{total,present,late,absent,excused,pct}, homework:{complete,partial,none}, rows:[{date,start_time,group_name,status,homework}]}, scores:[{title,kind,held_on,group_name,score,total,absent,pct,group_avg?}], account:{charged,paid,balance,currency,recent:[{type,at,date,label,amount}]} }`. لا تعيد أي أرقام هواتف. إعداد `settings.portal_show_avg='false'` يخفي متوسط المجموعة. عينة حقيقية في `docs/rpc-samples.json`.

إعدادات المساحة المقروءة من `orgs.settings` (تُحفظ بـ`update_org({settings:{…}})`): `late_minutes` (دقائق بعد بداية الحصة لتُسجَّل "متأخر" تلقائيًا؛ 0 = معطّل) و`portal_show_avg`. وأي مفاتيح أخرى تقرؤها الواجهة وحدها (مثل `consent_line`).

## رموز الأخطاء (`ApiError.code`)
`already_enrolled` `already_staff` `assessment_not_found` `attendance_not_found` `center_forbidden` `center_has_groups` `center_not_found` `charge_not_found` `closing_confirmed` `closing_not_found` `code_required` `code_unknown` `code_used` `date_out_of_range` `duplicate_name` `enrollment_not_found` `group_has_students` `group_not_found` `invalid_amount` `invalid_billing` `invalid_count` `invalid_date` `invalid_description` `invalid_entity` `invalid_homework` `invalid_kind` `invalid_length` `invalid_method` `invalid_name` `invalid_phone` `invalid_photo` `invalid_rows` `invalid_score` `invalid_status` `invalid_template` `invalid_time` `invalid_timezone` `invalid_title` `invalid_total` `locked` `no_collect` `no_demo` `no_free_cards` `not_authenticated` `not_empty` `not_found` `not_staff` `owner_locked` `owner_only` `payment_not_found` `phone_required` `random_exhausted` `range_overflow` `range_taken` `score_over_total` `session_cancelled` `session_not_found` `staff_not_found` `student_not_found` `too_many_rows` `undo_window` + من العميل: `network` `auth` `forbidden` `missing` `unexpected` `config`.
