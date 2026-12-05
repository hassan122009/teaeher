-- ============================================================================
-- منصة المعلم — المخطط الكامل لقاعدة بيانات Supabase (مولَّد: لا تعدّله يدويًا؛ المصدر في supabase/src)
-- التشغيل: Supabase → SQL Editor → الصق هذا الملف كله → Run.   آمن للتكرار على قاعدة جديدة فقط.
-- يحتوي: 01_base.sql · 02_security.sql · 03_config.sql · 04_attendance.sql · 05_students.sql · 06_grades_accounts.sql · 07_analytics_messages.sql · 08_admin_portal.sql · 10_lists.sql · 99_grants.sql
-- ============================================================================

-- >>>>>>>>>> 01_base.sql
-- ============================================================================
-- 01_base.sql — الإضافات والدوال المساعدة والجداول
-- منصة إدارة الطلاب للمعلمين (واجهة ويب + Supabase)
-- ============================================================================

create extension if not exists pg_trgm with schema extensions;

-- مخطط خاص بالدوال الداخلية (غير معروض عبر الـ API)
create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- دوال النصوص والأرقام
-- ---------------------------------------------------------------------------

-- تحويل الأرقام العربية/الفارسية إلى لاتينية
create or replace function app.norm_digits(t text) returns text
language sql immutable parallel safe as $$
  select translate(coalesce(t, ''), '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789')
$$;

-- توحيد النص العربي للبحث: إزالة التشكيل والتطويل وتوحيد الهمزات والياء والتاء المربوطة
create or replace function app.norm_ar(t text) returns text
language sql immutable parallel safe as $$
  select btrim(regexp_replace(
           translate(
             regexp_replace(lower(app.norm_digits(t)), '[ً-ٰٟـ]', '', 'g'),
             'أإآٱىةؤئ', 'اااايهوي'),
           '\s+', ' ', 'g'))
$$;

-- توحيد رقم الهاتف: يعيد NULL إن كان الرقم غير صالح.
-- الأرقام المصرية المحمولة تُخزَّن بصيغة 01xxxxxxxxx، والدولية بصيغة +<رمز الدولة><الرقم>
create or replace function app.norm_phone(t text) returns text
language plpgsql immutable parallel safe as $$
declare d text;
begin
  if t is null then return null; end if;
  d := app.norm_digits(t);
  d := regexp_replace(d, '[\s\-\(\)\.‎‏‪-‮]', '', 'g');
  if d = '' then return null; end if;
  if left(d, 1) = '+' then
    d := '+' || regexp_replace(substr(d, 2), '\D', '', 'g');
    if d ~ '^\+201[0125][0-9]{8}$' then return '0' || substr(d, 4); end if;
    if d ~ '^\+[1-9][0-9]{7,14}$' then return d; end if;
    return null;
  end if;
  d := regexp_replace(d, '\D', '', 'g');
  if d ~ '^00[1-9][0-9]{7,14}$' then return app.norm_phone('+' || substr(d, 3)); end if;
  if d ~ '^201[0125][0-9]{8}$' then return '0' || substr(d, 3); end if;
  if d ~ '^01[0125][0-9]{8}$' then return d; end if;
  if d ~ '^0[2-9][0-9]{7,9}$' then return d; end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- المؤسسة (مساحة المعلم) والموظفون
-- ---------------------------------------------------------------------------

create table public.orgs (
  id            uuid primary key default gen_random_uuid(),
  name          text not null check (length(btrim(name)) between 2 and 120),
  subject       text,
  logo_url      text,
  contact_phones text[] not null default '{}',
  card_note     text not null default 'في حال فقد الكارت بلّغ المعلم',
  timezone      text not null default 'Africa/Cairo',
  currency      text not null default 'ج',
  settings      jsonb not null default '{}'::jsonb,
  created_by    uuid,
  created_at    timestamptz not null default now()
);

create table public.staff (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.orgs (id) on delete cascade,
  user_id         uuid not null references auth.users (id) on delete cascade,
  name            text not null,
  role            text not null check (role in ('owner', 'assistant')),
  allowed_centers uuid[] not null default '{}',
  can_collect     boolean not null default true,
  active          boolean not null default true,
  created_at      timestamptz not null default now(),
  unique (org_id, id),
  unique (user_id)
);
create unique index staff_one_owner on public.staff (org_id) where role = 'owner';

create table public.invites (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.orgs (id) on delete cascade,
  code            text not null unique,
  name            text,
  allowed_centers uuid[] not null default '{}',
  can_collect     boolean not null default true,
  created_by      uuid,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null default (now() + interval '7 days'),
  used_by         uuid,
  used_at         timestamptz,
  revoked_at      timestamptz
);
create index invites_org_idx on public.invites (org_id);

-- ---------------------------------------------------------------------------
-- السناتر والأعوام الدراسية والمجموعات والجدول
-- ---------------------------------------------------------------------------

create table public.centers (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.orgs (id) on delete cascade,
  name         text not null check (length(btrim(name)) > 0),
  address      text,
  share_pct    numeric(5,2) not null default 0 check (share_pct between 0 and 100),
  rent_monthly numeric(10,2) not null default 0 check (rent_monthly >= 0),
  sort         int not null default 0,
  active       boolean not null default true,
  deleted_at   timestamptz,
  created_at   timestamptz not null default now(),
  unique (org_id, id)
);
create unique index centers_name_uq on public.centers (org_id, lower(name)) where deleted_at is null;

create table public.terms (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  name       text not null,
  starts_on  date not null,
  ends_on    date,
  status     text not null default 'active' check (status in ('active', 'archived')),
  created_at timestamptz not null default now(),
  unique (org_id, id)
);
create unique index terms_one_active on public.terms (org_id) where status = 'active';

create table public.groups (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.orgs (id) on delete cascade,
  center_id        uuid not null,
  term_id          uuid,
  name             text not null check (length(btrim(name)) > 0),
  grade            text,
  session_price    numeric(10,2) not null default 0 check (session_price >= 0),
  billing_mode     text not null default 'per_session' check (billing_mode in ('per_session', 'monthly', 'package')),
  monthly_price    numeric(10,2) not null default 0 check (monthly_price >= 0),
  package_sessions int not null default 8 check (package_sessions > 0),
  package_price    numeric(10,2) not null default 0 check (package_price >= 0),
  next_homework    text,
  active           boolean not null default true,
  archived_at      timestamptz,
  deleted_at       timestamptz,
  created_at       timestamptz not null default now(),
  unique (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id),
  foreign key (org_id, term_id) references public.terms (org_id, id)
);
create index groups_center_idx on public.groups (org_id, center_id);

create table public.group_schedule (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  group_id   uuid not null,
  center_id  uuid not null,
  weekday    smallint not null check (weekday between 0 and 6),  -- 0=الأحد ... 6=السبت (مثل extract(dow))
  start_time time not null,
  end_time   time not null,
  check (end_time > start_time),
  unique (group_id, weekday, start_time),
  foreign key (org_id, group_id) references public.groups (org_id, id) on delete cascade,
  foreign key (org_id, center_id) references public.centers (org_id, id)
);

-- استثناءات الجدول: إلغاء / إجازة / نقل / حصة إضافية / حصة تعويضية
create table public.session_exceptions (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  group_id   uuid,                      -- NULL = كل المجموعات (إجازة عامة)
  center_id  uuid,                      -- NULL = كل السناتر
  kind       text not null check (kind in ('cancel', 'holiday', 'move', 'extra', 'makeup')),
  date       date not null,             -- التاريخ الأصلي (أو تاريخ الحصة الإضافية)
  new_date   date,                      -- للنقل
  start_time time,
  end_time   time,
  note       text,
  created_by uuid,
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  unique (org_id, id),
  foreign key (org_id, group_id) references public.groups (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id),
  check (kind <> 'move' or (new_date is not null and start_time is not null and end_time is not null)),
  check (kind not in ('extra', 'makeup') or (group_id is not null and start_time is not null and end_time is not null))
);
create index session_exceptions_idx on public.session_exceptions (org_id, date) where deleted_at is null;

-- ---------------------------------------------------------------------------
-- الطلاب والكروت والتسجيل في المجموعات
-- ---------------------------------------------------------------------------

