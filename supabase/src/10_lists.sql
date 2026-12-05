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
