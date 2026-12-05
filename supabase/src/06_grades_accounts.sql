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