create table public.students (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.orgs (id) on delete cascade,
  center_id        uuid not null,
  code             text not null,
  name             text not null check (length(btrim(name)) >= 2),
  search_name      text not null default '',
  student_phone    text,
  father_phone     text,
  mother_phone     text,
  primary_guardian text not null default 'father' check (primary_guardian in ('father', 'mother')),
  status           text not null default 'active' check (status in ('active', 'paused', 'withdrawn')),
  photo_url        text,                -- مسار الصورة داخل Supabase Storage (bucket: student-photos)
  notes            text,
  joined_on        date not null default current_date,
  created_by       uuid,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz,
  unique (org_id, id),
  unique (org_id, code),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create index students_center_idx   on public.students (org_id, center_id) where deleted_at is null;
create index students_name_trgm    on public.students using gin (search_name extensions.gin_trgm_ops);
create index students_sphone_idx   on public.students (org_id, student_phone);
create index students_fphone_idx   on public.students (org_id, father_phone);
create index students_mphone_idx   on public.students (org_id, mother_phone);
-- بوابة الطالب تبحث بالرقم والكود دون معرفة المعلم
create index students_portal_idx   on public.students (code) where deleted_at is null;

create table public.cards (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  code       text not null check (code ~ '^[0-9]{4,8}$'),
  batch      int not null default 1,
  status     text not null default 'new' check (status in ('new', 'used', 'void')),
  student_id uuid,
  created_at timestamptz not null default now(),
  used_at    timestamptz,
  voided_at  timestamptz,
  void_reason text,
  unique (org_id, code),
  foreign key (org_id, student_id) references public.students (org_id, id)
);
create index cards_batch_idx on public.cards (org_id, batch);
create index cards_student_idx on public.cards (student_id);

alter table public.students
  add constraint students_card_fk foreign key (org_id, code) references public.cards (org_id, code);

create table public.enrollments (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.orgs (id) on delete cascade,
  student_id    uuid not null,
  group_id      uuid not null,
  center_id     uuid not null,
  status        text not null default 'active' check (status in ('active', 'paused', 'ended')),
  starts_on     date not null default current_date,
  ends_on       date,
  special_price numeric(10,2) check (special_price >= 0),
  is_free       boolean not null default false,
  discount_pct  numeric(5,2) not null default 0 check (discount_pct between 0 and 100),
  pkg_remaining int not null default 0 check (pkg_remaining >= 0),
  note          text,
  created_at    timestamptz not null default now(),
  unique (org_id, id),
  foreign key (org_id, student_id) references public.students (org_id, id),
  foreign key (org_id, group_id) references public.groups (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create unique index enrollments_live_uq on public.enrollments (student_id, group_id) where status <> 'ended';
create index enrollments_group_idx on public.enrollments (group_id) where status = 'active';
create index enrollments_student_idx on public.enrollments (student_id);

-- ---------------------------------------------------------------------------
-- الحصص والحضور
-- ---------------------------------------------------------------------------

create table public.sessions (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.orgs (id) on delete cascade,
  group_id     uuid not null,
  center_id    uuid not null,
  session_date date not null,
  start_time   time not null,
  end_time     time not null,
  price        numeric(10,2) not null default 0,
  kind         text not null default 'regular' check (kind in ('regular', 'extra', 'makeup')),
  status       text not null default 'open' check (status in ('open', 'closed', 'cancelled')),
  note         text,
  closed_at    timestamptz,
  closed_by    uuid,
  created_at   timestamptz not null default now(),
  unique (org_id, id),
  unique (group_id, session_date, start_time),
  foreign key (org_id, group_id) references public.groups (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create index sessions_date_idx on public.sessions (org_id, session_date);

create table public.attendance (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.orgs (id) on delete cascade,
  session_id   uuid not null,
  student_id   uuid not null,
  group_id     uuid not null,
  center_id    uuid not null,
  status       text not null default 'present' check (status in ('present', 'late', 'absent', 'excused')),
  scanned_at   timestamptz,
  method       text not null default 'qr' check (method in ('qr', 'code', 'manual', 'auto')),
  homework     text check (homework in ('complete', 'partial', 'none')),
  homework_at  timestamptz,
  is_guest     boolean not null default false,
  charge_id    uuid,
  consumed_pkg boolean not null default false,
  note         text,
  created_by   uuid,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  unique (org_id, id),
  foreign key (org_id, session_id) references public.sessions (org_id, id),
  foreign key (org_id, student_id) references public.students (org_id, id),
  foreign key (org_id, group_id) references public.groups (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create unique index attendance_live_uq on public.attendance (session_id, student_id) where deleted_at is null;
create index attendance_student_idx on public.attendance (org_id, student_id, created_at desc) where deleted_at is null;
create index attendance_session_idx on public.attendance (session_id) where deleted_at is null;

-- ---------------------------------------------------------------------------
-- الحسابات
-- ---------------------------------------------------------------------------

create table public.charges (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.orgs (id) on delete cascade,
  student_id    uuid not null,
  center_id     uuid not null,
  group_id      uuid,
  session_id    uuid,
  attendance_id uuid,
  kind          text not null check (kind in ('session', 'monthly', 'package', 'extra', 'adjustment')),
  description   text,
  amount        numeric(10,2) not null,
  period        text,                   -- YYYY-MM للاشتراك الشهري
  due_on        date not null default current_date,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  voided_at     timestamptz,
  voided_by     uuid,
  void_reason   text,
  unique (org_id, id),
  check (kind = 'adjustment' or amount > 0),
  foreign key (org_id, student_id) references public.students (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id),
  foreign key (org_id, attendance_id) references public.attendance (org_id, id)
);
create index charges_student_idx on public.charges (org_id, student_id) where voided_at is null;
create unique index charges_att_uq on public.charges (attendance_id) where attendance_id is not null and voided_at is null;
create unique index charges_month_uq on public.charges (student_id, group_id, period) where kind = 'monthly' and voided_at is null;
create index charges_due_idx on public.charges (org_id, due_on) where voided_at is null;

alter table public.attendance
  add constraint attendance_charge_fk foreign key (org_id, charge_id) references public.charges (org_id, id);

create table public.payments (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.orgs (id) on delete cascade,
  student_id  uuid not null,
  center_id   uuid not null,
  session_id  uuid,
  amount      numeric(10,2) not null check (amount > 0),
  method      text not null default 'cash' check (method in ('cash', 'transfer', 'other')),
  note        text,
  receipt_no  int not null,
  paid_on     date not null default current_date,
  collected_by uuid,
  client_id   uuid,
  created_at  timestamptz not null default now(),
  voided_at   timestamptz,
  voided_by   uuid,
  void_reason text,
  unique (org_id, id),
  unique (org_id, receipt_no),
  foreign key (org_id, student_id) references public.students (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create unique index payments_client_uq on public.payments (org_id, client_id) where client_id is not null;
create index payments_student_idx on public.payments (org_id, student_id) where voided_at is null;
create index payments_day_idx on public.payments (org_id, paid_on, collected_by) where voided_at is null;

-- رصيد الطالب = المستحقات - المدفوعات (يحترم صلاحيات المستخدم عبر security_invoker)
create or replace view public.student_balance with (security_invoker = true) as
select st.org_id,
       st.id as student_id,
       coalesce(c.total, 0) as charged,
       coalesce(p.total, 0) as paid,
       coalesce(c.total, 0) - coalesce(p.total, 0) as balance
from public.students st
left join (select student_id, sum(amount) as total from public.charges  where voided_at is null group by student_id) c on c.student_id = st.id
left join (select student_id, sum(amount) as total from public.payments where voided_at is null group by student_id) p on p.student_id = st.id;

-- ---------------------------------------------------------------------------
-- الدرجات
-- ---------------------------------------------------------------------------

create table public.assessments (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  group_id   uuid not null,
  center_id  uuid not null,
  title      text not null check (length(btrim(title)) > 0),
  kind       text not null default 'exam' check (kind in ('exam', 'homework')),
  total      numeric(7,2) not null check (total > 0),
  held_on    date not null default current_date,
  status     text not null default 'open' check (status in ('open', 'closed')),
  created_by uuid,
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  unique (org_id, id),
  foreign key (org_id, group_id) references public.groups (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create index assessments_group_idx on public.assessments (org_id, group_id, held_on desc) where deleted_at is null;

create table public.scores (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.orgs (id) on delete cascade,
  assessment_id uuid not null,
  student_id    uuid not null,
  center_id     uuid not null,
  score         numeric(7,2) check (score >= 0),
  absent        boolean not null default false,
  entered_by    uuid,
  entered_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (assessment_id, student_id),
  check (not (absent and score is not null)),
  foreign key (org_id, assessment_id) references public.assessments (org_id, id),
  foreign key (org_id, student_id) references public.students (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create index scores_student_idx on public.scores (org_id, student_id);

-- ---------------------------------------------------------------------------
-- الرسائل والتدقيق والبوابة والإقفال والمصروفات
-- ---------------------------------------------------------------------------

create table public.message_templates (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  kind       text not null check (kind in ('welcome', 'absent', 'late_payment', 'grade', 'monthly', 'schedule_change', 'homework', 'custom')),
  name       text not null,
  body       text not null,
  sort       int not null default 0,
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  unique (org_id, id)
);
create index message_templates_org_idx on public.message_templates (org_id, kind);

create table public.message_log (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  student_id uuid not null,
  center_id  uuid not null,
  kind       text not null,
  ref_id     uuid,
  to_phone   text,
  body       text not null,
  channel    text not null default 'whatsapp',
  status     text not null default 'sent' check (status in ('queued', 'sent', 'failed', 'skipped')),
  sent_by    uuid,
  created_at timestamptz not null default now(),
  foreign key (org_id, student_id) references public.students (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create index message_log_student_idx on public.message_log (org_id, student_id, created_at desc);
create index message_log_ref_idx on public.message_log (org_id, kind, ref_id);

create table public.audit_log (
  id        bigint generated always as identity primary key,
  org_id    uuid not null references public.orgs (id) on delete cascade,
  staff_id  uuid,
  action    text not null,
  entity    text not null,
  entity_id uuid,
  before    jsonb,
  after     jsonb,
  at        timestamptz not null default now()
);
create index audit_log_org_idx on public.audit_log (org_id, at desc);
create index audit_log_entity_idx on public.audit_log (org_id, entity, entity_id);

create table public.portal_attempts (
  id   bigint generated always as identity primary key,
  kind text not null check (kind in ('phone', 'code', 'ip')),
  key  text not null,
  at   timestamptz not null default now()
);
create index portal_attempts_idx on public.portal_attempts (kind, key, at desc);

create table public.day_closings (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.orgs (id) on delete cascade,
  staff_id      uuid not null,
  closing_date  date not null,
  expected_cash numeric(10,2) not null default 0,
  counted_cash  numeric(10,2) not null default 0,
  by_center     jsonb not null default '[]'::jsonb,
  note          text,
  status        text not null default 'submitted' check (status in ('submitted', 'confirmed', 'rejected')),
  confirmed_by  uuid,
  confirmed_at  timestamptz,
  created_at    timestamptz not null default now(),
  unique (org_id, id),
  unique (staff_id, closing_date),
  foreign key (org_id, staff_id) references public.staff (org_id, id)
);

create table public.expenses (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid not null references public.orgs (id) on delete cascade,
  center_id  uuid,
  spent_on   date not null default current_date,
  title      text not null,
  amount     numeric(10,2) not null check (amount > 0),
  created_by uuid,
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  unique (org_id, id),
  foreign key (org_id, center_id) references public.centers (org_id, id)
);
create index expenses_idx on public.expenses (org_id, spent_on) where deleted_at is null;

-- عدّادات متسلسلة لكل معلم (أرقام الإيصالات ودفعات الكروت)
create table public.org_counters (
  org_id uuid not null references public.orgs (id) on delete cascade,
  name   text not null,
  value  int not null default 0,
  primary key (org_id, name)
);

create or replace function app.next_counter(p_org uuid, p_name text) returns int
language sql volatile security definer set search_path = public, pg_temp as $$
  insert into public.org_counters (org_id, name, value) values (p_org, p_name, 1)
  on conflict (org_id, name) do update set value = public.org_counters.value + 1
  returning value
$$;


-- >>>>>>>>>> 02_security.sql
-- ============================================================================
-- 02_security.sql — دوال الصلاحيات، سياسات RLS، المحفِّزات (Triggers)
-- المبدأ: كل جدول يحمل org_id، والقراءة مقيّدة بالمعلم والسناتر المسموحة،
-- وكل الكتابة تمر عبر دوال RPC (SECURITY DEFINER) التي تتحقق بنفسها.
-- ============================================================================

-- افتراضيًا: لا صلاحيات تلقائية لـ anon/authenticated على الجداول والدوال الجديدة
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke execute on functions from anon, authenticated;
alter default privileges revoke execute on functions from public;

-- ---------------------------------------------------------------------------
-- دوال الهوية والصلاحيات
-- ---------------------------------------------------------------------------

create or replace function app.my_org() returns uuid
language sql stable security definer set search_path = public, pg_temp as $$
  select org_id from public.staff where user_id = auth.uid() and active limit 1
$$;

create or replace function app.my_staff_id() returns uuid
language sql stable security definer set search_path = public, pg_temp as $$
  select id from public.staff where user_id = auth.uid() and active limit 1
$$;

create or replace function app.is_owner() returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select role = 'owner' from public.staff where user_id = auth.uid() and active limit 1), false)
$$;

-- هل يحق للمستخدم الحالي رؤية الأموال (المحصَّل، الحسابات، المتأخرين، المالية)؟ المالك أو مساعد بصلاحية التحصيل
create or replace function app.can_see_money() returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select role = 'owner' or can_collect from public.staff where user_id = auth.uid() and active limit 1), false)
$$;

-- السناتر المسموحة: المالك = كل سناتر مساحته، المساعد = المحددة له فقط
create or replace function app.my_centers() returns uuid[]
language sql stable security definer set search_path = public, pg_temp as $$
  select case
           when s.role = 'owner' then coalesce((select array_agg(c.id) from public.centers c where c.org_id = s.org_id), '{}'::uuid[])
           else s.allowed_centers
         end
  from public.staff s where s.user_id = auth.uid() and s.active limit 1
$$;

-- رفع استثناء برسالة عربية وكود آلي
create or replace function app.fail(p_msg text, p_code text default 'error') returns void
language plpgsql immutable as $$
begin
  raise exception '%', p_msg using errcode = 'P0001', detail = p_code;
end $$;

create or replace function app.staff_or_fail() returns public.staff
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff;
begin
  select * into s from public.staff where user_id = auth.uid() and active limit 1;
  if not found then
    perform app.fail('الحساب غير مرتبط بأي مساحة عمل. سجّل الدخول من جديد.', 'not_staff');
  end if;
  return s;
end $$;

create or replace function app.owner_or_fail() returns public.staff
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff;
begin
  s := app.staff_or_fail();
  if s.role <> 'owner' then
    perform app.fail('هذه العملية للمعلم (المالك) فقط.', 'owner_only');
  end if;
  return s;
end $$;

-- للعمليات المالية: المالك أو مساعد بصلاحية التحصيل فقط
create or replace function app.money_or_fail() returns public.staff
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff;
begin
  s := app.staff_or_fail();
  if s.role <> 'owner' and not s.can_collect then
    perform app.fail('الحسابات للمعلم ومن لديه صلاحية التحصيل.', 'no_collect');
  end if;
  return s;
end $$;

-- التحقق من أن السنتر يخص المعلم ومسموح للمستخدم الحالي
create or replace function app.assert_center(p_staff public.staff, p_center uuid) returns void
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if p_center is null or not exists (select 1 from public.centers where id = p_center and org_id = p_staff.org_id) then
    perform app.fail('السنتر غير موجود.', 'center_not_found');
  end if;
  if p_staff.role <> 'owner' and not (p_center = any (p_staff.allowed_centers)) then
    perform app.fail('هذا السنتر غير مسموح لك.', 'center_forbidden');
  end if;
end $$;

create or replace function app.can_center(p_staff public.staff, p_center uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select p_staff.role = 'owner' or p_center = any (p_staff.allowed_centers)
$$;

-- تاريخ اليوم بتوقيت مساحة المعلم
create or replace function app.org_today(p_org uuid) returns date
language sql stable security definer set search_path = public, pg_temp as $$
  select (now() at time zone coalesce((select timezone from public.orgs where id = p_org), 'Africa/Cairo'))::date
$$;

-- إعداد من orgs.settings مع قيمة افتراضية
create or replace function app.org_setting(p_org uuid, p_key text, p_default text default null) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select settings ->> p_key from public.orgs where id = p_org), p_default)
$$;

-- نتيجة موحدة لعمليات المسح: level = green | yellow | red
create or replace function app.res(p_level text, p_code text, p_msg text, p_extra jsonb default '{}'::jsonb) returns jsonb
language sql immutable as $$
  select jsonb_build_object('level', p_level, 'result', p_code, 'message', p_msg) || coalesce(p_extra, '{}'::jsonb)
$$;

create or replace function app.phone_or_fail(p_phone text, p_label text) returns text
language plpgsql immutable as $$
declare v text;
begin
  if p_phone is null or btrim(p_phone) = '' then return null; end if;
  v := app.norm_phone(p_phone);
  if v is null then
    perform app.fail('رقم ' || p_label || ' غير صالح: ' || p_phone, 'invalid_phone');
  end if;
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- المحفِّزات
-- ---------------------------------------------------------------------------

create or replace function app.touch_updated_at() returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

create or replace function app.students_prep() returns trigger language plpgsql as $$
begin
  new.name := btrim(regexp_replace(new.name, '\s+', ' ', 'g'));
  new.search_name := app.norm_ar(new.name);
  new.student_phone := app.phone_or_fail(new.student_phone, 'الطالب');
  new.father_phone := app.phone_or_fail(new.father_phone, 'الأب');
  new.mother_phone := app.phone_or_fail(new.mother_phone, 'الأم');
  new.updated_at := now();
  return new;
end $$;

create trigger students_prep_trg before insert or update on public.students
  for each row execute function app.students_prep();

create trigger attendance_touch before update on public.attendance
  for each row execute function app.touch_updated_at();

-- منع تجاوز الدرجة الكلية (حماية إضافية فوق دالة save_score)
create or replace function app.scores_guard() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_total numeric;
begin
  select total into v_total from public.assessments where id = new.assessment_id;
  if new.score is not null and v_total is not null and new.score > v_total then
    perform app.fail('الدرجة (' || new.score || ') أكبر من الدرجة الكلية (' || v_total || ').', 'score_over_total');
  end if;
  new.updated_at := now();
  return new;
end $$;

create trigger scores_guard_trg before insert or update on public.scores
  for each row execute function app.scores_guard();

-- سجل التدقيق: من عدّل ماذا ومتى
create or replace function app.audit() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_org uuid; v_id uuid; v_old jsonb; v_new jsonb; v_staff uuid;
  v_o jsonb; v_n jsonb; v_row jsonb;
begin
  -- نقرأ الحقول عبر jsonb لأن جدول orgs لا يملك العمود org_id (مفتاحه id)
  if tg_op = 'DELETE' then
    v_o := to_jsonb(old); v_n := null;
  elsif tg_op = 'INSERT' then
    v_o := null; v_n := to_jsonb(new);
  else
    v_o := to_jsonb(old); v_n := to_jsonb(new);
  end if;
  v_row := coalesce(v_n, v_o);
  v_id := (v_row ->> 'id')::uuid;
  v_org := case when tg_table_name = 'orgs' then (v_row ->> 'id')::uuid else (v_row ->> 'org_id')::uuid end;

  if tg_op = 'DELETE' then
    v_old := v_o; v_new := null;
  elsif tg_op = 'INSERT' then
    v_old := null; v_new := v_n;
  else
    select jsonb_object_agg(k, v_o -> k), jsonb_object_agg(k, v_n -> k)
      into v_old, v_new
      from jsonb_object_keys(v_n) k
     where (v_o -> k) is distinct from (v_n -> k)
       and k not in ('updated_at', 'search_name', 'entered_at');
    if v_new is null then return new; end if;
  end if;
  select id into v_staff from public.staff where user_id = auth.uid() limit 1;
  insert into public.audit_log (org_id, staff_id, action, entity, entity_id, before, after)
  values (v_org, v_staff, lower(tg_op), tg_table_name, v_id, v_old, v_new);
  return case when tg_op = 'DELETE' then old else new end;
end $$;

create trigger audit_scores      after insert or update or delete on public.scores      for each row execute function app.audit();
create trigger audit_payments    after insert or update or delete on public.payments    for each row execute function app.audit();
create trigger audit_charges     after insert or update or delete on public.charges     for each row execute function app.audit();
create trigger audit_students    after insert or update or delete on public.students    for each row execute function app.audit();
create trigger audit_enrollments after insert or update or delete on public.enrollments for each row execute function app.audit();
create trigger audit_groups      after insert or update or delete on public.groups      for each row execute function app.audit();
create trigger audit_centers     after insert or update or delete on public.centers     for each row execute function app.audit();
create trigger audit_assessments after insert or update or delete on public.assessments for each row execute function app.audit();
create trigger audit_staff       after insert or update or delete on public.staff       for each row execute function app.audit();
create trigger audit_orgs        after update on public.orgs                            for each row execute function app.audit();
create trigger audit_cards       after update or delete on public.cards                 for each row execute function app.audit();
create trigger audit_closings    after insert or update on public.day_closings          for each row execute function app.audit();

-- ---------------------------------------------------------------------------
-- RLS: قراءة فقط للمستخدمين؛ الكتابة عبر RPC حصرًا
-- ---------------------------------------------------------------------------

alter table public.orgs               enable row level security;
alter table public.staff              enable row level security;
alter table public.invites            enable row level security;
alter table public.centers            enable row level security;
alter table public.terms              enable row level security;
alter table public.groups             enable row level security;
alter table public.group_schedule     enable row level security;
alter table public.session_exceptions enable row level security;
alter table public.students           enable row level security;
alter table public.cards              enable row level security;
alter table public.enrollments        enable row level security;
alter table public.sessions           enable row level security;
alter table public.attendance         enable row level security;
alter table public.charges            enable row level security;
alter table public.payments           enable row level security;
alter table public.assessments        enable row level security;
alter table public.scores             enable row level security;
alter table public.message_templates  enable row level security;
alter table public.message_log        enable row level security;
alter table public.audit_log          enable row level security;
alter table public.portal_attempts    enable row level security;
alter table public.day_closings       enable row level security;
alter table public.expenses           enable row level security;
alter table public.org_counters       enable row level security;

create policy orgs_sel on public.orgs for select to authenticated
  using (id = (select app.my_org()));

create policy staff_sel on public.staff for select to authenticated
  using (org_id = (select app.my_org()));

create policy invites_sel on public.invites for select to authenticated
  using (org_id = (select app.my_org()) and (select app.is_owner()));

create policy centers_sel on public.centers for select to authenticated
  using (org_id = (select app.my_org()) and id = any ((select app.my_centers())::uuid[]));

create policy terms_sel on public.terms for select to authenticated
  using (org_id = (select app.my_org()));

create policy groups_sel on public.groups for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy schedule_sel on public.group_schedule for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy exceptions_sel on public.session_exceptions for select to authenticated
  using (org_id = (select app.my_org()) and (center_id is null or center_id = any ((select app.my_centers())::uuid[])));

create policy students_sel on public.students for select to authenticated
  using (
    org_id = (select app.my_org())
    and (
      center_id = any ((select app.my_centers())::uuid[])
      or exists (select 1 from public.enrollments e
                  where e.student_id = students.id and e.center_id = any ((select app.my_centers())::uuid[]))
    )
  );

create policy cards_sel on public.cards for select to authenticated
  using (org_id = (select app.my_org()) and (select app.is_owner()));

create policy enrollments_sel on public.enrollments for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy sessions_sel on public.sessions for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy attendance_sel on public.attendance for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy charges_sel on public.charges for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy payments_sel on public.payments for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy assessments_sel on public.assessments for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy scores_sel on public.scores for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy templates_sel on public.message_templates for select to authenticated
  using (org_id = (select app.my_org()));

create policy message_log_sel on public.message_log for select to authenticated
  using (org_id = (select app.my_org()) and center_id = any ((select app.my_centers())::uuid[]));

create policy audit_sel on public.audit_log for select to authenticated
  using (org_id = (select app.my_org()) and (select app.is_owner()));

create policy closings_sel on public.day_closings for select to authenticated
  using (org_id = (select app.my_org()) and ((select app.is_owner()) or staff_id = (select app.my_staff_id())));

create policy expenses_sel on public.expenses for select to authenticated
  using (org_id = (select app.my_org()) and (select app.is_owner()));

-- portal_attempts و org_counters: لا سياسات = لا وصول مباشر لأحد

-- ---------------------------------------------------------------------------
-- صلاحيات الجداول: anon بلا أي وصول، authenticated قراءة فقط (تحكمها RLS)
-- ---------------------------------------------------------------------------

revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

grant select on
  public.orgs, public.staff, public.invites, public.centers, public.terms, public.groups,
  public.group_schedule, public.session_exceptions, public.students, public.cards, public.enrollments,
  public.sessions, public.attendance, public.charges, public.payments, public.assessments, public.scores,
  public.message_templates, public.message_log, public.audit_log, public.day_closings, public.expenses,
  public.student_balance
to authenticated;


-- >>>>>>>>>> 03_config.sql
-- ============================================================================
-- 03_config.sql — الإعداد الأول: المساحة والمساعدون والسناتر والمجموعات والاستثناءات والحصص
-- ============================================================================

-- ---------------------------------------------------------------------------
-- قوالب الرسائل الافتراضية
-- ---------------------------------------------------------------------------
create or replace function app.seed_templates(p_org uuid) returns void
language sql volatile security definer set search_path = public, pg_temp as $$
  insert into public.message_templates (org_id, kind, name, body, sort) values
  (p_org, 'welcome', 'ترحيب بالتسجيل',
   E'السلام عليكم ورحمة الله\nولي أمر الطالب/ة {اسم_الطالب}\nيسعدنا انضمام ابنكم/ابنتكم إلى {المجموعة} — {السنتر}.\nكود الطالب: {كود_الطالب}\nيمكنكم متابعة الحضور والواجب والدرجات والحساب من بوابة ولي الأمر:\n{رابط_البوابة}\nطريقة الدخول: رقم الهاتف المسجل ثم كود الطالب.\nأ/ {اسم_المعلم}', 1),
  (p_org, 'absent', 'غياب',
   E'السلام عليكم ورحمة الله\nنفيدكم بأن الطالب/ة {اسم_الطالب} تغيّب عن حصة {المجموعة} بتاريخ {التاريخ}.\nنرجو الاطمئنان وإبلاغنا بالسبب.\nأ/ {اسم_المعلم}', 2),
  (p_org, 'late_payment', 'تأخر دفع',
   E'السلام عليكم ورحمة الله\nنذكّركم بأن المتبقي على الطالب/ة {اسم_الطالب} هو {المتبقي}.\nشاكرين لكم حسن تعاونكم.\nأ/ {اسم_المعلم}', 3),
  (p_org, 'grade', 'درجة امتحان',
   E'السلام عليكم ورحمة الله\nحصل الطالب/ة {اسم_الطالب} على {الدرجة} من {الدرجة_الكلية} في {اسم_الامتحان}.\nأ/ {اسم_المعلم}', 4),
  (p_org, 'monthly', 'تقرير شهري',
   E'السلام عليكم ورحمة الله\nتقرير الطالب/ة {اسم_الطالب}:\n• الحضور: {نسبة_الحضور}\n• الواجب: {ملخص_الواجب}\n• آخر درجة: {آخر_درجة}\n• المتبقي: {المتبقي}\nأ/ {اسم_المعلم}', 5),
  (p_org, 'schedule_change', 'تغيير موعد',
   E'السلام عليكم ورحمة الله\nتنبيه بخصوص حصة {المجموعة}: {نص_التغيير}.\nأ/ {اسم_المعلم}', 6),
  (p_org, 'homework', 'واجب الحصة القادمة',
   E'السلام عليكم ورحمة الله\nواجب الحصة القادمة للطالب/ة {اسم_الطالب}: {الواجب_القادم}\nأ/ {اسم_المعلم}', 7)
$$;

-- ---------------------------------------------------------------------------
-- من أنا؟ (تعمل حتى لو لم يكن للمستخدم مساحة بعد)
-- ---------------------------------------------------------------------------
create or replace function public.me() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  s public.staff;
  o public.orgs;
  v_email text;
begin
  if v_uid is null then
    perform app.fail('غير مسجّل الدخول.', 'not_authenticated');
  end if;
  select email into v_email from auth.users where id = v_uid;
  select * into s from public.staff where user_id = v_uid and active limit 1;
  if s.id is null then
    return jsonb_build_object('user_id', v_uid, 'email', v_email, 'staff', null, 'org', null);
  end if;
  select * into o from public.orgs where id = s.org_id;
  return jsonb_build_object(
    'user_id', v_uid,
    'email', v_email,
    'today', app.org_today(s.org_id),
    'staff', jsonb_build_object('id', s.id, 'name', s.name, 'role', s.role,
                                'can_collect', s.can_collect or s.role = 'owner',
                                'allowed_centers', s.allowed_centers),
    'org', jsonb_build_object('id', o.id, 'name', o.name, 'subject', o.subject, 'logo_url', o.logo_url,
                              'contact_phones', o.contact_phones, 'card_note', o.card_note,
                              'timezone', o.timezone, 'currency', o.currency, 'settings', o.settings)
  );
end $$;

-- ---------------------------------------------------------------------------
-- إنشاء مساحة معلم جديدة / الانضمام بكود دعوة
-- ---------------------------------------------------------------------------
create or replace function public.create_org(p_name text, p_owner_name text default null, p_subject text default null) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
begin
  if v_uid is null then
    perform app.fail('غير مسجّل الدخول.', 'not_authenticated');
  end if;
  if exists (select 1 from public.staff where user_id = v_uid) then
    perform app.fail('لديك مساحة عمل بالفعل.', 'already_staff');
  end if;
  if p_name is null or length(btrim(p_name)) < 2 then
    perform app.fail('اكتب اسم المعلم أو اسم المساحة (حرفان على الأقل).', 'invalid_name');
  end if;
  insert into public.orgs (name, subject, created_by) values (btrim(p_name), nullif(btrim(coalesce(p_subject, '')), ''), v_uid)
    returning id into v_org;
  insert into public.staff (org_id, user_id, name, role)
    values (v_org, v_uid, coalesce(nullif(btrim(coalesce(p_owner_name, '')), ''), btrim(p_name)), 'owner');
  insert into public.terms (org_id, name, starts_on)
    values (v_org, 'العام الدراسي الحالي', app.org_today(v_org));
  perform app.seed_templates(v_org);
  return v_org;
end $$;

create or replace function public.create_invite(p_name text default null, p_centers uuid[] default '{}', p_can_collect boolean default true) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_code text;
  v_exp timestamptz;
  v_bad int;
begin
  select count(*) into v_bad from unnest(coalesce(p_centers, '{}')) c
   where not exists (select 1 from public.centers x where x.id = c and x.org_id = s.org_id and x.deleted_at is null);
  if v_bad > 0 then
    perform app.fail('أحد السناتر المحددة غير موجود.', 'center_not_found');
  end if;
  v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
  insert into public.invites (org_id, code, name, allowed_centers, can_collect, created_by)
    values (s.org_id, v_code, nullif(btrim(coalesce(p_name, '')), ''), coalesce(p_centers, '{}'), coalesce(p_can_collect, true), s.id)
    returning expires_at into v_exp;
  return jsonb_build_object('code', v_code, 'expires_at', v_exp);
end $$;

create or replace function public.revoke_invite(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  update public.invites set revoked_at = now()
   where id = p_id and org_id = s.org_id and used_at is null and revoked_at is null;
end $$;

create or replace function public.redeem_invite(p_code text, p_name text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_code text := upper(btrim(coalesce(p_code, '')));
  v_inv public.invites;
  v_fails int;
  v_email text;
begin
  if v_uid is null then
    perform app.fail('غير مسجّل الدخول.', 'not_authenticated');
  end if;
  if exists (select 1 from public.staff where user_id = v_uid) then
    perform app.fail('لديك مساحة عمل بالفعل.', 'already_staff');
  end if;
  select count(*) into v_fails from public.portal_attempts
   where kind = 'code' and key = 'inv:' || v_uid::text and at > now() - interval '15 minutes';
  if v_fails >= 8 then
    perform app.fail('محاولات كثيرة خاطئة. حاول بعد قليل.', 'locked');
  end if;
  select * into v_inv from public.invites
   where code = v_code and used_at is null and revoked_at is null and expires_at > now();
  if v_inv.id is null then
    insert into public.portal_attempts (kind, key) values ('code', 'inv:' || v_uid::text);
    -- لا نرفع استثناءً حتى لا يُلغى تسجيل المحاولة الفاشلة
    return jsonb_build_object('ok', false, 'error', 'كود الدعوة غير صحيح أو منتهي.');
  end if;
  select email into v_email from auth.users where id = v_uid;
  insert into public.staff (org_id, user_id, name, role, allowed_centers, can_collect)
    values (v_inv.org_id, v_uid,
            coalesce(nullif(btrim(coalesce(p_name, '')), ''), v_inv.name, split_part(coalesce(v_email, 'مساعد'), '@', 1)),
            'assistant', v_inv.allowed_centers, v_inv.can_collect);
  update public.invites set used_by = v_uid, used_at = now() where id = v_inv.id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- إعدادات المساحة
-- ---------------------------------------------------------------------------
create or replace function public.update_org(p jsonb) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_phones text[];
  v_settings jsonb;
  v_tz text;
begin
  if p ? 'timezone' then
    v_tz := p ->> 'timezone';
    if not exists (select 1 from pg_timezone_names where name = v_tz) then
      perform app.fail('المنطقة الزمنية غير معروفة.', 'invalid_timezone');
    end if;
  end if;
  if p ? 'contact_phones' then
    select coalesce(array_agg(x), '{}') into v_phones
      from (select btrim(value) as x from jsonb_array_elements_text(p -> 'contact_phones') where btrim(value) <> '') t;
  end if;
  select settings into v_settings from public.orgs where id = s.org_id;
  if p ? 'settings' and jsonb_typeof(p -> 'settings') = 'object' then
    v_settings := coalesce(v_settings, '{}'::jsonb) || (p -> 'settings');
  end if;
  update public.orgs set
    name = coalesce(nullif(btrim(p ->> 'name'), ''), name),
    subject = case when p ? 'subject' then nullif(btrim(p ->> 'subject'), '') else subject end,
    logo_url = case when p ? 'logo_url' then nullif(p ->> 'logo_url', '') else logo_url end,
    contact_phones = coalesce(v_phones, contact_phones),
    card_note = coalesce(nullif(btrim(p ->> 'card_note'), ''), card_note),
    currency = coalesce(nullif(btrim(p ->> 'currency'), ''), currency),
    timezone = coalesce(v_tz, timezone),
    settings = v_settings
  where id = s.org_id;
end $$;

-- ---------------------------------------------------------------------------
-- السناتر
-- ---------------------------------------------------------------------------
create or replace function public.save_center(p jsonb) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_name text := btrim(coalesce(p ->> 'name', ''));
begin
  if v_name = '' then
    perform app.fail('اكتب اسم السنتر.', 'invalid_name');
  end if;
  if exists (select 1 from public.centers where org_id = s.org_id and lower(name) = lower(v_name)
                and deleted_at is null and id is distinct from v_id) then
    perform app.fail('يوجد سنتر بنفس الاسم.', 'duplicate_name');
  end if;
  if v_id is null then
    insert into public.centers (org_id, name, address, share_pct, rent_monthly, sort)
    values (s.org_id, v_name, nullif(btrim(coalesce(p ->> 'address', '')), ''),
            coalesce(nullif(p ->> 'share_pct', '')::numeric, 0),
            coalesce(nullif(p ->> 'rent_monthly', '')::numeric, 0),
            coalesce(nullif(p ->> 'sort', '')::int, 0))
    returning id into v_id;
  else
    update public.centers set
      name = v_name,
      address = case when p ? 'address' then nullif(btrim(p ->> 'address'), '') else address end,
      share_pct = coalesce(nullif(p ->> 'share_pct', '')::numeric, share_pct),
      rent_monthly = coalesce(nullif(p ->> 'rent_monthly', '')::numeric, rent_monthly),
      sort = coalesce(nullif(p ->> 'sort', '')::int, sort),
      active = coalesce((p ->> 'active')::boolean, active)
    where id = v_id and org_id = s.org_id and deleted_at is null;
    if not found then
      perform app.fail('السنتر غير موجود.', 'center_not_found');
    end if;
  end if;
  return v_id;
end $$;

create or replace function public.delete_center(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  if exists (select 1 from public.groups where center_id = p_id and org_id = s.org_id and deleted_at is null) then
    perform app.fail('احذف مجموعات هذا السنتر أو انقلها أولًا.', 'center_has_groups');
  end if;
  update public.centers set deleted_at = now(), active = false where id = p_id and org_id = s.org_id and deleted_at is null;
end $$;

-- ---------------------------------------------------------------------------
-- المجموعات والجدول المخطوط
-- ---------------------------------------------------------------------------
create or replace function public.save_group(p jsonb) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_center uuid := nullif(p ->> 'center_id', '')::uuid;
  v_name text := btrim(coalesce(p ->> 'name', ''));
  v_mode text := coalesce(nullif(p ->> 'billing_mode', ''), 'per_session');
  v_term uuid;
  r jsonb;
  v_today date := app.org_today(s.org_id);
begin
  if v_name = '' then
    perform app.fail('اكتب اسم المجموعة.', 'invalid_name');
  end if;
  if v_mode not in ('per_session', 'monthly', 'package') then
    perform app.fail('نمط الدفع غير صالح.', 'invalid_billing');
  end if;
  if v_center is null or not exists (select 1 from public.centers where id = v_center and org_id = s.org_id and deleted_at is null) then
    perform app.fail('اختر السنتر.', 'center_not_found');
  end if;
  if v_id is null then
    select id into v_term from public.terms where org_id = s.org_id and status = 'active';
    insert into public.groups (org_id, center_id, term_id, name, grade, session_price, billing_mode, monthly_price,
                               package_sessions, package_price, next_homework)
    values (s.org_id, v_center, v_term, v_name, nullif(btrim(coalesce(p ->> 'grade', '')), ''),
            coalesce(nullif(p ->> 'session_price', '')::numeric, 0), v_mode,
            coalesce(nullif(p ->> 'monthly_price', '')::numeric, 0),
            coalesce(nullif(p ->> 'package_sessions', '')::int, 8),
            coalesce(nullif(p ->> 'package_price', '')::numeric, 0),
            nullif(btrim(coalesce(p ->> 'next_homework', '')), ''))
    returning id into v_id;
  else
    update public.groups set
      center_id = v_center, name = v_name,
      grade = case when p ? 'grade' then nullif(btrim(p ->> 'grade'), '') else grade end,
      session_price = coalesce(nullif(p ->> 'session_price', '')::numeric, session_price),
      billing_mode = v_mode,
      monthly_price = coalesce(nullif(p ->> 'monthly_price', '')::numeric, monthly_price),
      package_sessions = coalesce(nullif(p ->> 'package_sessions', '')::int, package_sessions),
      package_price = coalesce(nullif(p ->> 'package_price', '')::numeric, package_price),
      next_homework = case when p ? 'next_homework' then nullif(btrim(p ->> 'next_homework'), '') else next_homework end,
      active = coalesce((p ->> 'active')::boolean, active)
    where id = v_id and org_id = s.org_id and deleted_at is null;
    if not found then
      perform app.fail('المجموعة غير موجودة.', 'group_not_found');
    end if;
    update public.enrollments set center_id = v_center where group_id = v_id and status <> 'ended' and center_id <> v_center;
  end if;

  if p ? 'schedule' and jsonb_typeof(p -> 'schedule') = 'array' then
    delete from public.group_schedule where group_id = v_id;
    for r in select * from jsonb_array_elements(p -> 'schedule') loop
      insert into public.group_schedule (org_id, group_id, center_id, weekday, start_time, end_time)
      values (s.org_id, v_id, v_center, (r ->> 'weekday')::smallint, (r ->> 'start_time')::time, (r ->> 'end_time')::time)
      on conflict (group_id, weekday, start_time) do update set end_time = excluded.end_time;
    end loop;
    -- حصص مستقبلية لم يُسجَّل عليها شيء: تُعاد توليدها من الجدول الجديد
    delete from public.sessions se
     where se.group_id = v_id and se.org_id = s.org_id and se.session_date >= v_today and se.kind = 'regular'
       and not exists (select 1 from public.attendance a where a.session_id = se.id and a.deleted_at is null)
       and not exists (select 1 from public.payments pa where pa.session_id = se.id);
  end if;
  return v_id;
end $$;

create or replace function public.delete_group(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  if exists (select 1 from public.enrollments where group_id = p_id and org_id = s.org_id and status <> 'ended') then
    perform app.fail('في المجموعة طلاب مسجّلون. انقلهم أولًا أو أوقف المجموعة بدل حذفها.', 'group_has_students');
  end if;
  update public.groups set deleted_at = now(), active = false where id = p_id and org_id = s.org_id and deleted_at is null;
end $$;

-- سطر «واجب الحصة القادمة» يكتبه المعلم أو المساعد مرة واحدة
create or replace function public.set_group_homework(p_group_id uuid, p_text text) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.staff_or_fail(); g public.groups;
begin
  select * into g from public.groups where id = p_group_id and org_id = s.org_id and deleted_at is null;
  if g.id is null then perform app.fail('المجموعة غير موجودة.', 'group_not_found'); end if;
  perform app.assert_center(s, g.center_id);
  update public.groups set next_homework = nullif(btrim(coalesce(p_text, '')), '') where id = g.id;
end $$;

-- ---------------------------------------------------------------------------
-- المساعدون
-- ---------------------------------------------------------------------------
create or replace function public.update_staff(p_staff_id uuid, p jsonb) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  t public.staff;
  v_centers uuid[];
  v_bad int;
begin
  select * into t from public.staff where id = p_staff_id and org_id = s.org_id;
  if t.id is null then perform app.fail('الموظف غير موجود.', 'staff_not_found'); end if;
  if t.role = 'owner' then
    perform app.fail('لا يمكن تعديل حساب المالك من هنا.', 'owner_locked');
  end if;
  if p ? 'allowed_centers' then
    select coalesce(array_agg(value::uuid), '{}') into v_centers from jsonb_array_elements_text(p -> 'allowed_centers');
    select count(*) into v_bad from unnest(v_centers) c
     where not exists (select 1 from public.centers x where x.id = c and x.org_id = s.org_id);
    if v_bad > 0 then perform app.fail('أحد السناتر غير موجود.', 'center_not_found'); end if;
  end if;
  update public.staff set
    name = coalesce(nullif(btrim(p ->> 'name'), ''), name),
    allowed_centers = coalesce(v_centers, allowed_centers),
    can_collect = coalesce((p ->> 'can_collect')::boolean, can_collect),
    active = coalesce((p ->> 'active')::boolean, active)
  where id = t.id;
end $$;

-- ---------------------------------------------------------------------------
-- قوالب الرسائل
-- ---------------------------------------------------------------------------
create or replace function public.save_template(p jsonb) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_body text := btrim(coalesce(p ->> 'body', ''));
  v_name text := btrim(coalesce(p ->> 'name', ''));
begin
  if v_body = '' or v_name = '' then
    perform app.fail('اكتب اسم القالب ونصه.', 'invalid_template');
  end if;
  if v_id is null then
    insert into public.message_templates (org_id, kind, name, body, sort)
    values (s.org_id, coalesce(nullif(p ->> 'kind', ''), 'custom'), v_name, v_body, 100)
    returning id into v_id;
  else
    update public.message_templates set name = v_name, body = v_body, active = coalesce((p ->> 'active')::boolean, active)
     where id = v_id and org_id = s.org_id;
  end if;
  return v_id;
end $$;

create or replace function public.delete_template(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  delete from public.message_templates where id = p_id and org_id = s.org_id and kind = 'custom';
end $$;

-- ---------------------------------------------------------------------------
-- الإعدادات الكاملة للواجهة (قراءة؛ تحترم RLS)
-- ---------------------------------------------------------------------------
create or replace function public.get_config() returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_org uuid := app.my_org();
begin
  if v_org is null then
    perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff');
  end if;
  return jsonb_build_object(
    -- نسبة السنتر والإيجار من شروط المعلم الخاصة: لا تصل إلى المساعدين
    'centers', coalesce((select jsonb_agg((case when app.is_owner() then to_jsonb(c) else to_jsonb(c) - 'share_pct' - 'rent_monthly' end) - 'org_id' - 'deleted_at' order by c.sort, c.name)
                           from public.centers c where c.deleted_at is null), '[]'::jsonb),
    'terms', coalesce((select jsonb_agg(to_jsonb(t) - 'org_id' order by t.starts_on desc) from public.terms t), '[]'::jsonb),
    'groups', coalesce((
        select jsonb_agg(
                 (to_jsonb(g) - 'org_id' - 'deleted_at') || jsonb_build_object(
                   'center_name', c.name,
                   'schedule', coalesce((select jsonb_agg(jsonb_build_object('weekday', gs.weekday,
                                         'start_time', to_char(gs.start_time, 'HH24:MI'), 'end_time', to_char(gs.end_time, 'HH24:MI'))
                                         order by gs.weekday, gs.start_time)
                                         from public.group_schedule gs where gs.group_id = g.id), '[]'::jsonb),
                   'student_count', (select count(*) from public.enrollments e where e.group_id = g.id and e.status = 'active'))
                 order by c.sort, c.name, g.name)
          from public.groups g join public.centers c on c.id = g.center_id
         where g.deleted_at is null), '[]'::jsonb),
    'templates', coalesce((select jsonb_agg(to_jsonb(m) - 'org_id' order by m.sort, m.name) from public.message_templates m where m.active), '[]'::jsonb),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('id', st.id, 'name', st.name, 'role', st.role,
                         'allowed_centers', st.allowed_centers, 'can_collect', st.can_collect, 'active', st.active)
                         order by st.role desc, st.name) from public.staff st), '[]'::jsonb),
    'invites', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'code', i.code, 'name', i.name,
                         'allowed_centers', i.allowed_centers, 'can_collect', i.can_collect, 'expires_at', i.expires_at)
                         order by i.created_at desc)
                           from public.invites i where i.used_at is null and i.revoked_at is null and i.expires_at > now()), '[]'::jsonb),
    'exceptions', coalesce((select jsonb_agg(to_jsonb(x) - 'org_id' - 'deleted_at' order by x.date desc)
                              from public.session_exceptions x
                             where x.deleted_at is null and x.date >= app.org_today(v_org) - 30), '[]'::jsonb)
  );
end $$;

-- ---------------------------------------------------------------------------
-- السعر الفعلي للطالب في مجموعته (مجاني / سعر خاص / خصم)
-- ---------------------------------------------------------------------------
create or replace function app.enrollment_price(p_enr public.enrollments, p_grp public.groups) returns numeric
language sql immutable as $$
  select case
           when p_enr.is_free then 0::numeric
           else round(coalesce(p_enr.special_price,
                               case p_grp.billing_mode
                                 when 'monthly' then p_grp.monthly_price
                                 when 'package' then p_grp.package_price
                                 else p_grp.session_price end)
                      * (1 - p_enr.discount_pct / 100), 2)
         end
$$;

-- ---------------------------------------------------------------------------
-- مواعيد المجموعة بين تاريخين مع تطبيق الاستثناءات (مصدر واحد للحقيقة)
-- ---------------------------------------------------------------------------
create or replace function app.group_occurrences(p_group uuid, p_from date, p_to date)
returns table (occ_date date, slot_start time, slot_end time, slot_kind text, is_cancelled boolean, slot_note text)
language sql stable security definer set search_path = public, pg_temp as $$
  with g as (select id, org_id, center_id from public.groups where id = p_group),
  days as (select d::date as d from generate_series(p_from, p_to, interval '1 day') d),
  cancels as (
    select e.date, e.note, e.kind
      from public.session_exceptions e, g
     where e.org_id = g.org_id and e.deleted_at is null and e.kind in ('cancel', 'holiday', 'move')
       and e.date between p_from and p_to
       and (e.group_id = g.id or (e.group_id is null and (e.center_id is null or e.center_id = g.center_id)))
  ),
  reg as (
    select days.d as occ_date, gs.start_time as slot_start, gs.end_time as slot_end, 'regular'::text as slot_kind
      from days join public.group_schedule gs on gs.group_id = p_group and gs.weekday = extract(dow from days.d)::int
  ),
  marked as (
    select r.occ_date, r.slot_start, r.slot_end, r.slot_kind,
           exists (select 1 from cancels c where c.date = r.occ_date) as is_cancelled,
           (select c.note from cancels c where c.date = r.occ_date order by c.kind limit 1) as slot_note
      from reg r
  ),
  extras as (
    select e.date as occ_date, e.start_time as slot_start, e.end_time as slot_end, e.kind as slot_kind,
           false as is_cancelled, e.note as slot_note
      from public.session_exceptions e, g
     where e.org_id = g.org_id and e.deleted_at is null and e.kind in ('extra', 'makeup') and e.group_id = g.id
       and e.date between p_from and p_to
    union all
    select e.new_date, e.start_time, e.end_time, 'regular', false, coalesce(e.note, 'حصة منقولة')
      from public.session_exceptions e, g
     where e.org_id = g.org_id and e.deleted_at is null and e.kind = 'move' and e.group_id = g.id
       and e.new_date between p_from and p_to
  )
  select * from marked
  union all
  select * from extras
  order by 1, 2
$$;

-- ---------------------------------------------------------------------------
-- المستحق الشهري للمجموعات ذات الاشتراك الشهري
-- ---------------------------------------------------------------------------
create or replace function app.ensure_monthly_charges(p_org uuid, p_date date, p_group uuid default null) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
begin
  insert into public.charges (org_id, student_id, center_id, group_id, kind, description, amount, period, due_on)
  select e.org_id, e.student_id, e.center_id, e.group_id, 'monthly',
         'اشتراك شهر ' || to_char(p_date, 'YYYY-MM'),
         app.enrollment_price(e, g), to_char(p_date, 'YYYY-MM'), p_date
    from public.enrollments e
    join public.groups g on g.id = e.group_id
    join public.students st on st.id = e.student_id and st.deleted_at is null
   where e.org_id = p_org and e.status = 'active' and g.billing_mode = 'monthly'
     and g.deleted_at is null and (p_group is null or g.id = p_group)
     and e.starts_on <= (date_trunc('month', p_date) + interval '1 month - 1 day')::date
     and app.enrollment_price(e, g) > 0
  on conflict (student_id, group_id, period) where kind = 'monthly' and voided_at is null do nothing;
end $$;

-- ---------------------------------------------------------------------------
-- توليد حصص يوم معين من الجدول المخطوط (آمنة للتكرار)
-- ---------------------------------------------------------------------------
create or replace function public.ensure_sessions(p_date date default null) returns integer
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  v_today date := app.org_today(s.org_id);
  d date := coalesce(p_date, v_today);
  r record;
  v_new int := 0;
  v_cnt int;
begin
  if d < v_today - 60 or d > v_today + 30 then
    perform app.fail('التاريخ خارج النطاق المسموح لتوليد الحصص.', 'date_out_of_range');
  end if;
  for r in
    select g.id as group_id, g.center_id, g.session_price, g.billing_mode, o.slot_start, o.slot_end, o.slot_kind, o.slot_note
      from public.groups g
      cross join lateral app.group_occurrences(g.id, d, d) o
     where g.org_id = s.org_id and g.deleted_at is null and g.active and g.archived_at is null and not o.is_cancelled
  loop
    insert into public.sessions (org_id, group_id, center_id, session_date, start_time, end_time, price, kind, note)
    values (s.org_id, r.group_id, r.center_id, d, r.slot_start, r.slot_end, r.session_price,
            case when r.slot_kind in ('extra', 'makeup') then r.slot_kind else 'regular' end, r.slot_note)
    on conflict (group_id, session_date, start_time) do nothing;
    get diagnostics v_cnt = row_count;
    v_new := v_new + v_cnt;
    if r.billing_mode = 'monthly' then
      perform app.ensure_monthly_charges(s.org_id, d, r.group_id);
    end if;
  end loop;
  return v_new;
end $$;

-- ---------------------------------------------------------------------------
-- إلغاء/استعادة الحصص تبعًا للاستثناءات في تاريخ معين
-- ---------------------------------------------------------------------------
create or replace function app.refresh_cancelled(p_org uuid, p_date date) returns int
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare v_skipped int := 0; r record;
begin
  for r in
    select se.id, se.status,
           exists (
             select 1 from public.session_exceptions e
              where e.org_id = se.org_id and e.deleted_at is null and e.kind in ('cancel', 'holiday', 'move')
                and e.date = se.session_date and se.kind = 'regular'
                and (e.group_id = se.group_id or (e.group_id is null and (e.center_id is null or e.center_id = se.center_id)))
           ) as should_cancel,
           exists (select 1 from public.attendance a where a.session_id = se.id and a.deleted_at is null) as has_att
      from public.sessions se
     where se.org_id = p_org and se.session_date = p_date and se.status in ('open', 'cancelled')
  loop
    if r.should_cancel and r.status = 'open' then
      if r.has_att then v_skipped := v_skipped + 1;
      else update public.sessions set status = 'cancelled' where id = r.id; end if;
    elsif not r.should_cancel and r.status = 'cancelled' then
      update public.sessions set status = 'open' where id = r.id;
    end if;
  end loop;
  return v_skipped;
end $$;

-- ---------------------------------------------------------------------------
-- استثناءات الجدول
-- ---------------------------------------------------------------------------
create or replace function public.add_exception(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_kind text := p ->> 'kind';
  v_group uuid := nullif(p ->> 'group_id', '')::uuid;
  v_center uuid := nullif(p ->> 'center_id', '')::uuid;
  v_date date := (p ->> 'date')::date;
  v_new_date date := nullif(p ->> 'new_date', '')::date;
  v_start time := nullif(p ->> 'start_time', '')::time;
  v_end time := nullif(p ->> 'end_time', '')::time;
  v_id uuid;
  v_skipped int;
  v_students uuid[];
  v_text text;
begin
  if v_kind not in ('cancel', 'holiday', 'move', 'extra', 'makeup') then
    perform app.fail('نوع الاستثناء غير صالح.', 'invalid_kind');
  end if;
  if v_date is null then perform app.fail('حدّد التاريخ.', 'invalid_date'); end if;
  if v_group is not null then
    select center_id into v_center from public.groups where id = v_group and org_id = s.org_id and deleted_at is null;
    if v_center is null then perform app.fail('المجموعة غير موجودة.', 'group_not_found'); end if;
  elsif v_center is not null then
    if not exists (select 1 from public.centers where id = v_center and org_id = s.org_id) then
      perform app.fail('السنتر غير موجود.', 'center_not_found');
    end if;
  end if;
  if v_kind in ('move', 'extra', 'makeup') and (v_group is null or v_start is null or v_end is null or v_end <= v_start) then
    perform app.fail('حدّد المجموعة ووقت البدء والانتهاء.', 'invalid_time');
  end if;
  if v_kind = 'move' and v_new_date is null then
    perform app.fail('حدّد التاريخ الجديد.', 'invalid_date');
  end if;
  insert into public.session_exceptions (org_id, group_id, center_id, kind, date, new_date, start_time, end_time, note, created_by)
  values (s.org_id, v_group, v_center, v_kind, v_date, v_new_date, v_start, v_end,
          nullif(btrim(coalesce(p ->> 'note', '')), ''), s.id)
  returning id into v_id;
  v_skipped := app.refresh_cancelled(s.org_id, v_date);

  select coalesce(array_agg(distinct e.student_id), '{}') into v_students
    from public.enrollments e join public.groups g on g.id = e.group_id
   where e.org_id = s.org_id and e.status = 'active' and g.deleted_at is null
     and (v_group is null or g.id = v_group)
     and (v_center is null or g.center_id = v_center);

  v_text := case v_kind
    when 'cancel'  then 'تم إلغاء حصة يوم ' || to_char(v_date, 'YYYY-MM-DD')
    when 'holiday' then 'إجازة يوم ' || to_char(v_date, 'YYYY-MM-DD')
    when 'move'    then 'تم نقل حصة يوم ' || to_char(v_date, 'YYYY-MM-DD') || ' إلى ' || to_char(v_new_date, 'YYYY-MM-DD') || ' الساعة ' || to_char(v_start, 'HH24:MI')
    when 'extra'   then 'حصة إضافية يوم ' || to_char(v_date, 'YYYY-MM-DD') || ' الساعة ' || to_char(v_start, 'HH24:MI')
    else                'حصة تعويضية يوم ' || to_char(v_date, 'YYYY-MM-DD') || ' الساعة ' || to_char(v_start, 'HH24:MI')
  end;
  if p ->> 'note' is not null and btrim(p ->> 'note') <> '' then
    v_text := v_text || ' (' || btrim(p ->> 'note') || ')';
  end if;
  return jsonb_build_object('id', v_id, 'student_ids', to_jsonb(v_students), 'text', v_text, 'skipped_sessions', v_skipped);
end $$;

create or replace function public.delete_exception(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail(); v_date date;
begin
  update public.session_exceptions set deleted_at = now()
   where id = p_id and org_id = s.org_id and deleted_at is null
   returning date into v_date;
  if v_date is not null then
    perform app.refresh_cancelled(s.org_id, v_date);
  end if;
end $$;


-- >>>>>>>>>> 04_attendance.sql
-- ============================================================================
-- 04_attendance.sql — اليوم ووضع الحصة: المسح، الواجب، الإغلاق، التحصيل
-- ============================================================================

-- رصيد الطالب الحالي (المستحق - المدفوع)
create or replace function app.balance_of(p_student uuid) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select sum(amount) from public.charges  where student_id = p_student and voided_at is null), 0)
       - coalesce((select sum(amount) from public.payments where student_id = p_student and voided_at is null), 0)
$$;

-- ---------------------------------------------------------------------------
-- احتساب المستحق عند الحضور حسب نمط الدفع (بالحصة / شهري / باقة)
-- ---------------------------------------------------------------------------
create or replace function app.bill_attendance(p_att_id uuid, p_staff uuid) returns numeric
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  a public.attendance;
  ses public.sessions;
  g public.groups;
  e public.enrollments;
  v_amount numeric := 0;
  v_ch uuid;
begin
  select * into a from public.attendance where id = p_att_id;
  if a.id is null or a.status not in ('present', 'late') or a.consumed_pkg then
    return 0;
  end if;
  if a.charge_id is not null and exists (select 1 from public.charges where id = a.charge_id and voided_at is null) then
    return 0;
  end if;
  select * into ses from public.sessions where id = a.session_id;
  select * into g from public.groups where id = ses.group_id;
  select * into e from public.enrollments where student_id = a.student_id and group_id = ses.group_id and status = 'active';

  if a.is_guest or e.id is null then
    v_amount := coalesce(ses.price, 0);
    if v_amount > 0 then
      insert into public.charges (org_id, student_id, center_id, group_id, session_id, attendance_id, kind, description, amount, due_on, created_by)
      values (a.org_id, a.student_id, ses.center_id, ses.group_id, ses.id, a.id, 'session',
              'حصة ' || g.name || ' (ضيف)', v_amount, ses.session_date, p_staff)
      returning id into v_ch;
      update public.attendance set charge_id = v_ch where id = a.id;
    end if;
    return v_amount;
  end if;

  if g.billing_mode = 'per_session' then
    v_amount := app.enrollment_price(e, g);
    if v_amount > 0 then
      insert into public.charges (org_id, student_id, center_id, group_id, session_id, attendance_id, kind, description, amount, due_on, created_by)
      values (a.org_id, a.student_id, ses.center_id, ses.group_id, ses.id, a.id, 'session',
              'حصة ' || g.name, v_amount, ses.session_date, p_staff)
      returning id into v_ch;
      update public.attendance set charge_id = v_ch where id = a.id;
    end if;
  elsif g.billing_mode = 'monthly' then
    perform app.ensure_monthly_charges(a.org_id, ses.session_date, g.id);
    v_amount := 0;
  else -- package
    if e.pkg_remaining <= 0 then
      v_amount := app.enrollment_price(e, g);
      if v_amount > 0 then
        insert into public.charges (org_id, student_id, center_id, group_id, session_id, attendance_id, kind, description, amount, due_on, created_by)
        values (a.org_id, a.student_id, ses.center_id, ses.group_id, ses.id, a.id, 'package',
                'باقة ' || g.package_sessions || ' حصص — ' || g.name, v_amount, ses.session_date, p_staff)
        returning id into v_ch;
        update public.attendance set charge_id = v_ch where id = a.id;
      end if;
      update public.enrollments set pkg_remaining = g.package_sessions where id = e.id;
    end if;
    update public.enrollments set pkg_remaining = pkg_remaining - 1 where id = e.id;
    update public.attendance set consumed_pkg = true where id = a.id;
  end if;
  return v_amount;
end $$;

-- إلغاء مستحق حضور (عند التراجع أو التحويل إلى غياب)
create or replace function app.unbill_attendance(p_att_id uuid, p_staff uuid, p_reason text) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  a public.attendance;
  ch public.charges;
begin
  select * into a from public.attendance where id = p_att_id;
  if a.id is null then return; end if;
  if a.charge_id is not null then
    select * into ch from public.charges where id = a.charge_id;
    if ch.id is not null and ch.voided_at is null then
      update public.charges set voided_at = now(), voided_by = p_staff, void_reason = p_reason where id = ch.id;
    end if;
    if ch.kind = 'package' then
      -- أُلغيت الباقة التي بدأها هذا الحضور
      update public.enrollments set pkg_remaining = 0
       where student_id = a.student_id and group_id = a.group_id and status = 'active';
    elsif a.consumed_pkg then
      update public.enrollments set pkg_remaining = pkg_remaining + 1
       where student_id = a.student_id and group_id = a.group_id and status = 'active';
    end if;
  elsif a.consumed_pkg then
    update public.enrollments set pkg_remaining = pkg_remaining + 1
     where student_id = a.student_id and group_id = a.group_id and status = 'active';
  end if;
  update public.attendance set charge_id = null, consumed_pkg = false where id = a.id;
end $$;

-- ---------------------------------------------------------------------------
-- بطاقة الطالب المختصرة (تُعاد بعد كل مسح)
-- ---------------------------------------------------------------------------
create or replace function app.student_card(p_stu public.students, p_ses public.sessions, p_att public.attendance) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_last jsonb;
begin
  select jsonb_build_object('status', a.homework, 'date', se.session_date)
    into v_last
    from public.attendance a join public.sessions se on se.id = a.session_id
   where a.student_id = p_stu.id and a.deleted_at is null and a.homework is not null
     and se.id <> p_ses.id and se.session_date <= p_ses.session_date
   order by se.session_date desc, se.start_time desc limit 1;
  return jsonb_build_object(
    'student', jsonb_build_object('id', p_stu.id, 'name', p_stu.name, 'code', p_stu.code,
                                  'photo_url', p_stu.photo_url, 'status', p_stu.status),
    'group', (select jsonb_build_object('id', g.id, 'name', g.name) from public.groups g where g.id = p_ses.group_id),
    'balance', app.balance_of(p_stu.id),
    'last_homework', v_last,
    'attendance', case when p_att.id is null then null else
        jsonb_build_object('id', p_att.id, 'status', p_att.status, 'homework', p_att.homework,
                           'scanned_at', p_att.scanned_at, 'is_guest', p_att.is_guest) end
  );
end $$;

-- ---------------------------------------------------------------------------
-- حصص اليوم (قراءة؛ تحترم RLS)
-- ---------------------------------------------------------------------------
create or replace function public.get_today(p_date date default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare
  v_org uuid := app.my_org();
  d date;
begin
  if v_org is null then
    perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff');
  end if;
  d := coalesce(p_date, app.org_today(v_org));
  return jsonb_build_object(
    'date', d,
    'sessions', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.start_time, x.group_name)
        from (
          select s.id, s.group_id, g.name as group_name, g.grade, g.next_homework, s.center_id, c.name as center_name,
                 to_char(s.start_time, 'HH24:MI') as start_time, to_char(s.end_time, 'HH24:MI') as end_time,
                 s.status, s.kind, s.price, s.note,
                 (select count(*) from public.enrollments e
                   where e.group_id = s.group_id and e.status = 'active' and e.starts_on <= s.session_date) as expected,
                 (select count(*) from public.attendance a
                   where a.session_id = s.id and a.deleted_at is null and a.status in ('present', 'late')) as present,
                 (select coalesce(sum(p.amount), 0) from public.payments p
                   where p.session_id = s.id and p.voided_at is null) as collected
            from public.sessions s
            join public.groups g on g.id = s.group_id
            join public.centers c on c.id = s.center_id
           where s.session_date = d
        ) x), '[]'::jsonb),
    'collected_today', coalesce((select sum(p.amount) from public.payments p where p.paid_on = d and p.voided_at is null), 0)
  );
end $$;

-- ---------------------------------------------------------------------------
-- قائمة طلاب الحصة (المتوقعون + من حضر) — تُستخدم للعدّاد والقوائم ووضع عدم الاتصال
-- ---------------------------------------------------------------------------
create or replace function public.session_roster(p_session_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  ses public.sessions;
  g public.groups;
  v_rows jsonb;
  v_counts jsonb;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then
    perform app.fail('الحصة غير موجودة.', 'session_not_found');
  end if;
  perform app.assert_center(s, ses.center_id);
  select * into g from public.groups where id = ses.group_id;

  with exp as (
    select e.student_id from public.enrollments e
     where e.group_id = ses.group_id and e.status = 'active' and e.starts_on <= ses.session_date
  ), att as (
    select * from public.attendance a where a.session_id = ses.id and a.deleted_at is null
  ), ids as (
    select student_id, bool_or(enrolled) as enrolled
      from (select student_id, true as enrolled from exp union all select student_id, false from att) u
     group by student_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'student_id', st.id, 'name', st.name, 'code', st.code, 'photo_url', st.photo_url, 'student_status', st.status,
           'enrolled', ids.enrolled,
           'attendance_id', a.id, 'status', a.status, 'scanned_at', a.scanned_at, 'homework', a.homework,
           'is_guest', coalesce(a.is_guest, false), 'method', a.method,
           'balance', app.balance_of(st.id)
         ) order by st.name), '[]'::jsonb)
    into v_rows
    from ids
    join public.students st on st.id = ids.student_id and st.deleted_at is null
    left join att a on a.student_id = st.id;

  select jsonb_build_object(
           'expected', (select count(*) from public.enrollments e
                         where e.group_id = ses.group_id and e.status = 'active' and e.starts_on <= ses.session_date),
           'present',  count(*) filter (where a.status in ('present', 'late')),
           'late',     count(*) filter (where a.status = 'late'),
           'excused',  count(*) filter (where a.status = 'excused'),
           'absent',   count(*) filter (where a.status = 'absent'),
           'guests',   count(*) filter (where a.is_guest and a.status in ('present', 'late')),
           'collected', (select coalesce(sum(p.amount), 0) from public.payments p where p.session_id = ses.id and p.voided_at is null)
         )
    into v_counts
    from public.attendance a where a.session_id = ses.id and a.deleted_at is null;

  return jsonb_build_object(
    'session', jsonb_build_object(
        'id', ses.id, 'group_id', ses.group_id, 'group_name', g.name, 'grade', g.grade, 'billing_mode', g.billing_mode,
        'next_homework', g.next_homework,
        'center_id', ses.center_id, 'center_name', (select name from public.centers where id = ses.center_id),
        'date', ses.session_date, 'start_time', to_char(ses.start_time, 'HH24:MI'), 'end_time', to_char(ses.end_time, 'HH24:MI'),
        'status', ses.status, 'kind', ses.kind, 'price', ses.price, 'note', ses.note),
    'counts', v_counts,
    'rows', v_rows
  );
end $$;

-- ---------------------------------------------------------------------------
-- تسجيل الحضور بمسح الكارت أو كتابة الكود أو اختيار الطالب
-- (يعيد دائمًا نتيجة منظّمة: level = green | yellow | red)
-- ---------------------------------------------------------------------------
create or replace function public.checkin(
  p_session_id uuid,
  p_code text default null,
  p_student_id uuid default null,
  p_method text default 'qr',
  p_at timestamptz default null,
  p_force boolean default false
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  ses public.sessions;
  stu public.students;
  crd public.cards;
  enr public.enrollments;
  att public.attendance;
  v_code text := nullif(btrim(app.norm_digits(coalesce(p_code, ''))), '');
  v_now timestamptz := least(coalesce(p_at, now()), now());
  v_status text := 'present';
  v_guest boolean := false;
  v_method text := case when p_method in ('qr', 'code', 'manual') then p_method else 'manual' end;
  v_late int := coalesce(nullif(app.org_setting(s.org_id, 'late_minutes', '0'), '')::int, 0);
  v_tz text;
  v_local timestamp;
  v_billed numeric := 0;
  v_warn jsonb := '[]'::jsonb;
  v_groups text;
  v_reason text;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then
    return app.res('red', 'session_not_found', 'الحصة غير موجودة.');
  end if;
  perform app.assert_center(s, ses.center_id);
  if ses.status = 'cancelled' then
    return app.res('red', 'session_cancelled', 'هذه الحصة ملغاة.');
  end if;
  if ses.status = 'closed' then
    return app.res('red', 'session_closed', 'الحصة مغلقة — أعد فتحها لتسجيل الحضور.');
  end if;

  -- تحديد الطالب
  if p_student_id is not null then
    select * into stu from public.students where id = p_student_id and org_id = s.org_id;
    if stu.id is null or stu.deleted_at is not null then
      return app.res('red', 'student_not_found', 'الطالب غير موجود.');
    end if;
  elsif v_code is not null then
    select * into crd from public.cards where org_id = s.org_id and code = v_code;
    if crd.id is null then
      return app.res('red', 'unknown_code', 'الكود ' || v_code || ' غير موجود بين الكروت المطبوعة.', jsonb_build_object('code', v_code));
    end if;
    if crd.status = 'new' then
      return app.res('yellow', 'unregistered', 'كارت جديد غير مسجّل لأي طالب — أكمل التسجيل.', jsonb_build_object('code', v_code));
    end if;
    select * into stu from public.students where id = crd.student_id and org_id = s.org_id;
    if crd.status = 'void' then
      return app.res('red', 'void_card', 'كارت ملغى (بدل فاقد). اطلب من الطالب كارته الجديد.',
                     jsonb_build_object('code', v_code, 'student_name', stu.name, 'current_code', stu.code));
    end if;
    if stu.id is null or stu.deleted_at is not null then
      return app.res('red', 'student_not_found', 'الطالب غير موجود.');
    end if;
  else
    return app.res('red', 'no_input', 'اكتب الكود أو امسح الكارت.');
  end if;

  -- تسجيل مكرر؟
  select * into att from public.attendance where session_id = ses.id and student_id = stu.id and deleted_at is null;
  if att.id is not null and att.status in ('present', 'late') then
    return app.res('yellow', 'duplicate', 'تم تسجيل ' || stu.name || ' من قبل في هذه الحصة.',
                   app.student_card(stu, ses, att));
  end if;

  -- هل هو مسجّل في مجموعة الحصة؟
  select * into enr from public.enrollments where student_id = stu.id and group_id = ses.group_id and status = 'active';
  v_guest := enr.id is null;

  if (v_guest or stu.status <> 'active') and not coalesce(p_force, false) then
    select string_agg(g.name, '، ') into v_groups
      from public.enrollments e join public.groups g on g.id = e.group_id
     where e.student_id = stu.id and e.status in ('active', 'paused') and g.deleted_at is null;
    v_reason := case
      when stu.status = 'paused' then 'paused'
      when stu.status = 'withdrawn' then 'withdrawn'
      else 'other_group' end;
    return app.res('yellow', 'needs_confirm',
      case v_reason
        when 'paused' then 'الطالب موقوف مؤقتًا. هل تسجّل حضوره؟'
        when 'withdrawn' then 'الطالب منسحب. هل تسجّل حضوره؟'
        else 'الطالب من مجموعة أخرى' || coalesce(' (' || v_groups || ')', '') || '. تسجيله كضيف؟' end,
      app.student_card(stu, ses, null) || jsonb_build_object('reason', v_reason, 'groups', v_groups));
  end if;

  -- التأخر التلقائي
  if v_late > 0 then
    select timezone into v_tz from public.orgs where id = s.org_id;
    v_local := v_now at time zone coalesce(v_tz, 'Africa/Cairo');
    if v_local::date = ses.session_date and v_local::time > ses.start_time + make_interval(mins => v_late) then
      v_status := 'late';
    end if;
  end if;

  if att.id is not null then
    update public.attendance
       set status = v_status, scanned_at = v_now, method = v_method, is_guest = v_guest, created_by = s.id, updated_at = now()
     where id = att.id
     returning * into att;
  else
    insert into public.attendance (org_id, session_id, student_id, group_id, center_id, status, scanned_at, method, is_guest, created_by)
    values (s.org_id, ses.id, stu.id, ses.group_id, ses.center_id, v_status, v_now, v_method, v_guest, s.id)
    returning * into att;
  end if;

  v_billed := app.bill_attendance(att.id, s.id);
  select * into att from public.attendance where id = att.id;

  if v_guest then
    v_warn := v_warn || to_jsonb('ضيف: ليس من هذه المجموعة'::text);
  end if;
  if v_status = 'late' then
    v_warn := v_warn || to_jsonb('حضر متأخرًا'::text);
  end if;
  if stu.status <> 'active' then
    v_warn := v_warn || to_jsonb(case stu.status when 'paused' then 'الطالب موقوف مؤقتًا' else 'الطالب منسحب' end);
  end if;

  return app.res(case when jsonb_array_length(v_warn) > 0 then 'yellow' else 'green' end,
                 'ok', 'تم تسجيل الحضور',
                 app.student_card(stu, ses, att) || jsonb_build_object('billed', v_billed, 'warnings', v_warn, 'late', v_status = 'late'));
end $$;

-- ---------------------------------------------------------------------------
-- حالة الواجب: كامل / ناقص / مش معمول
-- ---------------------------------------------------------------------------
create or replace function public.set_homework(p_attendance_id uuid, p_status text) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.attendance;
begin
  if p_status is not null and p_status not in ('complete', 'partial', 'none') then
    perform app.fail('حالة الواجب غير صالحة.', 'invalid_homework');
  end if;
  select * into a from public.attendance where id = p_attendance_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('سجل الحضور غير موجود.', 'attendance_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  update public.attendance set homework = p_status, homework_at = case when p_status is null then null else now() end
   where id = a.id;
  return jsonb_build_object('ok', true, 'attendance_id', a.id, 'homework', p_status, 'previous', a.homework);
end $$;

-- ---------------------------------------------------------------------------
-- التراجع عن تسجيل حضور (حذف ناعم) — المساعد لما سجّله هو خلال 15 دقيقة، والمالك دائمًا
-- ---------------------------------------------------------------------------
create or replace function public.uncheckin(p_attendance_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.attendance;
begin
  select * into a from public.attendance where id = p_attendance_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('سجل الحضور غير موجود.', 'attendance_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  if s.role <> 'owner' and (a.created_by is distinct from s.id or a.created_at < now() - interval '15 minutes') then
    perform app.fail('لا يمكنك التراجع بعد انتهاء المهلة. اطلب من المعلم.', 'undo_window');
  end if;
  perform app.unbill_attendance(a.id, s.id, 'تراجع عن الحضور');
  update public.attendance set deleted_at = now() where id = a.id;
  return jsonb_build_object('ok', true);
end $$;

-- تغيير حالة الحضور: حاضر / غائب / بعذر
create or replace function public.set_attendance_status(p_attendance_id uuid, p_status text) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.attendance;
  v_billed numeric := 0;
begin
  if p_status not in ('present', 'late', 'absent', 'excused') then
    perform app.fail('حالة الحضور غير صالحة.', 'invalid_status');
  end if;
  select * into a from public.attendance where id = p_attendance_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('سجل الحضور غير موجود.', 'attendance_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  if a.status in ('present', 'late') and p_status in ('absent', 'excused')
     and s.role <> 'owner' and (a.created_by is distinct from s.id or a.created_at < now() - interval '15 minutes') then
    perform app.fail('لا يمكنك تحويل الحاضر إلى غائب بعد انتهاء المهلة. اطلب من المعلم.', 'undo_window');
  end if;
  if a.status in ('present', 'late') and p_status in ('absent', 'excused') then
    perform app.unbill_attendance(a.id, s.id, 'تحويل إلى ' || p_status);
  end if;
  update public.attendance
     set status = p_status, scanned_at = case when p_status in ('present', 'late') then coalesce(scanned_at, now()) else scanned_at end,
         method = case when a.method = 'auto' and p_status in ('present', 'late') then 'manual' else method end
   where id = a.id;
  if p_status in ('present', 'late') and a.status not in ('present', 'late') then
    v_billed := app.bill_attendance(a.id, s.id);
  end if;
  return jsonb_build_object('ok', true, 'status', p_status, 'billed', v_billed);
end $$;

-- ---------------------------------------------------------------------------
-- إغلاق الحصة (الغياب التلقائي) وإعادة فتحها
-- ---------------------------------------------------------------------------
create or replace function public.close_session(p_session_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  ses public.sessions;
  v_abs int;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then perform app.fail('الحصة غير موجودة.', 'session_not_found'); end if;
  perform app.assert_center(s, ses.center_id);
  if ses.status = 'cancelled' then perform app.fail('الحصة ملغاة.', 'session_cancelled'); end if;

  insert into public.attendance (org_id, session_id, student_id, group_id, center_id, status, method, created_by)
  select s.org_id, ses.id, e.student_id, ses.group_id, ses.center_id, 'absent', 'auto', s.id
    from public.enrollments e
    join public.students st on st.id = e.student_id and st.deleted_at is null and st.status = 'active'
   where e.group_id = ses.group_id and e.status = 'active' and e.starts_on <= ses.session_date
     and not exists (select 1 from public.attendance a
                      where a.session_id = ses.id and a.student_id = e.student_id and a.deleted_at is null);
  get diagnostics v_abs = row_count;

  update public.sessions set status = 'closed', closed_at = now(), closed_by = s.id where id = ses.id;
  return jsonb_build_object('ok', true, 'auto_absent', v_abs,
    'present', (select count(*) from public.attendance where session_id = ses.id and deleted_at is null and status in ('present', 'late')),
    'absent',  (select count(*) from public.attendance where session_id = ses.id and deleted_at is null and status = 'absent'));
end $$;

create or replace function public.reopen_session(p_session_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.staff_or_fail(); ses public.sessions;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then perform app.fail('الحصة غير موجودة.', 'session_not_found'); end if;
  perform app.assert_center(s, ses.center_id);
  if ses.status = 'closed' then
    update public.sessions set status = 'open', closed_at = null, closed_by = null where id = ses.id;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- التحصيل والمستحقات
-- ---------------------------------------------------------------------------
create or replace function public.collect_payment(
  p_student_id uuid,
  p_amount numeric,
  p_session_id uuid default null,
  p_client_id uuid default null,
  p_note text default null,
  p_method text default 'cash'
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  ses public.sessions;
  v_center uuid;
  v_pay public.payments;
  v_no int;
  v_amount numeric := round(coalesce(p_amount, 0), 2);
begin
  if s.role <> 'owner' and not s.can_collect then
    perform app.fail('ليست لديك صلاحية التحصيل.', 'no_collect');
  end if;
  if v_amount <= 0 or v_amount > 1000000 then
    perform app.fail('المبلغ غير صالح.', 'invalid_amount');
  end if;
  if p_method not in ('cash', 'transfer', 'other') then
    perform app.fail('طريقة الدفع غير صالحة.', 'invalid_method');
  end if;
  -- تكرار الإرسال (اتصال ضعيف): نفس المعرّف يعيد نفس الإيصال
  if p_client_id is not null then
    select * into v_pay from public.payments where org_id = s.org_id and client_id = p_client_id;
    if v_pay.id is not null then
      return jsonb_build_object('ok', true, 'duplicate', true, 'payment_id', v_pay.id, 'receipt_no', v_pay.receipt_no,
                                'amount', v_pay.amount, 'balance_after', app.balance_of(v_pay.student_id));
    end if;
  end if;
  select * into stu from public.students where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  if p_session_id is not null then
    select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
    if ses.id is null then perform app.fail('الحصة غير موجودة.', 'session_not_found'); end if;
    v_center := ses.center_id;
  else
    v_center := stu.center_id;
  end if;
  perform app.assert_center(s, v_center);
  v_no := app.next_counter(s.org_id, 'receipt');
  insert into public.payments (org_id, student_id, center_id, session_id, amount, method, note, receipt_no, paid_on, collected_by, client_id)
  values (s.org_id, stu.id, v_center, ses.id, v_amount, p_method, nullif(btrim(coalesce(p_note, '')), ''), v_no,
          app.org_today(s.org_id), s.id, p_client_id)
  returning * into v_pay;
  return jsonb_build_object('ok', true, 'duplicate', false, 'payment_id', v_pay.id, 'receipt_no', v_no, 'amount', v_amount,
                            'balance_after', app.balance_of(stu.id), 'student_name', stu.name);
end $$;

create or replace function public.void_payment(p_payment_id uuid, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  p public.payments;
begin
  perform app.money_or_fail();
  select * into p from public.payments where id = p_payment_id and org_id = s.org_id and voided_at is null;
  if p.id is null then perform app.fail('الدفعة غير موجودة.', 'payment_not_found'); end if;
  perform app.assert_center(s, p.center_id);
  if s.role <> 'owner' and (p.collected_by is distinct from s.id or p.created_at < now() - interval '15 minutes') then
    perform app.fail('لا يمكنك إلغاء الدفعة بعد انتهاء المهلة. اطلب من المعلم.', 'undo_window');
  end if;
  -- بعد أن يرسل المساعد إقفال يومه لا يُلغى إيصال من ذلك اليوم إلا بيد المعلم، حتى لا تختلف العهدة عمّا أُرسل
  if s.role <> 'owner' and exists (select 1 from public.day_closings dc
                                    where dc.staff_id = s.id and dc.closing_date = p.paid_on and dc.status in ('submitted', 'confirmed')) then
    perform app.fail('أرسلتَ إقفال هذا اليوم فلا يمكن إلغاء إيصاله. اطلب من المعلم إلغاءه أو إعادة فتح الإقفال.', 'day_closed');
  end if;
  update public.payments set voided_at = now(), voided_by = s.id, void_reason = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'إلغاء')
   where id = p.id;
  return jsonb_build_object('ok', true, 'balance_after', app.balance_of(p.student_id));
end $$;

-- إضافة مصروف على الطالب (ملزمة، كتاب...) أو تسوية بالسالب (خصم) للمالك
create or replace function public.add_charge(
  p_student_id uuid, p_amount numeric, p_description text, p_kind text default 'extra', p_group_id uuid default null
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  v_amount numeric := round(coalesce(p_amount, 0), 2);
  v_id uuid;
begin
  if p_kind not in ('extra', 'adjustment') then
    perform app.fail('نوع المستحق غير صالح.', 'invalid_kind');
  end if;
  if p_kind = 'adjustment' and s.role <> 'owner' then
    perform app.fail('التسويات والخصومات للمعلم فقط.', 'owner_only');
  end if;
  if p_kind = 'extra' and s.role <> 'owner' and not s.can_collect then
    perform app.fail('ليست لديك صلاحية التحصيل.', 'no_collect');
  end if;
  if v_amount = 0 or abs(v_amount) > 1000000 or (p_kind = 'extra' and v_amount < 0) then
    perform app.fail('المبلغ غير صالح.', 'invalid_amount');
  end if;
  if p_description is null or btrim(p_description) = '' then
    perform app.fail('اكتب بيانًا للمبلغ (مثل: ملزمة الفصل الأول).', 'invalid_description');
  end if;
  select * into stu from public.students where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  perform app.assert_center(s, stu.center_id);
  insert into public.charges (org_id, student_id, center_id, group_id, kind, description, amount, due_on, created_by)
  values (s.org_id, stu.id, stu.center_id, p_group_id, p_kind, btrim(p_description), v_amount, app.org_today(s.org_id), s.id)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'charge_id', v_id, 'balance_after', app.balance_of(stu.id));
end $$;

create or replace function public.void_charge(p_charge_id uuid, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  c public.charges;
begin
  select * into c from public.charges where id = p_charge_id and org_id = s.org_id and voided_at is null;
  if c.id is null then perform app.fail('المستحق غير موجود.', 'charge_not_found'); end if;
  update public.charges set voided_at = now(), voided_by = s.id, void_reason = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'إلغاء')
   where id = c.id;
  return jsonb_build_object('ok', true, 'balance_after', app.balance_of(c.student_id));
end $$;


-- >>>>>>>>>> 05_students.sql
-- ============================================================================
-- 05_students.sql — الكروت، التسجيل لأول مرة، البحث، ملف الطالب، دورة حياة الطالب
-- ============================================================================

create or replace function app.can_see_student(p_staff public.staff, p_student uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from public.students st
     where st.id = p_student and st.org_id = p_staff.org_id
       and (p_staff.role = 'owner'
            or st.center_id = any (p_staff.allowed_centers)
            or exists (select 1 from public.enrollments e where e.student_id = st.id and e.center_id = any (p_staff.allowed_centers)))
  )
$$;

-- ---------------------------------------------------------------------------
-- الكروت: توليد دفعة بأكواد فريدة غير مرتبطة بأي اسم
-- ---------------------------------------------------------------------------
create or replace function public.generate_cards(
  p_start integer default null,
  p_count integer default 100,
  p_len integer default 5,
  p_random boolean default false
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_batch int;
  v_codes text[];
  v_lo bigint;
  v_hi bigint;
  v_conf int;
  v_try int := 0;
begin
  if p_len not in (5, 6) then
    perform app.fail('طول الكود 5 أو 6 أرقام.', 'invalid_length');
  end if;
  if p_count is null or p_count < 1 or p_count > 2000 then
    perform app.fail('العدد بين 1 و2000 كارت في الدفعة الواحدة.', 'invalid_count');
  end if;
  v_lo := power(10, p_len - 1)::bigint;
  v_hi := power(10, p_len)::bigint - 1;

  if coalesce(p_random, false) then
    loop
      v_try := v_try + 1;
      select array_agg(lpad(n::text, p_len, '0')) into v_codes from (
        select distinct n from (
          select (v_lo + floor(random() * (v_hi - v_lo + 1)))::bigint as n from generate_series(1, p_count * 2 + 20)
        ) r
        where not exists (select 1 from public.cards c where c.org_id = s.org_id and c.code = lpad(r.n::text, p_len, '0'))
        limit p_count
      ) t;
      exit when coalesce(array_length(v_codes, 1), 0) = p_count or v_try >= 6;
    end loop;
    if coalesce(array_length(v_codes, 1), 0) <> p_count then
      perform app.fail('تعذر توليد أكواد عشوائية كافية. قلّل العدد أو استخدم 6 أرقام.', 'random_exhausted');
    end if;
  else
    if p_start is null or p_start < 0 then
      select coalesce(max(code::bigint) + 1, v_lo) into p_start from public.cards where org_id = s.org_id and length(code) = p_len;
      if p_start < v_lo then p_start := v_lo; end if;
    end if;
    if p_start::bigint + p_count - 1 > v_hi then
      perform app.fail('الأكواد تتجاوز ' || p_len || ' أرقام. اختر رقم بداية أصغر أو طولًا أكبر.', 'range_overflow');
    end if;
    select count(*) into v_conf from public.cards c
     where c.org_id = s.org_id and c.code between lpad(p_start::text, p_len, '0') and lpad((p_start + p_count - 1)::text, p_len, '0')
       and length(c.code) = p_len;
    if v_conf > 0 then
      perform app.fail('يوجد ' || v_conf || ' كود مطبوع سابقًا ضمن هذا النطاق. اختر رقم بداية آخر.', 'range_taken');
    end if;
    select array_agg(lpad((p_start + i)::text, p_len, '0') order by i) into v_codes from generate_series(0, p_count - 1) i;
  end if;

  v_batch := app.next_counter(s.org_id, 'card_batch');
  insert into public.cards (org_id, code, batch)
  select s.org_id, c, v_batch from unnest(v_codes) c;
  return jsonb_build_object('batch', v_batch, 'count', p_count, 'first', v_codes[1], 'last', v_codes[array_length(v_codes, 1)], 'codes', to_jsonb(v_codes));
end $$;

create or replace function public.list_card_batches() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'batch', b.batch, 'count', b.cnt, 'new', b.n_new, 'used', b.n_used, 'void', b.n_void,
             'first', b.first_code, 'last', b.last_code, 'created_at', b.created_at) order by b.batch desc)
      from (
        select batch, count(*) as cnt,
               count(*) filter (where status = 'new') as n_new,
               count(*) filter (where status = 'used') as n_used,
               count(*) filter (where status = 'void') as n_void,
               min(code) as first_code, max(code) as last_code, min(created_at) as created_at
          from public.cards where org_id = s.org_id group by batch
      ) b), '[]'::jsonb);
end $$;

create or replace function public.batch_codes(p_batch integer) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  return coalesce((select jsonb_agg(jsonb_build_object('code', c.code, 'status', c.status) order by c.code)
                     from public.cards c where c.org_id = s.org_id and c.batch = p_batch), '[]'::jsonb);
end $$;

create or replace function public.void_cards(p_codes text[], p_reason text default null) returns integer
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail(); n int;
begin
  update public.cards set status = 'void', voided_at = now(), void_reason = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'إلغاء كارت غير مستخدم')
   where org_id = s.org_id and code = any (p_codes) and status = 'new';
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- التسجيل لأول مرة (النواة المشتركة بين التسجيل اليدوي والاستيراد)
-- ---------------------------------------------------------------------------
create or replace function app.register_core(
  s public.staff, p_center uuid, p_group uuid, p_name text, p_sphone text, p_fphone text, p_mphone text,
  p_code text, p_primary text, p_photo text, p_special numeric, p_free boolean, p_disc numeric, p_auto_card boolean default false
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_sp text; v_fp text; v_mp text;
  v_code text := nullif(btrim(app.norm_digits(coalesce(p_code, ''))), '');
  g public.groups;
  crd public.cards;
  stu public.students;
  v_primary text;
  v_warn jsonb := '[]'::jsonb;
  v_dup record;
  v_enr uuid;
  v_today date := app.org_today(s.org_id);
begin
  perform app.assert_center(s, p_center);
  if length(v_name) < 2 then
    perform app.fail('اكتب اسم الطالب.', 'invalid_name');
  end if;
  v_sp := app.phone_or_fail(p_sphone, 'الطالب');
  v_fp := app.phone_or_fail(p_fphone, 'الأب');
  v_mp := app.phone_or_fail(p_mphone, 'الأم');
  if v_sp is null and v_fp is null and v_mp is null then
    perform app.fail('أدخل رقم هاتف واحدًا على الأقل (الطالب أو الأب أو الأم).', 'phone_required');
  end if;
  if p_group is not null then
    select * into g from public.groups where id = p_group and org_id = s.org_id and deleted_at is null;
    if g.id is null or g.center_id <> p_center then
      perform app.fail('المجموعة غير موجودة في هذا السنتر.', 'group_not_found');
    end if;
  end if;
  if s.role <> 'owner' and (coalesce(p_free, false) or p_special is not null or coalesce(p_disc, 0) > 0) then
    perform app.fail('الأسعار الخاصة والخصومات للمعلم فقط.', 'owner_only');
  end if;
  if p_photo is not null and p_photo not like s.org_id::text || '/%' then
    perform app.fail('مسار الصورة غير صالح.', 'invalid_photo');
  end if;

  -- الكارت
  if v_code is null and p_auto_card then
    select * into crd from public.cards where org_id = s.org_id and status = 'new' order by batch, code limit 1 for update skip locked;
    if crd.id is null then perform app.fail('لا توجد كروت جديدة متاحة. اطبع دفعة جديدة.', 'no_free_cards'); end if;
    v_code := crd.code;
  end if;
  if v_code is null then
    perform app.fail('أدخل كود الكارت أو امسحه.', 'code_required');
  end if;
  select * into crd from public.cards where org_id = s.org_id and code = v_code for update;
  if crd.id is null then
    perform app.fail('الكود ' || v_code || ' غير مطبوع في المنصة.', 'code_unknown');
  elsif crd.status = 'used' then
    perform app.fail('الكود ' || v_code || ' مستخدم لطالب آخر: ' || coalesce((select name from public.students where id = crd.student_id), '؟'), 'code_used');
  elsif crd.status = 'void' then
    perform app.fail('الكود ' || v_code || ' كارت ملغى.', 'code_void');
  end if;

  v_primary := case when p_primary = 'mother' then 'mother' else 'father' end;
  if v_primary = 'father' and v_fp is null and v_mp is not null then v_primary := 'mother'; end if;
  if v_primary = 'mother' and v_mp is null and v_fp is not null then v_primary := 'father'; end if;

  -- تنبيه إن تكرر رقم الطالب نفسه أو اسمه (رقم ولي الأمر قد يتكرر للإخوة فلا نُنبّه عليه)
  if v_sp is not null then
    for v_dup in
      select id, name, code from public.students
       where org_id = s.org_id and deleted_at is null and student_phone = v_sp limit 3
    loop
      v_warn := v_warn || jsonb_build_object('type', 'dup_student_phone', 'student_id', v_dup.id, 'name', v_dup.name, 'code', v_dup.code);
    end loop;
  end if;
  for v_dup in
    select id, name, code from public.students
     where org_id = s.org_id and deleted_at is null and search_name = app.norm_ar(v_name) limit 3
  loop
    v_warn := v_warn || jsonb_build_object('type', 'dup_name', 'student_id', v_dup.id, 'name', v_dup.name, 'code', v_dup.code);
  end loop;

  insert into public.students (org_id, center_id, code, name, student_phone, father_phone, mother_phone,
                               primary_guardian, photo_url, joined_on, created_by)
  values (s.org_id, p_center, v_code, v_name, v_sp, v_fp, v_mp, v_primary, p_photo, v_today, s.id)
  returning * into stu;

  update public.cards set status = 'used', student_id = stu.id, used_at = now() where id = crd.id;

  if g.id is not null then
    insert into public.enrollments (org_id, student_id, group_id, center_id, starts_on, special_price, is_free, discount_pct)
    values (s.org_id, stu.id, g.id, g.center_id, v_today, p_special, coalesce(p_free, false), coalesce(p_disc, 0))
    returning id into v_enr;
    if g.billing_mode = 'monthly' then
      perform app.ensure_monthly_charges(s.org_id, v_today, g.id);
    end if;
  end if;

  return jsonb_build_object(
    'student_id', stu.id, 'name', stu.name, 'code', stu.code, 'enrollment_id', v_enr,
    'group', case when g.id is null then null else jsonb_build_object('id', g.id, 'name', g.name) end,
    'center', (select jsonb_build_object('id', c.id, 'name', c.name) from public.centers c where c.id = p_center),
    'warnings', v_warn);
end $$;

create or replace function public.register_student(
  p_center_id uuid,
  p_group_id uuid,
  p_name text,
  p_student_phone text default null,
  p_father_phone text default null,
  p_mother_phone text default null,
  p_code text default null,
  p_primary text default 'father',
  p_photo_path text default null,
  p_special_price numeric default null,
  p_is_free boolean default false,
  p_discount_pct numeric default 0
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.staff_or_fail();
begin
  return app.register_core(s, p_center_id, p_group_id, p_name, p_student_phone, p_father_phone, p_mother_phone,
                           p_code, p_primary, p_photo_path, p_special_price, p_is_free, p_discount_pct);
end $$;

-- استيراد الطلاب الحاليين دفعة واحدة (المالك)
create or replace function public.import_students(p_rows jsonb, p_center_id uuid, p_group_id uuid default null, p_auto_cards boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  r jsonb;
  i int := 0;
  v_res jsonb;
  v_out jsonb := '[]'::jsonb;
  v_ok int := 0;
  v_err int := 0;
begin
  if jsonb_typeof(p_rows) <> 'array' then perform app.fail('صيغة البيانات غير صالحة.', 'invalid_rows'); end if;
  if jsonb_array_length(p_rows) > 500 then perform app.fail('الحد الأقصى 500 صف في المرة الواحدة.', 'too_many_rows'); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      v_res := app.register_core(s, p_center_id, p_group_id, r ->> 'name', r ->> 'student_phone', r ->> 'father_phone',
                                 r ->> 'mother_phone', r ->> 'code', coalesce(r ->> 'primary', 'father'), null, null, false, 0, p_auto_cards);
      v_ok := v_ok + 1;
      v_out := v_out || jsonb_build_object('row', i, 'ok', true, 'student_id', v_res ->> 'student_id', 'code', v_res ->> 'code', 'warnings', v_res -> 'warnings');
    exception when others then
      v_err := v_err + 1;
      v_out := v_out || jsonb_build_object('row', i, 'ok', false, 'error', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('ok', v_ok, 'failed', v_err, 'rows', v_out);
end $$;

-- ---------------------------------------------------------------------------
-- تعديل بيانات الطالب وبدل الفاقد
-- ---------------------------------------------------------------------------
create or replace function public.update_student(p_student_id uuid, p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  v_photo text;
begin
  if not app.can_see_student(s, p_student_id) then
    perform app.fail('الطالب غير موجود أو غير مسموح لك.', 'student_not_found');
  end if;
  select * into stu from public.students where id = p_student_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  if p ? 'photo_url' then
    v_photo := nullif(p ->> 'photo_url', '');
    if v_photo is not null and v_photo not like s.org_id::text || '/%' then
      perform app.fail('مسار الصورة غير صالح.', 'invalid_photo');
    end if;
  end if;
  update public.students set
    name = coalesce(nullif(btrim(p ->> 'name'), ''), name),
    student_phone = case when p ? 'student_phone' then nullif(btrim(p ->> 'student_phone'), '') else student_phone end,
    father_phone  = case when p ? 'father_phone'  then nullif(btrim(p ->> 'father_phone'), '')  else father_phone end,
    mother_phone  = case when p ? 'mother_phone'  then nullif(btrim(p ->> 'mother_phone'), '')  else mother_phone end,
    primary_guardian = case when p ->> 'primary_guardian' in ('father', 'mother') then p ->> 'primary_guardian' else primary_guardian end,
    notes = case when p ? 'notes' then nullif(btrim(p ->> 'notes'), '') else notes end,
    photo_url = case when p ? 'photo_url' then v_photo else photo_url end
   where id = stu.id;
  return jsonb_build_object('ok', true);
end $$;

-- بدل فاقد: يُربط كود جديد بنفس الطالب ويُلغى القديم
create or replace function public.replace_card(p_student_id uuid, p_new_code text) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  v_new text := nullif(btrim(app.norm_digits(coalesce(p_new_code, ''))), '');
  crd public.cards;
  v_old text;
begin
  if not app.can_see_student(s, p_student_id) then
    perform app.fail('الطالب غير موجود أو غير مسموح لك.', 'student_not_found');
  end if;
  select * into stu from public.students where id = p_student_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  if v_new is null then perform app.fail('أدخل كود الكارت الجديد أو امسحه.', 'code_required'); end if;
  select * into crd from public.cards where org_id = s.org_id and code = v_new for update;
  if crd.id is null then perform app.fail('الكود ' || v_new || ' غير مطبوع في المنصة.', 'code_unknown');
  elsif crd.status = 'used' then perform app.fail('الكود ' || v_new || ' مستخدم لطالب آخر.', 'code_used');
  elsif crd.status = 'void' then perform app.fail('الكود ' || v_new || ' كارت ملغى.', 'code_void');
  end if;
  v_old := stu.code;
  update public.cards set status = 'void', voided_at = now(), void_reason = 'بدل فاقد' where org_id = s.org_id and code = v_old;
  update public.cards set status = 'used', student_id = stu.id, used_at = now() where id = crd.id;
  update public.students set code = v_new where id = stu.id;
  return jsonb_build_object('ok', true, 'old_code', v_old, 'new_code', v_new);
end $$;

-- ---------------------------------------------------------------------------
-- دورة حياة الطالب: تسجيل في مجموعة، نقل، إيقاف، انسحاب، حذف ناعم
-- ---------------------------------------------------------------------------
create or replace function public.enroll_student(p_student_id uuid, p_group_id uuid, p jsonb default '{}'::jsonb) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  stu public.students;
  g public.groups;
  v_id uuid;
  v_today date := app.org_today(s.org_id);
begin
  select * into stu from public.students where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  select * into g from public.groups where id = p_group_id and org_id = s.org_id and deleted_at is null;
  if g.id is null then perform app.fail('المجموعة غير موجودة.', 'group_not_found'); end if;
  if exists (select 1 from public.enrollments where student_id = stu.id and group_id = g.id and status <> 'ended') then
    perform app.fail('الطالب مسجّل بالفعل في هذه المجموعة.', 'already_enrolled');
  end if;
  insert into public.enrollments (org_id, student_id, group_id, center_id, starts_on, special_price, is_free, discount_pct, note)
  values (s.org_id, stu.id, g.id, g.center_id, v_today,
          nullif(p ->> 'special_price', '')::numeric, coalesce((p ->> 'is_free')::boolean, false),
          coalesce(nullif(p ->> 'discount_pct', '')::numeric, 0), nullif(btrim(coalesce(p ->> 'note', '')), ''))
  returning id into v_id;
  if g.billing_mode = 'monthly' then perform app.ensure_monthly_charges(s.org_id, v_today, g.id); end if;
  return v_id;
end $$;

create or replace function public.update_enrollment(p_enrollment_id uuid, p jsonb) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  update public.enrollments set
    special_price = case when p ? 'special_price' then nullif(p ->> 'special_price', '')::numeric else special_price end,
    is_free = coalesce((p ->> 'is_free')::boolean, is_free),
    discount_pct = coalesce(nullif(p ->> 'discount_pct', '')::numeric, discount_pct),
    note = case when p ? 'note' then nullif(btrim(p ->> 'note'), '') else note end
   where id = p_enrollment_id and org_id = s.org_id and status <> 'ended';
  if not found then perform app.fail('التسجيل غير موجود.', 'enrollment_not_found'); end if;
end $$;

create or replace function public.end_enrollment(p_enrollment_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  update public.enrollments set status = 'ended', ends_on = app.org_today(s.org_id)
   where id = p_enrollment_id and org_id = s.org_id and status <> 'ended';
end $$;

create or replace function public.move_student(p_student_id uuid, p_from_group_id uuid, p_to_group_id uuid) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  old public.enrollments;
  g public.groups;
  v_id uuid;
  v_today date := app.org_today(s.org_id);
begin
  select * into old from public.enrollments
   where student_id = p_student_id and group_id = p_from_group_id and org_id = s.org_id and status <> 'ended';
  if old.id is null then perform app.fail('الطالب غير مسجّل في المجموعة الحالية.', 'enrollment_not_found'); end if;
  select * into g from public.groups where id = p_to_group_id and org_id = s.org_id and deleted_at is null;
  if g.id is null then perform app.fail('المجموعة الجديدة غير موجودة.', 'group_not_found'); end if;
  if exists (select 1 from public.enrollments where student_id = p_student_id and group_id = g.id and status <> 'ended') then
    perform app.fail('الطالب مسجّل بالفعل في المجموعة الجديدة.', 'already_enrolled');
  end if;
  update public.enrollments set status = 'ended', ends_on = v_today where id = old.id;
  insert into public.enrollments (org_id, student_id, group_id, center_id, status, starts_on, special_price, is_free, discount_pct)
  values (s.org_id, p_student_id, g.id, g.center_id, old.status, v_today, old.special_price, old.is_free, old.discount_pct)
  returning id into v_id;
  update public.students set center_id = g.center_id where id = p_student_id;
  if g.billing_mode = 'monthly' then perform app.ensure_monthly_charges(s.org_id, v_today, g.id); end if;
  return v_id;
end $$;

create or replace function public.set_student_status(p_student_id uuid, p_status text) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail(); v_today date := app.org_today(s.org_id);
begin
  if p_status not in ('active', 'paused', 'withdrawn') then
    perform app.fail('الحالة غير صالحة.', 'invalid_status');
  end if;
  update public.students set status = p_status where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if not found then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  if p_status = 'paused' then
    update public.enrollments set status = 'paused' where student_id = p_student_id and status = 'active';
  elsif p_status = 'withdrawn' then
    update public.enrollments set status = 'ended', ends_on = v_today where student_id = p_student_id and status <> 'ended';
  else
    update public.enrollments set status = 'active' where student_id = p_student_id and status = 'paused';
  end if;
end $$;

create or replace function public.delete_student(p_student_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  update public.students set deleted_at = now() where id = p_student_id and org_id = s.org_id and deleted_at is null;
  update public.enrollments set status = 'ended', ends_on = app.org_today(s.org_id)
   where student_id = p_student_id and org_id = s.org_id and status <> 'ended';
end $$;

-- ---------------------------------------------------------------------------
-- البحث الموحد: الاسم أو الكود أو أي رقم هاتف مسجل (قراءة؛ تحترم RLS)
-- ---------------------------------------------------------------------------
create or replace function public.search_students(p_q text, p_limit integer default 20) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare
  v_q text := btrim(coalesce(p_q, ''));
  v_digits text := regexp_replace(app.norm_digits(v_q), '\D', '', 'g');
  v_norm text := app.norm_ar(v_q);
  v_tokens text[];
  v_limit int := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_res jsonb;
begin
  if app.my_org() is null then
    perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff');
  end if;
  if v_q = '' then return '[]'::jsonb; end if;

  if v_q ~ '^[\s0-9٠-٩۰-۹+\-]+$' and v_digits <> '' then
    select coalesce(jsonb_agg(to_jsonb(r) order by r.rank, r.name), '[]'::jsonb) into v_res from (
      select st.id, st.name, st.code, st.status, st.center_id, c.name as center_name,
             app.balance_of(st.id) as balance,
             (select string_agg(g.name, '، ') from public.enrollments e join public.groups g on g.id = e.group_id
               where e.student_id = st.id and e.status in ('active', 'paused')) as groups,
             case when st.code = v_digits then 'code'
                  when st.code like v_digits || '%' then 'code'
                  else 'phone' end as matched,
             case when st.code = v_digits then 0 when st.code like v_digits || '%' then 1 else 2 end as rank,
             case when st.student_phone like '%' || v_digits || '%' then st.student_phone
                  when st.father_phone like '%' || v_digits || '%' then st.father_phone
                  when st.mother_phone like '%' || v_digits || '%' then st.mother_phone end as phone
        from public.students st join public.centers c on c.id = st.center_id
       where st.deleted_at is null
         and (st.code = v_digits
              or (length(v_digits) >= 2 and st.code like v_digits || '%')
              or (length(v_digits) >= 4 and (st.student_phone like '%' || v_digits || '%'
                                              or st.father_phone like '%' || v_digits || '%'
                                              or st.mother_phone like '%' || v_digits || '%')))
       order by 9, st.name
       limit v_limit
    ) r;
  else
    v_tokens := regexp_split_to_array(replace(replace(v_norm, '%', ''), '_', ''), ' ');
    select coalesce(jsonb_agg(to_jsonb(r) order by r.rank, r.name), '[]'::jsonb) into v_res from (
      select st.id, st.name, st.code, st.status, st.center_id, c.name as center_name,
             app.balance_of(st.id) as balance,
             (select string_agg(g.name, '، ') from public.enrollments e join public.groups g on g.id = e.group_id
               where e.student_id = st.id and e.status in ('active', 'paused')) as groups,
             'name'::text as matched,
             case when st.search_name like v_tokens[1] || '%' then 0 else 1 end as rank,
             null::text as phone
        from public.students st join public.centers c on c.id = st.center_id
       where st.deleted_at is null
         and not exists (select 1 from unnest(v_tokens) t where t <> '' and st.search_name not like '%' || t || '%')
       order by 10, st.name
       limit v_limit
    ) r;
  end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------------------
-- ملف الطالب: رأس + الحضور + الواجب + الدرجات + الحساب
-- ---------------------------------------------------------------------------
create or replace function public.student_profile(p_student_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  v_att jsonb; v_hw jsonb; v_scores jsonb; v_ledger jsonb; v_enr jsonb; v_msgs jsonb; v_cards jsonb; v_bal jsonb;
begin
  if not app.can_see_student(s, p_student_id) then
    perform app.fail('الطالب غير موجود أو غير مسموح لك.', 'student_not_found');
  end if;
  select * into stu from public.students where id = p_student_id;

  select jsonb_build_object(
           'summary', jsonb_build_object(
             'total',   count(*) filter (where a.status <> 'excused'),
             'present', count(*) filter (where a.status in ('present', 'late')),
             'late',    count(*) filter (where a.status = 'late'),
             'absent',  count(*) filter (where a.status = 'absent'),
             'excused', count(*) filter (where a.status = 'excused'),
             'pct', case when count(*) filter (where a.status <> 'excused') = 0 then null
                         else round(100.0 * count(*) filter (where a.status in ('present', 'late'))
                                    / count(*) filter (where a.status <> 'excused')) end),
           'homework', jsonb_build_object(
             'complete', count(*) filter (where a.homework = 'complete'),
             'partial',  count(*) filter (where a.homework = 'partial'),
             'none',     count(*) filter (where a.homework = 'none')),
           'rows', coalesce((
              select jsonb_agg(jsonb_build_object('id', x.id, 'date', x.session_date, 'start_time', to_char(x.start_time, 'HH24:MI'),
                       'group_name', x.group_name, 'status', x.status, 'homework', x.homework, 'is_guest', x.is_guest, 'scanned_at', x.scanned_at)
                       order by x.session_date desc, x.start_time desc)
                from (select a2.id, se.session_date, se.start_time, g.name as group_name, a2.status, a2.homework, a2.is_guest, a2.scanned_at
                        from public.attendance a2 join public.sessions se on se.id = a2.session_id join public.groups g on g.id = se.group_id
                       where a2.student_id = stu.id and a2.deleted_at is null
                       order by se.session_date desc, se.start_time desc limit 60) x), '[]'::jsonb))
    into v_att
    from public.attendance a where a.student_id = stu.id and a.deleted_at is null;

  select coalesce(jsonb_agg(jsonb_build_object(
           'assessment_id', x.aid, 'title', x.title, 'kind', x.kind, 'held_on', x.held_on, 'group_name', x.group_name,
           'score', x.score, 'total', x.total, 'absent', x.absent,
           'pct', case when x.score is null then null else round(100.0 * x.score / x.total, 1) end,
           'group_avg', x.avg) order by x.held_on desc), '[]'::jsonb)
    into v_scores
    from (select sc.assessment_id as aid, a.title, a.kind, a.held_on, g.name as group_name, sc.score, a.total, sc.absent,
                 (select round(avg(s2.score), 2) from public.scores s2 where s2.assessment_id = a.id and s2.score is not null) as avg
            from public.scores sc join public.assessments a on a.id = sc.assessment_id join public.groups g on g.id = a.group_id
           where sc.student_id = stu.id and a.deleted_at is null
           order by a.held_on desc limit 40) x;

  select coalesce(jsonb_agg(l order by (l ->> 'at') desc), '[]'::jsonb) into v_ledger from (
    (select jsonb_build_object('type', 'charge', 'id', c.id, 'at', c.created_at, 'date', c.due_on,
                               'label', coalesce(c.description, c.kind), 'kind', c.kind, 'amount', c.amount,
                               'voided', c.voided_at is not null) as l
       from public.charges c where c.student_id = stu.id order by c.created_at desc limit 80)
    union all
    (select jsonb_build_object('type', 'payment', 'id', p.id, 'at', p.created_at, 'date', p.paid_on,
                               'label', 'إيصال رقم ' || p.receipt_no, 'receipt_no', p.receipt_no, 'amount', p.amount,
                               'method', p.method, 'by', (select name from public.staff where id = p.collected_by),
                               'voided', p.voided_at is not null) as l
       from public.payments p where p.student_id = stu.id order by p.created_at desc limit 80)
  ) u;

  select jsonb_build_object('charged', coalesce(sum(c.amount) filter (where c.voided_at is null), 0)) into v_bal
    from public.charges c where c.student_id = stu.id;
  v_bal := v_bal || jsonb_build_object(
    'paid', coalesce((select sum(amount) from public.payments where student_id = stu.id and voided_at is null), 0),
    'balance', app.balance_of(stu.id));

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'group_id', g.id, 'group_name', g.name, 'grade', g.grade, 'center_id', c.id, 'center_name', c.name,
           'status', e.status, 'billing_mode', g.billing_mode, 'price', app.enrollment_price(e, g),
           'special_price', e.special_price, 'is_free', e.is_free, 'discount_pct', e.discount_pct,
           'pkg_remaining', e.pkg_remaining, 'starts_on', e.starts_on, 'ends_on', e.ends_on) order by e.status = 'ended', e.starts_on desc), '[]'::jsonb)
    into v_enr
    from public.enrollments e join public.groups g on g.id = e.group_id join public.centers c on c.id = g.center_id
   where e.student_id = stu.id;

  select coalesce(jsonb_agg(jsonb_build_object('kind', m.kind, 'status', m.status, 'at', m.created_at, 'body', m.body) order by m.created_at desc), '[]'::jsonb)
    into v_msgs from (select * from public.message_log where student_id = stu.id order by created_at desc limit 10) m;

  select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'status', c.status, 'used_at', c.used_at, 'voided_at', c.voided_at, 'reason', c.void_reason)
                            order by c.used_at desc nulls last), '[]'::jsonb)
    into v_cards from public.cards c where c.student_id = stu.id;

  return jsonb_build_object(
    'student', jsonb_build_object(
        'id', stu.id, 'name', stu.name, 'code', stu.code, 'center_id', stu.center_id,
        'center_name', (select name from public.centers where id = stu.center_id),
        'status', stu.status, 'student_phone', stu.student_phone, 'father_phone', stu.father_phone, 'mother_phone', stu.mother_phone,
        'primary_guardian', stu.primary_guardian, 'photo_url', stu.photo_url, 'notes', stu.notes,
        'joined_on', stu.joined_on, 'deleted', stu.deleted_at is not null),
    'enrollments', v_enr,
    'balance', v_bal,
    'attendance', v_att,
    'scores', v_scores,
    'ledger', v_ledger,
    'messages', v_msgs,
    'cards', v_cards);
end $$;


-- >>>>>>>>>> 06_grades_accounts.sql
-- ============================================================================
-- 06_grades_accounts.sql — الدرجات (التقييمات وورقة الرصد) والحسابات (المتأخرات، الإقفال، المصروفات)
-- ============================================================================

-- ---------------------------------------------------------------------------
-- التقييمات (امتحان / واجب بدرجة)
-- ---------------------------------------------------------------------------
create or replace function public.create_assessment(
  p_group_id uuid, p_title text, p_kind text, p_total numeric, p_date date default null
) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  g public.groups;
  v_id uuid;
begin
  select * into g from public.groups where id = p_group_id and org_id = s.org_id and deleted_at is null;
  if g.id is null then perform app.fail('المجموعة غير موجودة.', 'group_not_found'); end if;
  perform app.assert_center(s, g.center_id);
  if p_title is null or btrim(p_title) = '' then perform app.fail('اكتب عنوان التقييم.', 'invalid_title'); end if;
  if p_kind not in ('exam', 'homework') then perform app.fail('نوع التقييم غير صالح.', 'invalid_kind'); end if;
  if p_total is null or p_total <= 0 or p_total > 100000 then perform app.fail('الدرجة الكلية غير صالحة.', 'invalid_total'); end if;
  insert into public.assessments (org_id, group_id, center_id, title, kind, total, held_on, created_by)
  values (s.org_id, g.id, g.center_id, btrim(p_title), p_kind, p_total, coalesce(p_date, app.org_today(s.org_id)), s.id)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.update_assessment(p_id uuid, p jsonb) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.assessments;
  v_total numeric := nullif(p ->> 'total', '')::numeric;
  v_max numeric;
begin
  select * into a from public.assessments where id = p_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('التقييم غير موجود.', 'assessment_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  if v_total is not null then
    select max(score) into v_max from public.scores where assessment_id = a.id;
    if v_total <= 0 or (v_max is not null and v_total < v_max) then
      perform app.fail('الدرجة الكلية لا يمكن أن تقل عن أعلى درجة مرصودة (' || v_max || ').', 'invalid_total');
    end if;
  end if;
  update public.assessments set
    title = coalesce(nullif(btrim(p ->> 'title'), ''), title),
    total = coalesce(v_total, total),
    held_on = coalesce(nullif(p ->> 'held_on', '')::date, held_on),
    status = case when p ->> 'status' in ('open', 'closed') then p ->> 'status' else status end
   where id = a.id;
end $$;

create or replace function public.delete_assessment(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  update public.assessments set deleted_at = now() where id = p_id and org_id = s.org_id and deleted_at is null;
end $$;

create or replace function public.list_assessments(p_group_id uuid default null, p_limit integer default 40) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
begin
  if app.my_org() is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.held_on desc, x.created_at desc) from (
      select a.id, a.title, a.kind, a.total, a.held_on, a.status, a.group_id, g.name as group_name, a.center_id, c.name as center_name, a.created_at,
             (select count(*) from public.enrollments e where e.group_id = a.group_id and e.status = 'active') as expected,
             (select count(*) from public.scores sc where sc.assessment_id = a.id and (sc.score is not null or sc.absent)) as entered,
             (select count(*) from public.scores sc where sc.assessment_id = a.id and sc.score is not null) as scored,
             (select round(avg(sc.score), 2) from public.scores sc where sc.assessment_id = a.id and sc.score is not null) as avg
        from public.assessments a
        join public.groups g on g.id = a.group_id
        join public.centers c on c.id = a.center_id
       where a.deleted_at is null and (p_group_id is null or a.group_id = p_group_id)
       order by a.held_on desc, a.created_at desc
       limit least(greatest(coalesce(p_limit, 40), 1), 200)
    ) x), '[]'::jsonb);
end $$;

-- ورقة الرصد: كل طلاب المجموعة ودرجاتهم
create or replace function public.assessment_sheet(p_assessment_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.assessments;
  v_rows jsonb;
begin
  select * into a from public.assessments where id = p_assessment_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('التقييم غير موجود.', 'assessment_not_found'); end if;
  perform app.assert_center(s, a.center_id);

  select coalesce(jsonb_agg(jsonb_build_object(
           'student_id', st.id, 'name', st.name, 'code', st.code, 'student_status', st.status,
           'score', sc.score, 'absent', coalesce(sc.absent, false), 'entered', sc.id is not null
         ) order by st.name), '[]'::jsonb)
    into v_rows
    from (
      select e.student_id from public.enrollments e where e.group_id = a.group_id and e.status = 'active'
      union
      select sc2.student_id from public.scores sc2 where sc2.assessment_id = a.id
    ) ids
    join public.students st on st.id = ids.student_id and st.deleted_at is null
    left join public.scores sc on sc.assessment_id = a.id and sc.student_id = st.id;

  return jsonb_build_object(
    'assessment', jsonb_build_object('id', a.id, 'title', a.title, 'kind', a.kind, 'total', a.total, 'held_on', a.held_on,
                                     'status', a.status, 'group_id', a.group_id,
                                     'group_name', (select name from public.groups where id = a.group_id),
                                     'center_name', (select name from public.centers where id = a.center_id)),
    'rows', v_rows,
    'counts', jsonb_build_object(
        'total', jsonb_array_length(v_rows),
        'entered', (select count(*) from jsonb_array_elements(v_rows) r where (r ->> 'entered')::boolean),
        'remaining', (select count(*) from jsonb_array_elements(v_rows) r where not (r ->> 'entered')::boolean)));
end $$;

-- رصد درجة (أو غياب، أو مسح الدرجة بتمرير NULL)
create or replace function public.save_score(
  p_assessment_id uuid, p_student_id uuid, p_score numeric default null, p_absent boolean default false
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.assessments;
  stu public.students;
  v_score numeric := case when p_score is null then null else round(p_score, 2) end;
  v_entered int;
  v_total int;
begin
  select * into a from public.assessments where id = p_assessment_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('التقييم غير موجود.', 'assessment_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  select * into stu from public.students where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;

  if coalesce(p_absent, false) then
    insert into public.scores (org_id, assessment_id, student_id, center_id, score, absent, entered_by)
    values (s.org_id, a.id, stu.id, a.center_id, null, true, s.id)
    on conflict (assessment_id, student_id) do update set score = null, absent = true, entered_by = s.id, entered_at = now();
  elsif v_score is null then
    delete from public.scores where assessment_id = a.id and student_id = stu.id;
  else
    if v_score < 0 then perform app.fail('الدرجة لا يمكن أن تكون سالبة.', 'invalid_score'); end if;
    if v_score > a.total then
      perform app.fail('الدرجة (' || v_score || ') أكبر من الدرجة الكلية (' || a.total || ').', 'score_over_total');
    end if;
    insert into public.scores (org_id, assessment_id, student_id, center_id, score, absent, entered_by)
    values (s.org_id, a.id, stu.id, a.center_id, v_score, false, s.id)
    on conflict (assessment_id, student_id) do update set score = excluded.score, absent = false, entered_by = s.id, entered_at = now();
  end if;

  select count(*) into v_entered from public.scores where assessment_id = a.id;
  select count(*) into v_total from (
    select e.student_id from public.enrollments e where e.group_id = a.group_id and e.status = 'active'
    union select student_id from public.scores where assessment_id = a.id) u;
  return jsonb_build_object('ok', true, 'student_id', stu.id, 'score', v_score, 'absent', coalesce(p_absent, false),
                            'entered', v_entered, 'remaining', greatest(v_total - v_entered, 0));
end $$;

-- النتيجة فور الانتهاء: المتوسط والأعلى والأدنى والترتيب ومن لم يمتحن
create or replace function public.assessment_results(p_assessment_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.assessments;
  v_stats jsonb; v_rank jsonb; v_missing jsonb;
begin
  select * into a from public.assessments where id = p_assessment_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('التقييم غير موجود.', 'assessment_not_found'); end if;
  perform app.assert_center(s, a.center_id);

  select jsonb_build_object('count', count(*), 'avg', round(avg(score), 2), 'max', max(score), 'min', min(score),
                            'avg_pct', round(100.0 * avg(score) / a.total, 1),
                            'pass_count', count(*) filter (where score >= a.total * 0.5))
    into v_stats from public.scores where assessment_id = a.id and score is not null;

  select coalesce(jsonb_agg(jsonb_build_object('rank', t.rk, 'student_id', t.student_id, 'name', t.name, 'code', t.code,
                                               'score', t.score, 'pct', round(100.0 * t.score / a.total, 1)) order by t.rk, t.name), '[]'::jsonb)
    into v_rank
    from (select sc.student_id, st.name, st.code, sc.score, rank() over (order by sc.score desc) as rk
            from public.scores sc join public.students st on st.id = sc.student_id
           where sc.assessment_id = a.id and sc.score is not null) t;

  select coalesce(jsonb_agg(jsonb_build_object('student_id', st.id, 'name', st.name, 'code', st.code, 'absent', coalesce(sc.absent, false))
                            order by st.name), '[]'::jsonb)
    into v_missing
    from public.enrollments e
    join public.students st on st.id = e.student_id and st.deleted_at is null
    left join public.scores sc on sc.assessment_id = a.id and sc.student_id = st.id
   where e.group_id = a.group_id and e.status = 'active' and (sc.id is null or sc.absent);

  return jsonb_build_object(
    'assessment', jsonb_build_object('id', a.id, 'title', a.title, 'kind', a.kind, 'total', a.total, 'held_on', a.held_on,
                                     'group_id', a.group_id, 'group_name', (select name from public.groups where id = a.group_id)),
    'stats', coalesce(v_stats, '{}'::jsonb),
    'ranking', v_rank,
    'missing', v_missing);
end $$;

-- ---------------------------------------------------------------------------
-- المتأخرون: قائمة مرتبة بالمبلغ (قراءة؛ تحترم RLS)
-- ---------------------------------------------------------------------------
create or replace function public.overdue_list(
  p_center_id uuid default null, p_group_id uuid default null, p_min numeric default 0.01, p_limit integer default 500
) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_res jsonb;
begin
  perform app.money_or_fail();
  if app.my_org() is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  -- المجموع والعدد من نفس المجموعة المُفلترة التي تُعرض صفوفها (الصفوف محدودة بـ p_limit أما المجموع والعدد فلكل المطابقين)
  with f as (
    select st.id as student_id, st.name, st.code, st.status, st.center_id, c.name as center_name,
           sb.balance, sb.charged, sb.paid,
           (select max(p.created_at) from public.payments p where p.student_id = st.id and p.voided_at is null) as last_payment_at,
           (select string_agg(g.name, '، ' order by g.name) from public.enrollments e join public.groups g on g.id = e.group_id
             where e.student_id = st.id and e.status in ('active', 'paused')) as groups,
           st.student_phone, st.father_phone, st.mother_phone, st.primary_guardian
      from public.students st
      join public.centers c on c.id = st.center_id
      join public.student_balance sb on sb.student_id = st.id
     where st.deleted_at is null and sb.balance >= coalesce(p_min, 0.01)
       and (p_center_id is null or st.center_id = p_center_id
            or exists (select 1 from public.enrollments e where e.student_id = st.id and e.center_id = p_center_id and e.status <> 'ended'))
       and (p_group_id is null or exists (select 1 from public.enrollments e
                                           where e.student_id = st.id and e.group_id = p_group_id and e.status in ('active', 'paused')))
  )
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.balance desc, x.name)
                        from (select * from f order by balance desc, name limit least(greatest(coalesce(p_limit, 500), 1), 2000)) x), '[]'::jsonb),
    'total', coalesce((select sum(balance) from f), 0),
    'count', (select count(*) from f))
    into v_res;
  return v_res;
end $$;

-- سجل المدفوعات
create or replace function public.payments_log(
  p_from date default null, p_to date default null, p_center_id uuid default null, p_limit integer default 300
) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_org uuid := app.my_org(); v_today date;
begin
  perform app.money_or_fail();
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  v_today := app.org_today(v_org);
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
      select p.id, p.receipt_no, p.amount, p.method, p.note, p.paid_on, p.created_at, p.voided_at, p.session_id,
             p.student_id, st.name as student_name, st.code as student_code,
             p.center_id, c.name as center_name, p.collected_by, stf.name as collected_by_name
        from public.payments p
        join public.students st on st.id = p.student_id
        join public.centers c on c.id = p.center_id
        left join public.staff stf on stf.id = p.collected_by
       where p.paid_on between coalesce(p_from, v_today) and coalesce(p_to, coalesce(p_from, v_today))
         and (p_center_id is null or p.center_id = p_center_id)
       order by p.created_at desc
       limit least(greatest(coalesce(p_limit, 300), 1), 2000)
    ) x), '[]'::jsonb);
end $$;

-- ملخص يومي لما حُصِّل في كل سنتر
create or replace function public.daily_summary(p_date date default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_org uuid := app.my_org(); d date;
begin
  perform app.money_or_fail();
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  d := coalesce(p_date, app.org_today(v_org));
  return jsonb_build_object(
    'date', d,
    'centers', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.center_name) from (
        select c.id as center_id, c.name as center_name,
               coalesce(sum(p.amount) filter (where p.voided_at is null), 0) as collected,
               coalesce(sum(p.amount) filter (where p.voided_at is null and p.method = 'cash'), 0) as cash,
               count(p.id) filter (where p.voided_at is null) as receipts,
               count(p.id) filter (where p.voided_at is not null) as voided,
               coalesce((select sum(ch.amount) from public.charges ch where ch.center_id = c.id and ch.due_on = d and ch.voided_at is null), 0) as dues,
               coalesce((select jsonb_agg(jsonb_build_object('staff_id', t.staff_id, 'name', t.name, 'amount', t.amt) order by t.amt desc)
                           from (select p2.collected_by as staff_id, stf.name, sum(p2.amount) as amt
                                   from public.payments p2 left join public.staff stf on stf.id = p2.collected_by
                                  where p2.center_id = c.id and p2.paid_on = d and p2.voided_at is null
                                  group by p2.collected_by, stf.name) t), '[]'::jsonb) as by_staff
          from public.centers c
          left join public.payments p on p.center_id = c.id and p.paid_on = d
         where c.deleted_at is null
         group by c.id, c.name
      ) x), '[]'::jsonb),
    'total_collected', coalesce((select sum(amount) from public.payments where paid_on = d and voided_at is null), 0));
end $$;

-- بيانات الإيصال المختصر
create or replace function public.receipt_data(p_payment_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  p public.payments;
begin
  perform app.money_or_fail();
  select * into p from public.payments where id = p_payment_id and org_id = s.org_id;
  if p.id is null then perform app.fail('الإيصال غير موجود.', 'payment_not_found'); end if;
  perform app.assert_center(s, p.center_id);
  return jsonb_build_object(
    'receipt_no', p.receipt_no, 'amount', p.amount, 'method', p.method, 'note', p.note, 'paid_on', p.paid_on,
    'created_at', p.created_at, 'voided', p.voided_at is not null,
    'student', (select jsonb_build_object('id', st.id, 'name', st.name, 'code', st.code) from public.students st where st.id = p.student_id),
    'center', (select name from public.centers where id = p.center_id),
    'collected_by', (select name from public.staff where id = p.collected_by),
    'balance_now', app.balance_of(p.student_id),
    'org', (select jsonb_build_object('name', o.name, 'subject', o.subject, 'logo_url', o.logo_url, 'currency', o.currency, 'phones', o.contact_phones)
              from public.orgs o where o.id = p.org_id));
end $$;

-- ---------------------------------------------------------------------------
-- إقفال اليوم وعهدة النقدية
-- ---------------------------------------------------------------------------
create or replace function public.closing_preview(p_date date default null) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  d date := coalesce(p_date, app.org_today(s.org_id));
  c public.day_closings;
begin
  perform app.money_or_fail();
  select * into c from public.day_closings where staff_id = s.id and closing_date = d;
  return jsonb_build_object(
    'date', d,
    'expected_cash', coalesce((select sum(amount) from public.payments
                                where org_id = s.org_id and collected_by = s.id and paid_on = d and voided_at is null and method = 'cash'), 0),
    'other_total', coalesce((select sum(amount) from public.payments
                              where org_id = s.org_id and collected_by = s.id and paid_on = d and voided_at is null and method <> 'cash'), 0),
    'receipts', (select count(*) from public.payments where org_id = s.org_id and collected_by = s.id and paid_on = d and voided_at is null),
    'by_center', coalesce((select jsonb_agg(jsonb_build_object('center_id', t.center_id, 'name', t.name, 'cash', t.cash, 'other', t.other))
                             from (select p.center_id, cn.name,
                                          sum(p.amount) filter (where p.method = 'cash') as cash,
                                          coalesce(sum(p.amount) filter (where p.method <> 'cash'), 0) as other
                                     from public.payments p join public.centers cn on cn.id = p.center_id
                                    where p.org_id = s.org_id and p.collected_by = s.id and p.paid_on = d and p.voided_at is null
                                    group by p.center_id, cn.name) t), '[]'::jsonb),
    'closing', case when c.id is null then null else to_jsonb(c) end);
end $$;

create or replace function public.close_day(p_date date default null, p_counted numeric default null, p_note text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  d date := coalesce(p_date, app.org_today(s.org_id));
  v_prev jsonb;
  v_exp numeric;
  c public.day_closings;
begin
  perform app.money_or_fail();
  v_prev := public.closing_preview(d);
  v_exp := (v_prev ->> 'expected_cash')::numeric;
  if p_counted is not null and (p_counted < 0 or p_counted > 10000000) then
    perform app.fail('المبلغ غير صالح.', 'invalid_amount');
  end if;
  select * into c from public.day_closings where staff_id = s.id and closing_date = d;
  if c.id is not null and c.status = 'confirmed' then
    perform app.fail('تم تأكيد استلام هذا اليوم من المعلم ولا يمكن تعديله.', 'closing_confirmed');
  end if;
  insert into public.day_closings (org_id, staff_id, closing_date, expected_cash, counted_cash, by_center, note, status)
  values (s.org_id, s.id, d, v_exp, coalesce(p_counted, v_exp), v_prev -> 'by_center', nullif(btrim(coalesce(p_note, '')), ''), 'submitted')
  on conflict (staff_id, closing_date) do update
    set expected_cash = excluded.expected_cash, counted_cash = excluded.counted_cash, by_center = excluded.by_center,
        note = excluded.note, status = 'submitted', confirmed_by = null, confirmed_at = null
  returning * into c;
  return to_jsonb(c);
end $$;

create or replace function public.confirm_closing(p_closing_id uuid, p_status text default 'confirmed') returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  if p_status not in ('confirmed', 'rejected') then perform app.fail('الحالة غير صالحة.', 'invalid_status'); end if;
  update public.day_closings set status = p_status, confirmed_by = s.id, confirmed_at = now()
   where id = p_closing_id and org_id = s.org_id;
  if not found then perform app.fail('الإقفال غير موجود.', 'closing_not_found'); end if;
end $$;

create or replace function public.list_closings(p_from date default null, p_to date default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_org uuid := app.my_org(); v_today date;
begin
  perform app.money_or_fail();
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  v_today := app.org_today(v_org);
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.closing_date desc, x.staff_name) from (
      select dc.id, dc.closing_date, dc.expected_cash, dc.counted_cash, dc.counted_cash - dc.expected_cash as diff,
             dc.by_center, dc.note, dc.status, dc.confirmed_at, dc.created_at, dc.staff_id, stf.name as staff_name,
             -- النقد الحيّ الآن لنفس اليوم: إن خالف ما أُقفل عليه (تحصيل أو إلغاء بعد الإقفال) ينبّه المعلم
             coalesce((select sum(p.amount) from public.payments p
                        where p.org_id = dc.org_id and p.collected_by = dc.staff_id and p.paid_on = dc.closing_date
                          and p.voided_at is null and p.method = 'cash'), 0) as live_expected
        from public.day_closings dc join public.staff stf on stf.id = dc.staff_id
       where dc.closing_date between coalesce(p_from, v_today - 30) and coalesce(p_to, v_today)
       order by dc.closing_date desc limit 300
    ) x), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- المصروفات (للمالك) — تُستخدم في صافي الربح
-- ---------------------------------------------------------------------------
create or replace function public.add_expense(p jsonb) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_center uuid := nullif(p ->> 'center_id', '')::uuid;
  v_amount numeric := round(coalesce(nullif(p ->> 'amount', '')::numeric, 0), 2);
  v_id uuid;
begin
  if v_amount <= 0 then perform app.fail('المبلغ غير صالح.', 'invalid_amount'); end if;
  if btrim(coalesce(p ->> 'title', '')) = '' then perform app.fail('اكتب بيان المصروف.', 'invalid_title'); end if;
  if v_center is not null and not exists (select 1 from public.centers where id = v_center and org_id = s.org_id) then
    perform app.fail('السنتر غير موجود.', 'center_not_found');
  end if;
  insert into public.expenses (org_id, center_id, spent_on, title, amount, created_by)
  values (s.org_id, v_center, coalesce(nullif(p ->> 'spent_on', '')::date, app.org_today(s.org_id)), btrim(p ->> 'title'), v_amount, s.id)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.delete_expense(p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  update public.expenses set deleted_at = now() where id = p_id and org_id = s.org_id and deleted_at is null;
end $$;

create or replace function public.list_expenses(p_from date default null, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail(); v_today date := app.org_today(s.org_id);
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'spent_on', e.spent_on, 'title', e.title, 'amount', e.amount,
                                        'center_id', e.center_id, 'center_name', c.name) order by e.spent_on desc, e.created_at desc)
      from public.expenses e left join public.centers c on c.id = e.center_id
     where e.org_id = s.org_id and e.deleted_at is null
       and e.spent_on between coalesce(p_from, v_today - 60) and coalesce(p_to, v_today)), '[]'::jsonb);
end $$;


-- >>>>>>>>>> 07_analytics_messages.sql
-- ============================================================================
-- 07_analytics_messages.sql — التحليلات، قوائم التنبيه، الرسائل لولي الأمر، التصدير
-- ============================================================================

-- ---------------------------------------------------------------------------
-- الرسائل: طابور الإرسال ومتغيرات القوالب
-- ---------------------------------------------------------------------------

create or replace function app.fmt_money(p_amount numeric, p_cur text) returns text
language sql immutable as $$
  select trim(trailing '.' from trim(trailing '0' from to_char(round(coalesce(p_amount, 0), 2), 'FM999999990.00'))) || ' ' || coalesce(p_cur, 'ج')
$$;

-- رقم بلا أصفار عشرية زائدة: 5.00 → 5 ، 12.50 → 12.5
create or replace function app.fmt_num(p_n numeric) returns text
language sql immutable as $$
  select case when p_n is null then ''
              when position('.' in p_n::text) > 0 then trim(trailing '.' from trim(trailing '0' from p_n::text))
              else p_n::text end
$$;

create or replace function app.ar_weekday(p_dow int) returns text
language sql immutable as $$
  select (array['الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت'])[p_dow + 1]
$$;

create or replace function app.fmt_time_ar(p_t time) returns text
language sql immutable as $$
  select to_char(case when extract(hour from p_t) % 12 = 0 then 12 else extract(hour from p_t)::int % 12 end, 'FM99') || ':' ||
         to_char(extract(minute from p_t)::int, 'FM00') || case when extract(hour from p_t) >= 12 then ' م' else ' ص' end
$$;

-- الحصة القادمة لطالب (نص جاهز + بيانات)
create or replace function app.next_session_of(p_student uuid, p_org uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_tz text := coalesce((select timezone from public.orgs where id = p_org), 'Africa/Cairo');
  v_today date := (now() at time zone v_tz)::date;
  v_now time := (now() at time zone v_tz)::time;
  r record;
begin
  select g.name as group_name, c.name as center_name, o.occ_date, o.slot_start, o.slot_end, o.slot_kind, o.slot_note
    into r
    from public.enrollments e
    join public.groups g on g.id = e.group_id and g.deleted_at is null and g.active
    join public.centers c on c.id = g.center_id
    cross join lateral app.group_occurrences(g.id, v_today, v_today + 35) o
   where e.student_id = p_student and e.status = 'active' and not o.is_cancelled
     and (o.occ_date > v_today or o.slot_end > v_now)
   order by o.occ_date, o.slot_start
   limit 1;
  if r.group_name is null then return null; end if;
  return jsonb_build_object(
    'group_name', r.group_name, 'center_name', r.center_name, 'date', r.occ_date,
    'weekday', app.ar_weekday(extract(dow from r.occ_date)::int),
    'start_time', to_char(r.slot_start, 'HH24:MI'), 'end_time', to_char(r.slot_end, 'HH24:MI'),
    'kind', r.slot_kind, 'note', r.slot_note,
    'text', app.ar_weekday(extract(dow from r.occ_date)::int) || ' ' || to_char(r.occ_date, 'DD/MM') || ' الساعة ' || app.fmt_time_ar(r.slot_start) || ' — ' || r.center_name);
end $$;

-- طابور رسائل: يعيد لكل طالب رقم ولي الأمر الأساسي والمتغيرات الجاهزة لتعبئة القالب
create or replace function public.build_queue(
  p_kind text, p_ref uuid default null, p_student_ids uuid[] default '{}', p_params jsonb default '{}'::jsonb
) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  o public.orgs;
  v_out jsonb := '[]'::jsonb;
  stu public.students;
  v_phone text; v_who text;
  v_vars jsonb;
  v_groups text; v_center text; v_date date;
  v_ctx_group text; v_ctx_hw text;
  a public.assessments;
  sc public.scores;
  ses public.sessions;
  v_att jsonb; v_last jsonb; v_sent boolean;
  v_bal numeric;
  v_id uuid;
begin
  select * into o from public.orgs where id = s.org_id;
  if p_kind = 'grade' and p_ref is not null then
    select * into a from public.assessments where id = p_ref and org_id = s.org_id;
  elsif p_kind = 'absent' and p_ref is not null then
    select * into ses from public.sessions where id = p_ref and org_id = s.org_id;
  end if;
  v_date := coalesce(a.held_on, ses.session_date, app.org_today(s.org_id));
  if a.id is not null then v_ctx_group := (select name from public.groups where id = a.group_id);
  elsif ses.id is not null then v_ctx_group := (select name from public.groups where id = ses.group_id); end if;

  foreach v_id in array coalesce(p_student_ids, '{}') loop
    if not app.can_see_student(s, v_id) then continue; end if;
    select * into stu from public.students where id = v_id and deleted_at is null;
    if stu.id is null then continue; end if;

    -- رقم الإرسال: ولي الأمر الأساسي ثم الآخر ثم رقم الطالب
    if stu.primary_guardian = 'mother' then
      v_phone := coalesce(stu.mother_phone, stu.father_phone); v_who := case when stu.mother_phone is not null then 'mother' else 'father' end;
    else
      v_phone := coalesce(stu.father_phone, stu.mother_phone); v_who := case when stu.father_phone is not null then 'father' else 'mother' end;
    end if;
    if v_phone is null then v_phone := stu.student_phone; v_who := 'student'; end if;

    select string_agg(g.name, '، ' order by g.name), min(c.name)
      into v_groups, v_center
      from public.enrollments e join public.groups g on g.id = e.group_id join public.centers c on c.id = g.center_id
     where e.student_id = stu.id and e.status in ('active', 'paused') and g.deleted_at is null;
    if v_center is null then v_center := (select name from public.centers where id = stu.center_id); end if;

    v_bal := app.balance_of(stu.id);
    select jsonb_build_object(
             'total', count(*) filter (where status <> 'excused'),
             'present', count(*) filter (where status in ('present', 'late')),
             'complete', count(*) filter (where homework = 'complete'),
             'partial', count(*) filter (where homework = 'partial'),
             'none', count(*) filter (where homework = 'none'))
      into v_att from public.attendance where student_id = stu.id and deleted_at is null;
    select jsonb_build_object('title', x.title, 'score', x.score, 'total', x.total)
      into v_last
      from (select a2.title, sc2.score, a2.total from public.scores sc2 join public.assessments a2 on a2.id = sc2.assessment_id
             where sc2.student_id = stu.id and sc2.score is not null and a2.deleted_at is null
             order by a2.held_on desc, sc2.entered_at desc limit 1) x;

    v_vars := jsonb_build_object(
      'اسم_الطالب', stu.name,
      'كود_الطالب', stu.code,
      'اسم_المعلم', o.name,
      'المجموعة', coalesce(v_ctx_group, v_groups, ''),
      'السنتر', coalesce(v_center, ''),
      'التاريخ', to_char(v_date, 'DD/MM/YYYY'),
      'المتبقي', case when v_bal > 0 then app.fmt_money(v_bal, o.currency) else 'لا يوجد متبقي' end,
      'رابط_البوابة', coalesce(p_params ->> 'portal_url', ''),
      'نسبة_الحضور', case when coalesce((v_att ->> 'total')::int, 0) = 0 then 'لا توجد حصص بعد'
                          else (v_att ->> 'present') || ' من ' || (v_att ->> 'total') || ' (' ||
                               round(100.0 * (v_att ->> 'present')::numeric / (v_att ->> 'total')::numeric)::text || '%)' end,
      'ملخص_الواجب', case when coalesce((v_att ->> 'complete')::int, 0) + coalesce((v_att ->> 'partial')::int, 0) + coalesce((v_att ->> 'none')::int, 0) = 0
                          then 'لا توجد بيانات'
                          else 'كامل ' || (v_att ->> 'complete') || ' · ناقص ' || (v_att ->> 'partial') || ' · لم يُنجز ' || (v_att ->> 'none') end,
      'آخر_درجة', case when v_last is null then 'لا توجد درجات بعد'
                       else (v_last ->> 'title') || ': ' || app.fmt_num((v_last ->> 'score')::numeric) || ' من ' || app.fmt_num((v_last ->> 'total')::numeric) end,
      'الواجب_القادم', coalesce(
          (select g.next_homework from public.groups g
            where g.id = coalesce(a.group_id, ses.group_id)
               or g.id in (select e.group_id from public.enrollments e where e.student_id = stu.id and e.status = 'active')
            order by (g.id = coalesce(a.group_id, ses.group_id)) desc nulls last limit 1), 'لا يوجد'),
      'الحصة_القادمة', coalesce(app.next_session_of(stu.id, s.org_id) ->> 'text', 'لم يُحدد'),
      'نص_التغيير', coalesce(p_params ->> 'text', ''));

    if a.id is not null then
      select * into sc from public.scores where assessment_id = a.id and student_id = stu.id;
      v_vars := v_vars || jsonb_build_object(
        'الدرجة', case when sc.id is null then 'لم يُرصد' when sc.absent then 'غائب' else trim(trailing '.' from trim(trailing '0' from sc.score::text)) end,
        'الدرجة_الكلية', trim(trailing '.' from trim(trailing '0' from a.total::text)),
        'اسم_الامتحان', a.title);
    end if;

    v_sent := exists (
      select 1 from public.message_log ml
       where ml.org_id = s.org_id and ml.student_id = stu.id and ml.kind = p_kind and ml.status = 'sent'
         and ((p_ref is not null and ml.ref_id = p_ref)
              or (p_ref is null and ml.created_at >= date_trunc('day', now() at time zone o.timezone) at time zone o.timezone)));

    v_out := v_out || jsonb_build_object(
      'student_id', stu.id, 'name', stu.name, 'code', stu.code, 'to_phone', v_phone, 'guardian', v_who,
      'center_id', stu.center_id, 'vars', v_vars, 'sent', v_sent);
  end loop;
  return v_out;
end $$;

-- تسجيل رسالة في السجل (بعد فتح واتساب)
create or replace function public.log_message(
  p_student_id uuid, p_kind text, p_ref uuid, p_to text, p_body text, p_status text default 'sent'
) returns uuid
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  v_id uuid;
begin
  if not app.can_see_student(s, p_student_id) then
    perform app.fail('الطالب غير موجود أو غير مسموح لك.', 'student_not_found');
  end if;
  if p_status not in ('queued', 'sent', 'failed', 'skipped') then
    perform app.fail('حالة الرسالة غير صالحة.', 'invalid_status');
  end if;
  select * into stu from public.students where id = p_student_id;
  insert into public.message_log (org_id, student_id, center_id, kind, ref_id, to_phone, body, status, sent_by)
  values (s.org_id, stu.id, stu.center_id, coalesce(nullif(btrim(coalesce(p_kind, '')), ''), 'custom'), p_ref, p_to, left(coalesce(p_body, ''), 4000), p_status, s.id)
  returning id into v_id;
  return v_id;
end $$;

-- سجل الرسائل
create or replace function public.message_history(p_student_id uuid default null, p_kind text default null, p_limit integer default 100) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
begin
  if app.my_org() is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
      select m.id, m.student_id, st.name as student_name, m.kind, m.to_phone, m.body, m.status, m.created_at,
             (select name from public.staff where id = m.sent_by) as sent_by_name
        from public.message_log m join public.students st on st.id = m.student_id
       where (p_student_id is null or m.student_id = p_student_id) and (p_kind is null or m.kind = p_kind)
       order by m.created_at desc
       limit least(greatest(coalesce(p_limit, 100), 1), 500)
    ) x), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- التحليلات (الضرورية فقط)
-- ---------------------------------------------------------------------------

-- اليوم: الحاضرون من المتوقعين، المحصَّل، المتبقي
create or replace function public.analytics_today(p_date date default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_org uuid := app.my_org(); d date; v_cash boolean := app.can_see_money();
begin
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  d := coalesce(p_date, app.org_today(v_org));
  return jsonb_build_object(
    'date', d,
    'expected', coalesce((select sum(x.expected) from (
        select (select count(*) from public.enrollments e where e.group_id = se.group_id and e.status = 'active' and e.starts_on <= se.session_date) as expected
          from public.sessions se where se.session_date = d and se.status <> 'cancelled') x), 0),
    'present', (select count(*) from public.attendance a join public.sessions se on se.id = a.session_id
                 where se.session_date = d and a.deleted_at is null and a.status in ('present', 'late')),
    'absent', (select count(*) from public.attendance a join public.sessions se on se.id = a.session_id
                where se.session_date = d and a.deleted_at is null and a.status = 'absent'),
    'collected', case when v_cash then coalesce((select sum(amount) from public.payments where paid_on = d and voided_at is null), 0) end,
    'outstanding_today', case when not v_cash then null else coalesce((select sum(greatest(sb.balance, 0)) from public.student_balance sb
                                    where sb.student_id in (select a.student_id from public.attendance a join public.sessions se on se.id = a.session_id
                                                             where se.session_date = d and a.deleted_at is null and a.status in ('present', 'late'))), 0) end,
    'outstanding_total', case when not v_cash then null else coalesce((select sum(sb.balance) from public.student_balance sb join public.students st on st.id = sb.student_id
                                    where st.deleted_at is null and sb.balance > 0), 0) end,
    'sessions', coalesce((select jsonb_agg(to_jsonb(x) order by x.start_time) from (
        select se.id, g.name as group_name, c.name as center_name, to_char(se.start_time, 'HH24:MI') as start_time, se.status,
               (select count(*) from public.enrollments e where e.group_id = se.group_id and e.status = 'active' and e.starts_on <= se.session_date) as expected,
               (select count(*) from public.attendance a where a.session_id = se.id and a.deleted_at is null and a.status in ('present', 'late')) as present,
               case when v_cash then (select coalesce(sum(p.amount), 0) from public.payments p where p.session_id = se.id and p.voided_at is null) end as collected
          from public.sessions se join public.groups g on g.id = se.group_id join public.centers c on c.id = se.center_id
         where se.session_date = d) x), '[]'::jsonb));
end $$;

-- المجموعة: نسبة الحضور، التزام الواجب، متوسط الدرجات عبر الامتحانات
create or replace function public.analytics_group(p_group_id uuid, p_from date default null, p_to date default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare
  v_org uuid := app.my_org();
  g public.groups;
  v_from date; v_to date;
begin
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  select * into g from public.groups where id = p_group_id;
  if g.id is null then perform app.fail('المجموعة غير موجودة.', 'group_not_found'); end if;
  v_to := coalesce(p_to, app.org_today(v_org));
  v_from := coalesce(p_from, v_to - 90);
  return jsonb_build_object(
    'group', jsonb_build_object('id', g.id, 'name', g.name, 'students', (select count(*) from public.enrollments where group_id = g.id and status = 'active')),
    'attendance_pct', (select case when count(*) filter (where a.status <> 'excused') = 0 then null
                                   else round(100.0 * count(*) filter (where a.status in ('present', 'late')) / count(*) filter (where a.status <> 'excused'), 1) end
                         from public.attendance a join public.sessions se on se.id = a.session_id
                        where se.group_id = g.id and a.deleted_at is null and se.session_date between v_from and v_to),
    'homework_pct', (select case when count(*) filter (where a.homework is not null) = 0 then null
                                 else round(100.0 * count(*) filter (where a.homework = 'complete') / count(*) filter (where a.homework is not null), 1) end
                       from public.attendance a join public.sessions se on se.id = a.session_id
                      where se.group_id = g.id and a.deleted_at is null and se.session_date between v_from and v_to),
    'avg_score_pct', (select round(avg(100.0 * sc.score / a.total), 1)
                        from public.scores sc join public.assessments a on a.id = sc.assessment_id
                       where a.group_id = g.id and a.deleted_at is null and sc.score is not null and a.held_on between v_from and v_to),
    'sessions', coalesce((select jsonb_agg(to_jsonb(x) order by x.date) from (
        select se.session_date as date,
               count(*) filter (where a.status in ('present', 'late')) as present,
               count(*) filter (where a.status = 'absent') as absent,
               (select count(*) from public.enrollments e where e.group_id = g.id and e.status = 'active' and e.starts_on <= se.session_date) as expected
          from public.sessions se left join public.attendance a on a.session_id = se.id and a.deleted_at is null
         where se.group_id = g.id and se.session_date between v_from and v_to and se.status <> 'cancelled'
         group by se.id, se.session_date) x), '[]'::jsonb),
    'assessments', coalesce((select jsonb_agg(to_jsonb(x) order by x.held_on) from (
        select a.id, a.title, a.kind, a.held_on, a.total, round(avg(sc.score), 2) as avg,
               round(100.0 * avg(sc.score) / a.total, 1) as avg_pct, max(sc.score) as max, min(sc.score) as min
          from public.assessments a join public.scores sc on sc.assessment_id = a.id and sc.score is not null
         where a.group_id = g.id and a.deleted_at is null and a.held_on between v_from and v_to
         group by a.id) x), '[]'::jsonb),
    'students', coalesce((select jsonb_agg(to_jsonb(x) order by x.att_pct nulls first, x.name) from (
        select st.id as student_id, st.name, st.code,
               (select case when count(*) filter (where a.status <> 'excused') = 0 then null
                            else round(100.0 * count(*) filter (where a.status in ('present', 'late')) / count(*) filter (where a.status <> 'excused'), 1) end
                  from public.attendance a join public.sessions se on se.id = a.session_id
                 where a.student_id = st.id and se.group_id = g.id and a.deleted_at is null and se.session_date between v_from and v_to) as att_pct,
               (select case when count(*) filter (where a.homework is not null) = 0 then null
                            else round(100.0 * count(*) filter (where a.homework = 'complete') / count(*) filter (where a.homework is not null), 1) end
                  from public.attendance a join public.sessions se on se.id = a.session_id
                 where a.student_id = st.id and se.group_id = g.id and a.deleted_at is null and se.session_date between v_from and v_to) as hw_pct,
               (select round(avg(100.0 * sc.score / a2.total), 1) from public.scores sc join public.assessments a2 on a2.id = sc.assessment_id
                 where sc.student_id = st.id and a2.group_id = g.id and a2.deleted_at is null and sc.score is not null and a2.held_on between v_from and v_to) as avg_pct
          from public.enrollments e join public.students st on st.id = e.student_id and st.deleted_at is null
         where e.group_id = g.id and e.status = 'active') x), '[]'::jsonb));
end $$;

-- الطالب: نسبة حضوره، سلسلة غيابه، اتجاه درجاته
create or replace function public.analytics_student(p_student_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  v_streak int := 0;
  v_pct numeric;
  v_scores jsonb;
  v_recent numeric; v_prev numeric;
  v_trend text;
  r record;
begin
  if not app.can_see_student(s, p_student_id) then
    perform app.fail('الطالب غير موجود أو غير مسموح لك.', 'student_not_found');
  end if;
  select case when count(*) filter (where status <> 'excused') = 0 then null
              else round(100.0 * count(*) filter (where status in ('present', 'late')) / count(*) filter (where status <> 'excused'), 1) end
    into v_pct from public.attendance where student_id = p_student_id and deleted_at is null;

  -- سلسلة الغياب الحالية (آخر حصص متتالية غاب فيها ولم يعتذر)
  for r in select a.status from public.attendance a join public.sessions se on se.id = a.session_id
            where a.student_id = p_student_id and a.deleted_at is null
              and (se.status = 'closed' or a.status in ('present', 'late'))
            order by se.session_date desc, se.start_time desc limit 30 loop
    exit when r.status <> 'absent';
    v_streak := v_streak + 1;
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object('title', x.title, 'date', x.held_on, 'pct', x.pct, 'score', x.score, 'total', x.total) order by x.held_on), '[]'::jsonb)
    into v_scores
    from (select a.title, a.held_on, sc.score, a.total, round(100.0 * sc.score / a.total, 1) as pct
            from public.scores sc join public.assessments a on a.id = sc.assessment_id
           where sc.student_id = p_student_id and sc.score is not null and a.deleted_at is null
           order by a.held_on desc limit 12) x;

  select avg(pct) into v_recent from (select 100.0 * sc.score / a.total as pct from public.scores sc join public.assessments a on a.id = sc.assessment_id
                                       where sc.student_id = p_student_id and sc.score is not null and a.deleted_at is null order by a.held_on desc limit 3) t;
  select avg(pct) into v_prev from (select 100.0 * sc.score / a.total as pct from public.scores sc join public.assessments a on a.id = sc.assessment_id
                                     where sc.student_id = p_student_id and sc.score is not null and a.deleted_at is null order by a.held_on desc offset 3 limit 3) t;
  v_trend := case when v_recent is null or v_prev is null then 'unknown'
                  when v_recent - v_prev >= 5 then 'up'
                  when v_prev - v_recent >= 5 then 'down'
                  else 'flat' end;
  return jsonb_build_object('attendance_pct', v_pct, 'absence_streak', v_streak, 'scores', v_scores, 'trend', v_trend,
                            'recent_avg', round(v_recent, 1), 'previous_avg', round(v_prev, 1));
end $$;

-- المالية: التحصيل اليومي والشهري لكل سنتر والمتأخرات وصافي الربح
create or replace function public.analytics_finance(p_from date default null, p_to date default null, p_center_id uuid default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare
  v_org uuid := app.my_org();
  v_to date; v_from date;
  v_months int;
  v_owner boolean := app.is_owner();
begin
  perform app.money_or_fail();
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  v_to := coalesce(p_to, app.org_today(v_org));
  v_from := coalesce(p_from, date_trunc('month', v_to)::date);
  v_months := (extract(year from v_to)::int - extract(year from v_from)::int) * 12 + extract(month from v_to)::int - extract(month from v_from)::int + 1;
  return jsonb_build_object(
    'from', v_from, 'to', v_to,
    'daily', coalesce((select jsonb_agg(to_jsonb(x) order by x.date) from (
        select p.paid_on as date, sum(p.amount) as collected, count(*) as receipts
          from public.payments p
         where p.voided_at is null and p.paid_on between v_from and v_to and (p_center_id is null or p.center_id = p_center_id)
         group by p.paid_on) x), '[]'::jsonb),
    'monthly', coalesce((select jsonb_agg(to_jsonb(x) order by x.month) from (
        select to_char(p.paid_on, 'YYYY-MM') as month, sum(p.amount) as collected
          from public.payments p
         where p.voided_at is null and p.paid_on >= (date_trunc('month', v_to) - interval '11 months')::date and p.paid_on <= v_to
           and (p_center_id is null or p.center_id = p_center_id)
         group by 1) x), '[]'::jsonb),
    'centers', coalesce((select jsonb_agg(to_jsonb(x) order by x.name) from (
        select c.id as center_id, c.name,
               case when v_owner then c.share_pct end as share_pct, case when v_owner then c.rent_monthly end as rent_monthly,
               coalesce(sum(p.amount) filter (where p.voided_at is null and p.paid_on between v_from and v_to), 0) as collected,
               coalesce((select sum(ch.amount) from public.charges ch
                          where ch.center_id = c.id and ch.voided_at is null and ch.due_on between v_from and v_to), 0) as dues,
               coalesce((select sum(greatest(sb.balance, 0)) from public.student_balance sb join public.students st on st.id = sb.student_id
                          where st.center_id = c.id and st.deleted_at is null), 0) as outstanding,
               case when v_owner then coalesce((select sum(e.amount) from public.expenses e
                                                 where e.center_id = c.id and e.deleted_at is null and e.spent_on between v_from and v_to), 0) end as expenses
          from public.centers c left join public.payments p on p.center_id = c.id
         where c.deleted_at is null and (p_center_id is null or c.id = p_center_id)
         group by c.id, c.name, c.share_pct, c.rent_monthly) x), '[]'::jsonb),
    'months', v_months,
    'general_expenses', case when v_owner then coalesce((select sum(amount) from public.expenses
                                                          where org_id = v_org and center_id is null and deleted_at is null and spent_on between v_from and v_to), 0) end,
    'outstanding_total', coalesce((select sum(greatest(sb.balance, 0)) from public.student_balance sb join public.students st on st.id = sb.student_id
                                    where st.deleted_at is null and (p_center_id is null or st.center_id = p_center_id)), 0),
    'is_owner', v_owner);
end $$;

-- قوائم تنبيه جاهزة: absent2 | owes | homework | low_scores
create or replace function public.alert_list(
  p_kind text, p_group_id uuid default null, p_center_id uuid default null, p_threshold numeric default null
) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_org uuid := app.my_org(); v_rows jsonb;
begin
  if p_kind = 'owes' then perform app.money_or_fail(); end if;
  if v_org is null then perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff'); end if;
  if p_kind not in ('absent2', 'owes', 'homework', 'low_scores') then
    perform app.fail('نوع القائمة غير معروف.', 'invalid_kind');
  end if;

  if p_kind = 'absent2' then
    -- آخر حصتين للطالب في المجموعة (مغلقتان، أو حضرهما فعليًا): إن كانتا غيابًا فيدخل القائمة
    select coalesce(jsonb_agg(to_jsonb(x) order by x.name), '[]'::jsonb) into v_rows from (
      select st.id as student_id, st.name, st.code, c.name as center_name, g.name as groups, 'غاب آخر حصتين متتاليتين'::text as detail, 2::numeric as value
        from (select r.student_id, r.group_id
                from (select a.student_id, se.group_id, a.status,
                             row_number() over (partition by a.student_id, se.group_id order by se.session_date desc, se.start_time desc) as rn
                        from public.attendance a
                        join public.sessions se on se.id = a.session_id
                       where a.deleted_at is null and se.status <> 'cancelled'
                         and (se.status = 'closed' or a.status in ('present', 'late'))
                         and (p_group_id is null or se.group_id = p_group_id)) r
               where r.rn <= 2
               group by r.student_id, r.group_id
              having count(*) = 2 and count(*) filter (where r.status = 'absent') = 2) t
        join public.enrollments e on e.student_id = t.student_id and e.group_id = t.group_id and e.status = 'active'
        join public.students st on st.id = t.student_id and st.deleted_at is null and st.status = 'active'
        join public.groups g on g.id = t.group_id
        join public.centers c on c.id = st.center_id
       where (p_center_id is null or st.center_id = p_center_id)) x;

  elsif p_kind = 'owes' then
    select coalesce(jsonb_agg(to_jsonb(x) order by x.value desc), '[]'::jsonb) into v_rows from (
      select st.id as student_id, st.name, st.code, c.name as center_name,
             (select string_agg(g.name, '، ') from public.enrollments e join public.groups g on g.id = e.group_id
               where e.student_id = st.id and e.status in ('active', 'paused')) as groups,
             'عليه مبلغ'::text as detail, sb.balance as value
        from public.students st join public.centers c on c.id = st.center_id join public.student_balance sb on sb.student_id = st.id
       where st.deleted_at is null and sb.balance >= coalesce(p_threshold, 1)
         and (p_center_id is null or st.center_id = p_center_id)
         and (p_group_id is null or exists (select 1 from public.enrollments e where e.student_id = st.id and e.group_id = p_group_id and e.status in ('active', 'paused')))) x;

  elsif p_kind = 'homework' then
    select coalesce(jsonb_agg(to_jsonb(x) order by x.value desc, x.name), '[]'::jsonb) into v_rows from (
      select st.id as student_id, st.name, st.code, c.name as center_name,
             (select string_agg(g.name, '، ') from public.enrollments e join public.groups g on g.id = e.group_id
               where e.student_id = st.id and e.status = 'active') as groups,
             'واجب ناقص أو غير معمول في ' || t.bad || ' من آخر ' || t.cnt || ' حصص' as detail, t.bad::numeric as value
        from (select r.student_id, count(*) as cnt, count(*) filter (where r.homework <> 'complete') as bad
                from (select a.student_id, a.homework,
                             row_number() over (partition by a.student_id order by se.session_date desc, se.start_time desc) as rn
                        from public.attendance a join public.sessions se on se.id = a.session_id
                       where a.deleted_at is null and a.homework is not null
                         and (p_group_id is null or se.group_id = p_group_id)) r
               where r.rn <= 4 group by r.student_id
              having count(*) >= 3 and count(*) filter (where r.homework <> 'complete') >= 3) t
        join public.students st on st.id = t.student_id and st.deleted_at is null and st.status = 'active'
        join public.centers c on c.id = st.center_id
       where (p_center_id is null or st.center_id = p_center_id)) x;

  else -- low_scores
    select coalesce(jsonb_agg(to_jsonb(x) order by x.value, x.name), '[]'::jsonb) into v_rows from (
      select st.id as student_id, st.name, st.code, c.name as center_name,
             (select string_agg(g.name, '، ') from public.enrollments e join public.groups g on g.id = e.group_id
               where e.student_id = st.id and e.status = 'active') as groups,
             'متوسط آخر ' || t.cnt || ' درجات: ' || round(t.avg_pct)::text || '%' as detail, round(t.avg_pct, 1) as value
        from (select r.student_id, count(*) as cnt, avg(r.pct) as avg_pct
                from (select sc.student_id, 100.0 * sc.score / a.total as pct,
                             row_number() over (partition by sc.student_id order by a.held_on desc, sc.entered_at desc) as rn
                        from public.scores sc join public.assessments a on a.id = sc.assessment_id
                       where sc.score is not null and a.deleted_at is null and (p_group_id is null or a.group_id = p_group_id)) r
               where r.rn <= 3 group by r.student_id
              having avg(r.pct) < coalesce(p_threshold, 50)) t
        join public.students st on st.id = t.student_id and st.deleted_at is null and st.status = 'active'
        join public.centers c on c.id = st.center_id
       where (p_center_id is null or st.center_id = p_center_id)) x;
  end if;
  return jsonb_build_object('kind', p_kind, 'rows', v_rows);
end $$;

-- ---------------------------------------------------------------------------
-- التصدير (للمالك): صفحات من البيانات تُحوَّل في المتصفح إلى Excel أو CSV
-- ---------------------------------------------------------------------------
create or replace function public.export_page(
  p_kind text, p_from date default null, p_to date default null, p_limit integer default 1000, p_offset integer default 0
) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_lim int := least(greatest(coalesce(p_limit, 1000), 1), 5000);
  v_off int := greatest(coalesce(p_offset, 0), 0);
  v_from date := coalesce(p_from, date '2000-01-01');
  v_to date := coalesce(p_to, date '2999-12-31');
begin
  if p_kind = 'students' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select st.name, st.code, c.name as center, st.student_phone, st.father_phone, st.mother_phone,
             st.primary_guardian, st.status, st.joined_on,
             (select string_agg(g.name, '، ' order by g.name) from public.enrollments e join public.groups g on g.id = e.group_id
               where e.student_id = st.id and e.status in ('active', 'paused')) as groups,
             app.balance_of(st.id) as balance
        from public.students st join public.centers c on c.id = st.center_id
       where st.org_id = s.org_id and st.deleted_at is null
       order by st.name, st.id limit v_lim offset v_off) x), '[]'::jsonb);
  elsif p_kind = 'attendance' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select se.session_date as date, to_char(se.start_time, 'HH24:MI') as start_time, g.name as "group", c.name as center,
             st.name as student, st.code, a.status, a.homework, a.is_guest, a.scanned_at
        from public.attendance a
        join public.sessions se on se.id = a.session_id
        join public.groups g on g.id = se.group_id
        join public.centers c on c.id = se.center_id
        join public.students st on st.id = a.student_id
       where a.org_id = s.org_id and a.deleted_at is null and se.session_date between v_from and v_to
       order by se.session_date, se.start_time, st.name, a.id limit v_lim offset v_off) x), '[]'::jsonb);
  elsif p_kind = 'scores' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select a.held_on as date, a.title as assessment, case a.kind when 'exam' then 'امتحان' else 'واجب' end as kind, g.name as "group",
             st.name as student, st.code, sc.score, a.total, sc.absent
        from public.scores sc
        join public.assessments a on a.id = sc.assessment_id and a.deleted_at is null
        join public.groups g on g.id = a.group_id
        join public.students st on st.id = sc.student_id
       where sc.org_id = s.org_id and a.held_on between v_from and v_to
       order by a.held_on, a.title, st.name, sc.id limit v_lim offset v_off) x), '[]'::jsonb);
  elsif p_kind = 'payments' then
    return coalesce((select jsonb_agg(to_jsonb(x)) from (
      select p.receipt_no, p.paid_on as date, st.name as student, st.code, p.amount, p.method, c.name as center,
             (select name from public.staff where id = p.collected_by) as collected_by, p.note, p.voided_at is not null as voided
        from public.payments p
        join public.students st on st.id = p.student_id
        join public.centers c on c.id = p.center_id
       where p.org_id = s.org_id and p.paid_on between v_from and v_to
       order by p.receipt_no limit v_lim offset v_off) x), '[]'::jsonb);
  else
    perform app.fail('نوع التصدير غير معروف.', 'invalid_kind');
  end if;
  return '[]'::jsonb;
