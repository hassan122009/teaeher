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
