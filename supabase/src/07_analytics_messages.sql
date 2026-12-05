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