end $$;

-- سجل التدقيق الأخير (للمالك)
create or replace function public.audit_recent(p_entity text default null, p_limit integer default 100) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.at desc) from (
      select al.id, al.at, al.action, al.entity, al.entity_id, al.before, al.after,
             (select name from public.staff where id = al.staff_id) as staff_name,
             coalesce(
               (select st.name from public.students st where al.entity = 'students' and st.id = al.entity_id),
               (select st.name from public.payments p join public.students st on st.id = p.student_id where al.entity = 'payments' and p.id = al.entity_id),
               (select st.name from public.charges c join public.students st on st.id = c.student_id where al.entity = 'charges' and c.id = al.entity_id),
               (select st.name || ' — ' || a.title from public.scores sc join public.students st on st.id = sc.student_id
                  join public.assessments a on a.id = sc.assessment_id where al.entity = 'scores' and sc.id = al.entity_id)
             ) as label
        from public.audit_log al
       where al.org_id = s.org_id and (p_entity is null or al.entity = p_entity)
       order by al.at desc
       limit least(greatest(coalesce(p_limit, 100), 1), 500)
    ) x), '[]'::jsonb);
end $$;


-- >>>>>>>>>> 08_admin_portal.sql
-- ============================================================================
-- 08_admin_portal.sql — العام الدراسي، سلة المحذوفات، البيانات التجريبية، بوابة الطالب وولي الأمر
-- ============================================================================

