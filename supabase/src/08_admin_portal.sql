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
