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