-- ---------------------------------------------------------------------------
-- فتح عام دراسي جديد: أرشفة السابق وترحيل المجموعات والطلاب
-- ---------------------------------------------------------------------------
create or replace function public.open_term(
  p_name text, p_starts_on date, p_ends_on date default null, p_carry boolean default true
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_old public.terms;
  v_new uuid;
  og public.groups;
  v_g uuid;
  e public.enrollments;
  v_groups int := 0;
  v_students int := 0;
  v_today date := app.org_today(s.org_id);
begin
  if p_name is null or btrim(p_name) = '' then perform app.fail('اكتب اسم العام الدراسي.', 'invalid_name'); end if;
  if p_starts_on is null then perform app.fail('حدّد تاريخ بداية العام.', 'invalid_date'); end if;
  select * into v_old from public.terms where org_id = s.org_id and status = 'active';
  if v_old.id is not null then
    update public.terms set status = 'archived', ends_on = coalesce(ends_on, least(p_starts_on - 1, v_today)) where id = v_old.id;
  end if;
  insert into public.terms (org_id, name, starts_on, ends_on) values (s.org_id, btrim(p_name), p_starts_on, p_ends_on)
    returning id into v_new;

  for og in select * from public.groups where org_id = s.org_id and deleted_at is null and archived_at is null loop
    if coalesce(p_carry, true) then
      insert into public.groups (org_id, center_id, term_id, name, grade, session_price, billing_mode, monthly_price, package_sessions, package_price, active)
      values (s.org_id, og.center_id, v_new, og.name, og.grade, og.session_price, og.billing_mode, og.monthly_price, og.package_sessions, og.package_price, og.active)
      returning id into v_g;
      insert into public.group_schedule (org_id, group_id, center_id, weekday, start_time, end_time)
        select org_id, v_g, center_id, weekday, start_time, end_time from public.group_schedule where group_id = og.id;
      v_groups := v_groups + 1;
      for e in select * from public.enrollments where group_id = og.id and status in ('active', 'paused') loop
        insert into public.enrollments (org_id, student_id, group_id, center_id, status, starts_on, special_price, is_free, discount_pct)
        values (s.org_id, e.student_id, v_g, e.center_id, e.status, greatest(p_starts_on, v_today), e.special_price, e.is_free, e.discount_pct);
        v_students := v_students + 1;
      end loop;
    end if;
    update public.enrollments set status = 'ended', ends_on = v_today where group_id = og.id and status in ('active', 'paused');
    update public.groups set archived_at = now(), active = false where id = og.id;
  end loop;
  return jsonb_build_object('term_id', v_new, 'groups', v_groups, 'students', v_students);
end $$;

-- ---------------------------------------------------------------------------
-- سلة المحذوفات (الحذف ناعم وقابل للاسترجاع)
-- ---------------------------------------------------------------------------
create or replace function public.list_trash() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.deleted_at desc) from (
      select 'students'::text as entity, id, name || ' (' || code || ')' as label, deleted_at from public.students where org_id = s.org_id and deleted_at is not null
      union all select 'groups', id, name, deleted_at from public.groups where org_id = s.org_id and deleted_at is not null
      union all select 'centers', id, name, deleted_at from public.centers where org_id = s.org_id and deleted_at is not null
      union all select 'assessments', id, title, deleted_at from public.assessments where org_id = s.org_id and deleted_at is not null
      union all select 'expenses', id, title, deleted_at from public.expenses where org_id = s.org_id and deleted_at is not null
    ) x), '[]'::jsonb);
