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
