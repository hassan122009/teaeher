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