end $$;

create or replace function public.restore_item(p_entity text, p_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail(); n int;
begin
  if p_entity = 'students' then
    update public.students set deleted_at = null where id = p_id and org_id = s.org_id and deleted_at is not null;
  elsif p_entity = 'groups' then
    update public.groups set deleted_at = null, active = true where id = p_id and org_id = s.org_id and deleted_at is not null;
  elsif p_entity = 'centers' then
    update public.centers set deleted_at = null, active = true where id = p_id and org_id = s.org_id and deleted_at is not null;
  elsif p_entity = 'assessments' then
    update public.assessments set deleted_at = null where id = p_id and org_id = s.org_id and deleted_at is not null;
  elsif p_entity = 'expenses' then
    update public.expenses set deleted_at = null where id = p_id and org_id = s.org_id and deleted_at is not null;
  else
    perform app.fail('نوع غير معروف.', 'invalid_entity');
  end if;
  get diagnostics n = row_count;
  if n = 0 then perform app.fail('العنصر غير موجود في المحذوفات.', 'not_found'); end if;
end $$;

-- ---------------------------------------------------------------------------
-- بيانات تجريبية لتجربة المنصة (تُحمَّل مرة واحدة وتُحذف بزر واحد)
-- ---------------------------------------------------------------------------
create or replace function public.load_demo_data() returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  v_today date := app.org_today(s.org_id);
  v_dow int := extract(dow from v_today)::int;
  v_term uuid;
  c1 uuid; c2 uuid;
  g1 uuid; g2 uuid; g3 uuid;
  v_groups uuid[];
  v_firsts text[] := array['أحمد','محمد','محمود','مصطفى','عمر','يوسف','كريم','علي','حسن','إبراهيم','آية','مريم','سارة','نور','هدى','فاطمة','ياسمين','منى','رنا','ليلى','جنى','سلمى','دينا','هبة'];
  v_fathers text[] := array['محمد','أحمد','علي','محمود','حسن','إبراهيم','عبد الله','خالد'];
  v_fams text[] := array['السيد','عبد الرحمن','فتحي','الشافعي','عثمان','حجازي','منصور','الجمل','سليمان','رمضان','البنا','زكريا'];
  i int;
  v_stu uuid;
  v_gi int;
  v_grp public.groups;
  v_code text;
  se record;
  v_att uuid;
  v_roll int;
  d date;
  e record;
  v_bal numeric;
  v_amt numeric;
  v_no int;
  a_id uuid;
  v_n_att int := 0;
begin
  if exists (select 1 from public.students where org_id = s.org_id) or exists (select 1 from public.groups where org_id = s.org_id and deleted_at is null) then
    perform app.fail('المساحة تحتوي بيانات بالفعل. البيانات التجريبية تُحمَّل في مساحة فارغة فقط.', 'not_empty');
  end if;
  select id into v_term from public.terms where org_id = s.org_id and status = 'active';

  insert into public.centers (org_id, name, address, share_pct, rent_monthly, sort) values (s.org_id, 'سنتر النور', 'شارع الجمهورية', 20, 0, 1) returning id into c1;
  insert into public.centers (org_id, name, address, share_pct, rent_monthly, sort) values (s.org_id, 'سنتر المستقبل', 'ميدان المحطة', 0, 1500, 2) returning id into c2;

  insert into public.groups (org_id, center_id, term_id, name, grade, session_price, billing_mode, next_homework)
    values (s.org_id, c1, v_term, 'الثالث الثانوي — مجموعة أ', 'الصف الثالث الثانوي', 60, 'per_session', 'حل تمارين الفصل الثالث ص 45') returning id into g1;
  insert into public.groups (org_id, center_id, term_id, name, grade, billing_mode, monthly_price)
    values (s.org_id, c1, v_term, 'الثاني الثانوي — مجموعة ب', 'الصف الثاني الثانوي', 'monthly', 300) returning id into g2;
  insert into public.groups (org_id, center_id, term_id, name, grade, billing_mode, package_sessions, package_price)
    values (s.org_id, c2, v_term, 'الأول الثانوي — مجموعة ج', 'الصف الأول الثانوي', 'package', 8, 320) returning id into g3;
  v_groups := array[g1, g2, g3];

  insert into public.group_schedule (org_id, group_id, center_id, weekday, start_time, end_time) values
    (s.org_id, g1, c1, v_dow, '16:00', '18:00'), (s.org_id, g1, c1, (v_dow + 3) % 7, '16:00', '18:00'),
    (s.org_id, g2, c1, v_dow, '18:30', '20:30'), (s.org_id, g2, c1, (v_dow + 2) % 7, '18:30', '20:30'),
    (s.org_id, g3, c2, v_dow, '17:00', '19:00'), (s.org_id, g3, c2, (v_dow + 4) % 7, '17:00', '19:00');

  -- كروت: دفعة 1 (للطلاب) ودفعة 2 (جديدة لتجربة التسجيل)
  insert into public.org_counters (org_id, name, value) values (s.org_id, 'card_batch', 2) on conflict (org_id, name) do update set value = 2;
  insert into public.cards (org_id, code, batch) select s.org_id, (10000 + n)::text, 1 from generate_series(1, 24) n;
  insert into public.cards (org_id, code, batch) select s.org_id, (10100 + n)::text, 2 from generate_series(1, 30) n;

  for i in 0..23 loop
    v_gi := i % 3;
    select * into v_grp from public.groups where id = v_groups[v_gi + 1];
    v_code := (10001 + i)::text;
    insert into public.students (org_id, center_id, code, name, student_phone, father_phone, mother_phone, primary_guardian, joined_on, created_by)
    values (s.org_id, v_grp.center_id, v_code,
            v_firsts[i + 1] || ' ' || v_fathers[(i * 3) % 8 + 1] || ' ' || v_fams[(i * 5) % 12 + 1],
            '0111' || lpad((2000000 + i * 7311)::text, 7, '0'),
            '0100' || lpad((1000000 + i * 13579)::text, 7, '0'),
            case when i % 4 = 0 then '0120' || lpad((3000000 + i * 4231)::text, 7, '0') end,
            case when i % 4 = 0 then 'mother' else 'father' end,
            v_today - 35, s.id)
    returning id into v_stu;
    update public.cards set status = 'used', student_id = v_stu, used_at = now() where org_id = s.org_id and code = v_code;
    insert into public.enrollments (org_id, student_id, group_id, center_id, starts_on, special_price, is_free, discount_pct)
    values (s.org_id, v_stu, v_grp.id, v_grp.center_id, v_today - 35,
            case when i = 5 then 40 end, i = 3, case when i = 8 then 20 else 0 end);
  end loop;

  -- حصص الأسابيع الأربعة الماضية بحضور وواجب وتحصيل
  for se in
    select g.id as group_id, g.center_id, g.session_price, gs.start_time, gs.end_time, dd::date as dt
      from public.groups g
      join public.group_schedule gs on gs.group_id = g.id
      cross join generate_series(v_today - 28, v_today - 1, interval '1 day') dd
     where g.org_id = s.org_id and gs.weekday = extract(dow from dd)::int
     order by dd, gs.start_time
  loop
    insert into public.sessions (org_id, group_id, center_id, session_date, start_time, end_time, price, status, closed_at, closed_by)
    values (s.org_id, se.group_id, se.center_id, se.dt, se.start_time, se.end_time, se.session_price, 'closed', now(), s.id)
    returning id into a_id;
    for e in select en.student_id from public.enrollments en where en.group_id = se.group_id and en.status = 'active' loop
      v_roll := abs(hashtext(e.student_id::text || a_id::text)) % 100;
      insert into public.attendance (org_id, session_id, student_id, group_id, center_id, status, scanned_at, method, homework, homework_at, created_by)
      values (s.org_id, a_id, e.student_id, se.group_id, se.center_id,
              case when v_roll < 84 then 'present' when v_roll < 90 then 'excused' else 'absent' end,
              case when v_roll < 84 then (se.dt + se.start_time)::timestamp at time zone 'Africa/Cairo' + make_interval(mins => v_roll % 12) end,
              case when v_roll < 84 then 'qr' else 'auto' end,
              case when v_roll < 84 then case when (v_roll * 7) % 100 < 62 then 'complete' when (v_roll * 7) % 100 < 86 then 'partial' else 'none' end end,
              case when v_roll < 84 then now() end,
              s.id)
      returning id into v_att;
      if v_roll < 84 then
        perform app.bill_attendance(v_att, s.id);
        v_n_att := v_n_att + 1;
      end if;
    end loop;
  end loop;

  -- حصص اليوم
  perform public.ensure_sessions(v_today);

  -- مدفوعات: بعضهم دفع كاملًا وبعضهم جزئيًا وبعضهم لم يدفع
  for e in select st.id, st.center_id from public.students st where st.org_id = s.org_id loop
    v_bal := app.balance_of(e.id);
    v_roll := abs(hashtext(e.id::text)) % 100;
    if v_bal > 0 and v_roll < 80 then
      v_amt := case when v_roll < 55 then v_bal else round(v_bal / 2 / 5) * 5 end;
      if v_amt > 0 then
        v_no := app.next_counter(s.org_id, 'receipt');
        insert into public.payments (org_id, student_id, center_id, amount, receipt_no, paid_on, collected_by)
        values (s.org_id, e.id, e.center_id, v_amt, v_no, v_today - 1 - (v_roll % 6), s.id);
      end if;
    end if;
  end loop;

  -- تقييمات ودرجات
  for i in 1..3 loop
    insert into public.assessments (org_id, group_id, center_id, title, kind, total, held_on, status, created_by)
    select s.org_id, g.id, g.center_id, 'امتحان الشهر', 'exam', 20, v_today - 7, 'closed', s.id from public.groups g where g.id = v_groups[i]
    returning id into a_id;
    insert into public.scores (org_id, assessment_id, student_id, center_id, score, absent, entered_by)
    select s.org_id, a_id, en.student_id, en.center_id,
           case when row_number() over (order by en.student_id) = 4 then null
                else round((20 * (0.42 + (abs(hashtext(en.student_id::text || a_id::text)) % 58) / 100.0))::numeric * 2, 0) / 2 end,
           row_number() over (order by en.student_id) = 4, s.id
      from public.enrollments en where en.group_id = v_groups[i] and en.status = 'active';
    insert into public.assessments (org_id, group_id, center_id, title, kind, total, held_on, status, created_by)
    select s.org_id, g.id, g.center_id, 'واجب الأسبوع', 'homework', 10, v_today - 3, 'closed', s.id from public.groups g where g.id = v_groups[i]
    returning id into a_id;
    insert into public.scores (org_id, assessment_id, student_id, center_id, score, entered_by)
    select s.org_id, a_id, en.student_id, en.center_id,
           round((10 * (0.5 + (abs(hashtext(en.student_id::text || a_id::text)) % 50) / 100.0))::numeric * 2, 0) / 2, s.id
      from public.enrollments en where en.group_id = v_groups[i] and en.status = 'active';
  end loop;

  update public.orgs set settings = settings || '{"demo": true}'::jsonb where id = s.org_id;
  return jsonb_build_object('students', 24, 'groups', 3, 'centers', 2, 'attendance', v_n_att,
                            'student_codes', '10001 – 10024', 'new_cards', '10101 – 10130');
end $$;

create or replace function public.clear_demo_data() returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.owner_or_fail();
begin
  if coalesce(app.org_setting(s.org_id, 'demo', 'false'), 'false') <> 'true' then
    perform app.fail('لا توجد بيانات تجريبية لحذفها.', 'no_demo');
  end if;
  delete from public.message_log where org_id = s.org_id;
  delete from public.scores where org_id = s.org_id;
  delete from public.assessments where org_id = s.org_id;
  delete from public.payments where org_id = s.org_id;
  update public.attendance set charge_id = null where org_id = s.org_id;
  delete from public.charges where org_id = s.org_id;
  delete from public.attendance where org_id = s.org_id;
  delete from public.sessions where org_id = s.org_id;
  delete from public.day_closings where org_id = s.org_id;
  delete from public.enrollments where org_id = s.org_id;
  update public.cards set student_id = null where org_id = s.org_id;
  delete from public.students where org_id = s.org_id;
  delete from public.cards where org_id = s.org_id;
  delete from public.session_exceptions where org_id = s.org_id;
  delete from public.group_schedule where org_id = s.org_id;
  delete from public.expenses where org_id = s.org_id;
  delete from public.groups where org_id = s.org_id;
  delete from public.centers where org_id = s.org_id;
  delete from public.org_counters where org_id = s.org_id;
  delete from public.audit_log where org_id = s.org_id;
  update public.orgs set settings = settings - 'demo' where id = s.org_id;
end $$;

-- ---------------------------------------------------------------------------
-- بوابة الطالب وولي الأمر (دالة واحدة؛ تتحقق من الرقم والكود معًا)
-- ---------------------------------------------------------------------------
create or replace function app.portal_payload(p_student uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  stu public.students;
  o public.orgs;
  v_show_avg boolean;
  v_att jsonb; v_scores jsonb; v_groups jsonb; v_ledger jsonb; v_bal numeric; v_charged numeric; v_paid numeric;
begin
  select * into stu from public.students where id = p_student;
  select * into o from public.orgs where id = stu.org_id;
  v_show_avg := coalesce(o.settings ->> 'portal_show_avg', 'true') <> 'false';

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'name', g.name, 'grade', g.grade, 'center_name', c.name, 'next_homework', g.next_homework,
           'schedule', coalesce((select jsonb_agg(jsonb_build_object('weekday', gs.weekday, 'day', app.ar_weekday(gs.weekday),
                                  'start_time', to_char(gs.start_time, 'HH24:MI'), 'end_time', to_char(gs.end_time, 'HH24:MI')) order by gs.weekday, gs.start_time)
                                  from public.group_schedule gs where gs.group_id = g.id), '[]'::jsonb)) order by g.name), '[]'::jsonb)
    into v_groups
    from public.enrollments e join public.groups g on g.id = e.group_id and g.deleted_at is null join public.centers c on c.id = g.center_id
   where e.student_id = stu.id and e.status in ('active', 'paused');

  select jsonb_build_object(
           'summary', jsonb_build_object(
             'total', count(*) filter (where a.status <> 'excused'),
             'present', count(*) filter (where a.status in ('present', 'late')),
             'late', count(*) filter (where a.status = 'late'),
             'absent', count(*) filter (where a.status = 'absent'),
             'excused', count(*) filter (where a.status = 'excused'),
             'pct', case when count(*) filter (where a.status <> 'excused') = 0 then null
                         else round(100.0 * count(*) filter (where a.status in ('present', 'late')) / count(*) filter (where a.status <> 'excused')) end),
           'homework', jsonb_build_object('complete', count(*) filter (where a.homework = 'complete'),
                                          'partial', count(*) filter (where a.homework = 'partial'),
                                          'none', count(*) filter (where a.homework = 'none')),
           'rows', coalesce((select jsonb_agg(jsonb_build_object('date', x.session_date, 'start_time', to_char(x.start_time, 'HH24:MI'),
                       'group_name', x.group_name, 'status', x.status, 'homework', x.homework) order by x.session_date desc, x.start_time desc)
                       from (select se.session_date, se.start_time, g.name as group_name, a2.status, a2.homework
                               from public.attendance a2 join public.sessions se on se.id = a2.session_id join public.groups g on g.id = se.group_id
                              where a2.student_id = stu.id and a2.deleted_at is null and (se.status = 'closed' or a2.status in ('present', 'late'))
                              order by se.session_date desc, se.start_time desc limit 40) x), '[]'::jsonb))
    into v_att
    from public.attendance a where a.student_id = stu.id and a.deleted_at is null;

  select coalesce(jsonb_agg(jsonb_build_object(
           'title', x.title, 'kind', x.kind, 'held_on', x.held_on, 'group_name', x.group_name,
           'score', x.score, 'total', x.total, 'absent', x.absent,
           'pct', case when x.score is null then null else round(100.0 * x.score / x.total, 1) end,
           'group_avg', case when v_show_avg then x.avg end) order by x.held_on desc), '[]'::jsonb)
    into v_scores
    from (select a.title, a.kind, a.held_on, g.name as group_name, sc.score, a.total, sc.absent,
                 (select round(avg(s2.score), 2) from public.scores s2 where s2.assessment_id = a.id and s2.score is not null) as avg
            from public.scores sc join public.assessments a on a.id = sc.assessment_id and a.deleted_at is null
            join public.groups g on g.id = a.group_id
           where sc.student_id = stu.id order by a.held_on desc limit 30) x;

  select coalesce(sum(amount), 0) into v_charged from public.charges where student_id = stu.id and voided_at is null;
  select coalesce(sum(amount), 0) into v_paid from public.payments where student_id = stu.id and voided_at is null;
  v_bal := v_charged - v_paid;

  -- الأحدث أولًا بحسب التاريخ المعروض (تاريخ الاستحقاق/الدفع) ثم وقت التسجيل
  select coalesce(jsonb_agg(l order by coalesce(l ->> 'date', l ->> 'at') desc, (l ->> 'at') desc), '[]'::jsonb) into v_ledger from (
    (select jsonb_build_object('type', 'charge', 'at', c.created_at, 'date', c.due_on, 'label', coalesce(c.description, 'مستحق'), 'amount', c.amount) as l
       from public.charges c where c.student_id = stu.id and c.voided_at is null order by c.due_on desc, c.created_at desc limit 20)
    union all
    (select jsonb_build_object('type', 'payment', 'at', p.created_at, 'date', p.paid_on, 'label', 'دفعة — إيصال ' || p.receipt_no, 'amount', p.amount)
       from public.payments p where p.student_id = stu.id and p.voided_at is null order by p.paid_on desc, p.created_at desc limit 20)) u;

  return jsonb_build_object(
    'teacher', jsonb_build_object('name', o.name, 'subject', o.subject, 'logo_url', o.logo_url, 'currency', o.currency),
    'student', jsonb_build_object('name', stu.name, 'code', stu.code, 'status', stu.status,
                                  'center_name', (select name from public.centers where id = stu.center_id)),
    'groups', v_groups,
    'next_session', app.next_session_of(stu.id, stu.org_id),
    'attendance', v_att,
    'scores', v_scores,
    'account', jsonb_build_object('charged', v_charged, 'paid', v_paid, 'balance', v_bal, 'currency', o.currency, 'recent', v_ledger));
end $$;

create or replace function public.portal_data(p_phone text, p_code text) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  v_phone text := app.norm_phone(p_phone);
  v_code text := nullif(btrim(app.norm_digits(coalesce(p_code, ''))), '');
  v_hdr jsonb;
  v_ip text;
  v_kp text := coalesce(v_phone, 'x:' || left(regexp_replace(coalesce(p_phone, ''), '\s', '', 'g'), 20));
  v_kc text := coalesce(v_code, 'x');
  v_fp int; v_fc int; v_fi int;
  r record;
  v_res jsonb := '[]'::jsonb;
begin
  begin
    v_hdr := nullif(current_setting('request.headers', true), '')::jsonb;
  exception when others then
    v_hdr := null;
  end;
  -- عنوان العميل: ترويسة Cloudflare أولًا (لا يستطيع العميل تزويرها)، ثم x-real-ip، ثم أول عنصر في x-forwarded-for.
  -- الحد لكل عنوان طبقة ثالثة فقط؛ الحماية الأساسية من التخمين هي الحدّ لكل رقم هاتف ولكل كود.
  v_ip := nullif(left(btrim(coalesce(nullif(btrim(v_hdr ->> 'cf-connecting-ip'), ''),
                                     nullif(btrim(v_hdr ->> 'x-real-ip'), ''),
                                     split_part(coalesce(v_hdr ->> 'x-forwarded-for', ''), ',', 1))), 64), '');

  select count(*) into v_fp from public.portal_attempts where kind = 'phone' and key = v_kp and at > now() - interval '15 minutes';
  select count(*) into v_fc from public.portal_attempts where kind = 'code' and key = v_kc and at > now() - interval '15 minutes';
  v_fi := case when v_ip is null then 0 else (select count(*) from public.portal_attempts where kind = 'ip' and key = v_ip and at > now() - interval '15 minutes') end;
  if v_fp >= 5 or v_fc >= 5 or v_fi >= 30 then
    return jsonb_build_object('ok', false, 'error', 'locked', 'retry_after', 900);
  end if;

  if v_phone is not null and v_code is not null then
    for r in
      select id from public.students
       where code = v_code and deleted_at is null and v_phone in (student_phone, father_phone, mother_phone)
       order by created_at limit 5
    loop
      v_res := v_res || app.portal_payload(r.id);
    end loop;
  end if;

  if jsonb_array_length(v_res) = 0 then
    insert into public.portal_attempts (kind, key) values ('phone', v_kp), ('code', v_kc);
    if v_ip is not null then insert into public.portal_attempts (kind, key) values ('ip', v_ip); end if;
    if random() < 0.02 then delete from public.portal_attempts where at < now() - interval '1 day'; end if;
    return jsonb_build_object('ok', false, 'error', 'invalid');
  end if;

  delete from public.portal_attempts where (kind = 'phone' and key = v_kp) or (kind = 'code' and key = v_kc);
  return jsonb_build_object('ok', true, 'results', v_res);
end $$;

-- فحص الاتصال وتثبيت المخطط (للمعالج الأول في الواجهة)
create or replace function public.schema_version() returns jsonb
language sql stable as $$
  select jsonb_build_object('app', 'teacher-platform', 'version', 1)
$$;


-- >>>>>>>>>> 10_lists.sql
-- ============================================================================
-- 10_lists.sql — قوائم التصفح وفحص الكارت والمستحقات الجماعية
-- (تُنفَّذ قبل 99_grants.sql حتى تُمنح صلاحية التنفيذ تلقائيًا)
-- ============================================================================

-- ---------------------------------------------------------------------------
-- قائمة الطلاب مع الفلاتر (تبويب الطلاب، كشوف الطباعة، رسائل جماعية)
-- تعمل بصلاحيات المستخدم (RLS): المساعد يرى طلاب سناتره فقط.
--   p_group_id  : طلاب مجموعة (تسجيل غير منتهٍ)
--   p_center_id : طلاب مسجّلون في السنتر أو لهم تسجيل في إحدى مجموعاته
--   p_status    : active | paused | withdrawn | null = الكل
--   p_owes      : عليه مبلغ فقط
--   p_order     : name | recent | balance | code
-- ---------------------------------------------------------------------------
create or replace function public.list_students(
  p_group_id uuid default null,
  p_center_id uuid default null,
  p_status text default null,
  p_owes boolean default false,
  p_order text default 'name',
  p_limit integer default 60,
  p_offset integer default 0
) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare
  v_limit int := least(greatest(coalesce(p_limit, 60), 1), 200);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
  v_order text := coalesce(nullif(btrim(p_order), ''), 'name');
  v_total int := 0;
  v_rows jsonb;
begin
  if app.my_org() is null then
    perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff');
  end if;
  if p_status is not null and p_status not in ('active', 'paused', 'withdrawn') then
    perform app.fail('الحالة غير صالحة.', 'invalid_status');
  end if;
  if v_order not in ('name', 'recent', 'balance', 'code') then v_order := 'name'; end if;

  with base as (
    select st.id, st.code, st.name, st.search_name, st.status, st.photo_url, st.center_id, st.joined_on, st.created_at,
           app.balance_of(st.id) as balance
      from public.students st
     where st.deleted_at is null
       and (p_status is null or st.status = p_status)
       and (p_center_id is null
            or st.center_id = p_center_id
            or exists (select 1 from public.enrollments e
                        where e.student_id = st.id and e.center_id = p_center_id and e.status <> 'ended'))
       and (p_group_id is null
            or exists (select 1 from public.enrollments e
                        where e.student_id = st.id and e.group_id = p_group_id and e.status <> 'ended'))
  ), filtered as (
    select * from base where (not coalesce(p_owes, false)) or balance > 0
  ), paged as (
    select f.*, count(*) over () as total_count,
           row_number() over (
             order by
               case when v_order = 'balance' then f.balance end desc nulls last,
               case when v_order = 'recent' then f.created_at end desc nulls last,
               case when v_order = 'code' then length(f.code) end asc nulls last,
               case when v_order = 'code' then f.code end asc nulls last,
               f.search_name, f.id) as rn
      from filtered f
  ), page as (
    select * from paged where rn > v_offset and rn <= v_offset + v_limit
  )
  select coalesce(max(p.total_count), 0),
         coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'code', p.code, 'name', p.name, 'status', p.status, 'photo_url', p.photo_url,
           'center_id', p.center_id, 'center_name', c.name, 'balance', p.balance, 'joined_on', p.joined_on,
           'groups', (select string_agg(g.name, '، ' order by g.name)
                        from public.enrollments e join public.groups g on g.id = e.group_id
                       where e.student_id = p.id and e.status in ('active', 'paused')),
           'group_ids', coalesce((select jsonb_agg(e.group_id)
                                    from public.enrollments e
                                   where e.student_id = p.id and e.status in ('active', 'paused')), '[]'::jsonb)
         ) order by p.rn), '[]'::jsonb)
    into v_total, v_rows
    from page p left join public.centers c on c.id = p.center_id;

  -- عند تجاوز الصفحة الأخيرة لا تظهر صفوف فيبقى الإجمالي صفرًا؛ نعيد حسابه
  if v_total = 0 and v_offset > 0 then
    select count(*) into v_total from public.students st
     where st.deleted_at is null
       and (p_status is null or st.status = p_status)
       and (p_center_id is null or st.center_id = p_center_id
            or exists (select 1 from public.enrollments e where e.student_id = st.id and e.center_id = p_center_id and e.status <> 'ended'))
       and (p_group_id is null
            or exists (select 1 from public.enrollments e where e.student_id = st.id and e.group_id = p_group_id and e.status <> 'ended'))
       and (not coalesce(p_owes, false) or app.balance_of(st.id) > 0);
  end if;

  return jsonb_build_object('total', v_total, 'limit', v_limit, 'offset', v_offset, 'rows', v_rows);
end $$;

-- ---------------------------------------------------------------------------
-- فحص كارت قبل التسجيل: new (جاهز) | used (مستخدم) | void (ملغى) | unknown (غير مطبوع)
-- لا يكشف اسم الطالب إلا لمن يحق له رؤيته.
-- ---------------------------------------------------------------------------
create or replace function public.check_card(p_code text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  v_code text := nullif(btrim(regexp_replace(app.norm_digits(coalesce(p_code, '')), '\D', '', 'g')), '');
  c public.cards;
  stu public.students;
  v_visible boolean := false;
begin
  if v_code is null then
    return jsonb_build_object('state', 'empty', 'code', null, 'message', 'اكتب الكود أو امسح الكارت.');
  end if;
  select * into c from public.cards where org_id = s.org_id and code = v_code;
  if c.id is null then
    return jsonb_build_object('state', 'unknown', 'code', v_code, 'message', 'هذا الكود غير مطبوع في أي دفعة.');
  end if;
  if c.status = 'void' then
    return jsonb_build_object('state', 'void', 'code', v_code, 'message', 'هذا الكارت ملغى ولا يمكن استخدامه.');
  end if;
  if c.status = 'used' then
    select * into stu from public.students where id = c.student_id and org_id = s.org_id;
    if stu.id is not null then
      v_visible := app.can_center(s, stu.center_id)
                   or exists (select 1 from public.enrollments e
                               where e.student_id = stu.id and e.center_id = any (s.allowed_centers));
    end if;
    return jsonb_build_object('state', 'used', 'code', v_code, 'message', 'هذا الكارت مسجَّل لطالب بالفعل.',
                              'student', case when v_visible then jsonb_build_object('id', stu.id, 'name', stu.name) else null end);
  end if;
  return jsonb_build_object('state', 'new', 'code', v_code, 'message', 'الكارت جاهز للتسجيل.');
end $$;

-- ---------------------------------------------------------------------------
-- مستحق إضافي لكل طلاب مجموعة (ملزمة، كتاب…) — للمعلم فقط
-- ---------------------------------------------------------------------------
create or replace function public.add_group_charge(
  p_group_id uuid, p_amount numeric, p_description text, p_kind text default 'extra'
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  g public.groups;
  v_amount numeric := round(coalesce(p_amount, 0), 2);
  v_n int;
begin
  if coalesce(p_kind, 'extra') <> 'extra' then
    perform app.fail('نوع المستحق غير صالح.', 'invalid_kind');
  end if;
  if v_amount <= 0 or v_amount > 1000000 then
    perform app.fail('المبلغ غير صالح.', 'invalid_amount');
  end if;
  if p_description is null or btrim(p_description) = '' then
    perform app.fail('اكتب بيانًا للمبلغ (مثل: ملزمة الفصل الأول).', 'invalid_description');
  end if;
  select * into g from public.groups where id = p_group_id and org_id = s.org_id and deleted_at is null;
  if g.id is null then perform app.fail('المجموعة غير موجودة.', 'group_not_found'); end if;

  insert into public.charges (org_id, student_id, center_id, group_id, kind, description, amount, due_on, created_by)
  select s.org_id, e.student_id, g.center_id, g.id, 'extra', btrim(p_description), v_amount, app.org_today(s.org_id), s.id
    from public.enrollments e
    join public.students st on st.id = e.student_id and st.deleted_at is null
   where e.group_id = g.id and e.status = 'active';
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'count', v_n, 'amount', v_amount, 'total', v_n * v_amount);
end $$;


-- >>>>>>>>>> 99_grants.sql
-- ============================================================================
-- 99_grants.sql — صلاحيات التنفيذ، Realtime، تخزين الصور
-- ============================================================================

-- لا أحد ينفّذ دوال public افتراضيًا، ثم نمنح بشكل صريح
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on all functions in schema public to authenticated;

-- البوابة وفحص الاتصال فقط متاحان للزائر (anon)
revoke execute on function public.me() from anon;
grant execute on function public.portal_data(text, text) to anon, authenticated;
grant execute on function public.schema_version() to anon, authenticated;

-- الدوال الداخلية (مخطط app) تُستدعى من سياسات RLS ودوال القراءة
revoke execute on all functions in schema app from public, anon;
grant execute on all functions in schema app to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Realtime: التزامن اللحظي بين أجهزة المعلم والمساعد
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['attendance', 'payments', 'sessions', 'scores', 'day_closings'] loop
      begin
        execute format('alter publication supabase_realtime add table public.%I', t);
      exception when duplicate_object then null;
      end;
    end loop;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Storage: صور الطلاب (bucket خاص؛ كل معلم في مجلد باسم org_id)
-- ---------------------------------------------------------------------------
do $$
begin
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('student-photos', 'student-photos', false, 1048576, array['image/jpeg', 'image/png', 'image/webp'])
  on conflict (id) do nothing;

  drop policy if exists student_photos_select on storage.objects;
  drop policy if exists student_photos_insert on storage.objects;
  drop policy if exists student_photos_update on storage.objects;
  drop policy if exists student_photos_delete on storage.objects;

  create policy student_photos_select on storage.objects for select to authenticated
    using (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text);
  create policy student_photos_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text);
  create policy student_photos_update on storage.objects for update to authenticated
    using (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text)
    with check (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text);
  create policy student_photos_delete on storage.objects for delete to authenticated
    using (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text and (select app.is_owner()));
exception when others then
  raise notice 'تعذر إعداد تخزين الصور تلقائيًا (%). أنشئ bucket باسم student-photos يدويًا من لوحة Storage.', sqlerrm;
end $$;

-- تحديث ذاكرة PostgREST المؤقتة للمخطط
notify pgrst, 'reload schema';
