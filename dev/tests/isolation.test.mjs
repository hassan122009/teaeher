// اختبار العزل الشامل (fuzz منظّم) — يستدعي كل دالة RPC في المخطط العام بمعرّفات ليست لصاحب الطلب:
//   (أ) معلم مساحة أخرى ومستخدم بلا مساحة  ← بمعرّفات مساحة أ كلها
//   (ب) مساعد مقيّد بمركز واحد              ← بمعرّفات المركز الآخر في نفس المساحة
// ويتحقق أن (1) لا يظهر اسم/هاتف/كود دعوة محمي في النتيجة أو رسالة الخطأ، (2) لا يتغير أي صف محمي.
// يعمل على قاعدة مستقلة (platform_iso) كي لا يتعارض مع db.test.mjs.
// التشغيل:  cd dev && node --test --test-concurrency=1 tests/
import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { randomUUID } from 'node:crypto';
import path from 'node:path';
import pg from 'pg';

const here = path.dirname(fileURLToPath(import.meta.url));
const DB = 'platform_iso';
pg.types.setTypeParser(1082, (v) => v);
const pool = new pg.Pool({ host: '127.0.0.1', port: 54329, user: 'postgres', database: DB, max: 4 });

async function run(uid, role, fn) {
  const c = await pool.connect();
  try {
    await c.query('begin');
    await c.query(`set local role ${role}`);
    await c.query("select set_config('request.jwt.claims', $1, true)", [JSON.stringify(uid ? { sub: uid, role } : { role })]);
    await c.query("select set_config('request.headers', $1, true)", [JSON.stringify({ 'x-forwarded-for': '203.0.113.77' })]);
    const out = await fn(c);
    await c.query('commit');
    return out;
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally {
    c.release();
  }
}
// استدعاء دالة بوسائط مسمّاة مع تحويل صريح لنوع كل وسيط (يلزم لـ jsonb والمصفوفات)
const call = (uid, fn, args, types = {}) => run(uid, 'authenticated', async (c) => {
  const keys = Object.keys(args);
  const vals = keys.map((k) => (types[k] === 'jsonb' && args[k] !== null ? JSON.stringify(args[k]) : args[k]));
  const text = `select public.${fn}(${keys.map((k, i) => `${k} => $${i + 1}${types[k] ? `::${types[k]}` : ''}`).join(', ')}) as r`;
  return (await c.query(text, vals)).rows[0].r;
});
const admin = (text, params = []) => pool.query(text, params);
const mkUser = async (email) => (await admin('insert into auth.users (email) values ($1) returning id', [email])).rows[0].id;

const S = {};
before(() => { execSync('./db.sh reset', { cwd: path.join(here, '..'), stdio: 'pipe', env: { ...process.env, PLATFORM_DB: DB } }); });
after(async () => { await pool.end(); });

// ---------------------------------------------------------------------------------------------- تجهيز البيانات
test('تجهيز: مساحتان ومساعد مقيّد بمركز وبيانات كاملة', async () => {
  S.ownerA = await mkUser('isoA@test');
  S.ownerB = await mkUser('isoB@test');
  S.asst1 = await mkUser('isoAsst@test');
  S.nobody = await mkUser('isoNobody@test');
  S.orgA = await call(S.ownerA, 'create_org', { p_name: 'أ/ سر المساحة الأولى', p_subject: 'رياضيات' });
  S.orgB = await call(S.ownerB, 'create_org', { p_name: 'أ/ مساحة المهاجم' });
  await call(S.ownerA, 'load_demo_data', {});
  const cs = (await admin('select id, name from centers where org_id = $1 order by name', [S.orgA])).rows;
  assert.ok(cs.length >= 2, 'البيانات التجريبية تنشئ مركزين على الأقل');
  [S.c1, S.c2] = [cs[0].id, cs[1].id];
  S.c1Name = cs[0].name; S.c2Name = cs[1].name;

  const inv = await call(S.ownerA, 'create_invite', { p_name: 'مساعد المركز الأول', p_centers: [S.c1], p_can_collect: true }, { p_centers: 'uuid[]' });
  assert.equal((await call(S.asst1, 'redeem_invite', { p_code: inv.code, p_name: 'سعد' })).ok, true);
  // دعوة معلّقة (سرّية) ومصروف واستثناء وإقفال يوم في مساحة أ ليكون لكل نوع معرّف
  S.inviteA = (await call(S.ownerA, 'create_invite', { p_name: 'دعوة معلّقة', p_centers: [S.c2], p_can_collect: false }, { p_centers: 'uuid[]' })).code;
  const today = (await admin("select (now() at time zone 'Africa/Cairo')::date as d")).rows[0].d;
  S.today = today;
  S.from = (await admin("select ($1::date - 60)::text d", [today])).rows[0].d;
  await call(S.ownerA, 'add_expense', { p: { center_id: S.c1, amount: 40, description: 'مصروف أ', date: today } }, { p: 'jsonb' }).catch(() => {});
  await call(S.ownerA, 'add_expense', { p: { center_id: S.c2, amount: 60, description: 'مصروف المركز الثاني', date: today } }, { p: 'jsonb' }).catch(() => {});
  const g2 = (await admin('select id from groups where org_id = $1 and center_id = $2 limit 1', [S.orgA, S.c2])).rows[0].id;
  await call(S.ownerA, 'add_exception', { p: { kind: 'cancel', date: today, group_id: g2 } }, { p: 'jsonb' }).catch(() => {});
  await call(S.ownerA, 'close_day', { p_date: today, p_counted: 0 }).catch(() => {});

  // مساحة ب: بياناتها الخاصة بأسماء مختلفة تمامًا
  const bc = await call(S.ownerB, 'save_center', { p: { name: 'سنتر المهاجم' } }, { p: 'jsonb' });
  await call(S.ownerB, 'save_group', { p: { center_id: bc, name: 'مجموعة المهاجم', session_price: 10, schedule: [{ weekday: 1, start_time: '10:00', end_time: '12:00' }] } }, { p: 'jsonb' });
  const bg = (await admin('select id from groups where org_id = $1', [S.orgB])).rows[0].id;
  await call(S.ownerB, 'generate_cards', { p_start: 70001, p_count: 5, p_len: 5 });
  await call(S.ownerB, 'register_student', { p_center_id: bc, p_group_id: bg, p_name: 'طالب المهاجم', p_father_phone: '01099990000', p_code: '70001' });
  assert.ok((await admin('select count(*)::int n from students where org_id = $1', [S.orgA])).rows[0].n >= 20);
});

// ---------------------------------------------------------------------------------------------- أدوات الاختبار
const SKIP = new Set(['create_org', 'redeem_invite', 'portal_data', 'load_demo_data']);
const SOFT = (s) => String(s).replace(/\s+/g, ' ');

const idsOf = async (table, where, params) => (await admin(`select id from public.${table} where ${where} order by id`, params)).rows.map((r) => r.id);
const spread = (a) => (a.length <= 3 ? a : [a[0], a[Math.floor(a.length / 2)], a[a.length - 1]]);

async function mkPools(scope) {
  const org = scope === 'org';
  const byCenter = (t) => (org ? idsOf(t, 'org_id = $1', [S.orgA]) : idsOf(t, 'org_id = $1 and center_id = $2', [S.orgA, S.c2]));
  const orgWide = (t) => idsOf(t, 'org_id = $1', [S.orgA]);
  const P = {
    student: await byCenter('students'), group: await byCenter('groups'), session: await byCenter('sessions'),
    assessment: await byCenter('assessments'), payment: await byCenter('payments'), charge: await byCenter('charges'),
    enrollment: await byCenter('enrollments'), attendance: await byCenter('attendance'), expense: await byCenter('expenses'),
    exception: await byCenter('session_exceptions'),
    center: org ? await orgWide('centers') : [S.c2],
    staff: await orgWide('staff'), invite: await orgWide('invites'), template: await orgWide('message_templates'),
    closing: await orgWide('day_closings'), term: await orgWide('terms'),
  };
  P.codes = (await admin(org ? 'select code from cards where org_id = $1 order by code' : 'select c.code from cards c join students s on s.id = c.student_id where c.org_id = $1 and s.center_id = $2 order by c.code', org ? [S.orgA] : [S.orgA, S.c2])).rows.map((r) => r.code);
  for (const k of Object.keys(P)) P[k] = spread(P[k]);
  return P;
}

const TOKENS = {
  p_kind: ['students', 'payments', 'attendance', 'scores', 'absent2', 'owes', 'homework', 'low_scores', 'grade', 'absent', 'extra', 'adjustment', 'exam'],
  p_status: ['present', 'absent', 'late', 'excused', 'done', 'partial', 'missing', 'full', 'none', 'active', 'withdrawn', 'graduated', 'paused', 'confirmed', 'rejected'],
  p_entity: ['students', 'groups', 'centers', 'assessments', 'expenses', 'payments', 'attendance'],
  p_method: ['qr', 'typed', 'name', 'cash'],
  p_q: ['أحمد', 'محمد', '01', '100'],
  p_order: ['name', 'balance', 'code'],
  p_primary: ['father', 'mother', 'student'],
};
const P_ID_KIND = { delete_assessment: 'assessment', update_assessment: 'assessment', delete_center: 'center', delete_exception: 'exception', delete_expense: 'expense', delete_group: 'group', delete_template: 'template', revoke_invite: 'invite' };
const ID_ARG = {
  p_student_id: 'student', p_group_id: 'group', p_from_group_id: 'group', p_to_group_id: 'group', p_center_id: 'center', p_session_id: 'session',
  p_assessment_id: 'assessment', p_payment_id: 'payment', p_charge_id: 'charge', p_staff_id: 'staff', p_enrollment_id: 'enrollment',
  p_attendance_id: 'attendance', p_closing_id: 'closing',
};

function payloads(P, today) {
  const kinds = ['extra', 'cancel', 'holiday'];
  const idKinds = ['center', 'group', 'template', 'assessment', 'expense', 'exception', 'enrollment', 'staff', 'student'];
  const base = {
    name: 'HACKED', title: 'HACKED', description: 'HACKED', body: 'HACKED', text: 'HACKED', note: 'HACKED', date: today, start_time: '10:00', end_time: '11:00',
    amount: 7, price: 7, total: 7, share_pct: 99, rent_monthly: 99, session_price: 7, billing_mode: 'session', can_collect: true, active: true, role: 'owner',
    status: 'withdrawn', center_id: P.center[0], group_id: P.group[0], student_id: P.student[0], allowed_centers: P.center, grade: 'HACKED',
    schedule: [{ weekday: 1, start_time: '10:00', end_time: '12:00' }], currency: 'HACKED', timezone: 'UTC',
  };
  return idKinds.map((k, i) => ({ ...base, id: (P[k] && P[k][0]) || randomUUID(), kind: kinds[i % 3] }));
}

function cands(fn, name, type, P, today) {
  if (name === 'p_id') return P[P_ID_KIND[fn] || 'student'].length ? P[P_ID_KIND[fn] || 'student'] : [randomUUID()];
  if (ID_ARG[name]) return P[ID_ARG[name]].length ? P[ID_ARG[name]] : [randomUUID()];
  if (name === 'p_ref') return [P.group[0], P.assessment[0], P.session[0], P.student[0]].filter(Boolean);
  if (name === 'p_client_id') return [randomUUID()];
  if (name === 'p_student_ids') return [P.student];
  if (name === 'p_centers') return [P.center];
  if (name === 'p_codes') return [P.codes.slice(0, 3)];
  if (name === 'p_code') return P.codes.length ? P.codes : ['10001'];
  if (name === 'p_new_code') return ['98765', ...P.codes.slice(0, 1)];
  if (name === 'p_rows') return [[{ name: 'HACKED', father_phone: '01000000009', student_phone: '01000000010', code: '98001' }]];
  if (name === 'p_params') return [{ threshold: 1, group_id: P.group[0], center_id: P.center[0] }];
  if (name === 'p') return payloads(P, today);
  if (TOKENS[name]) return TOKENS[name];
  if (name === 'p_photo_path') return [`${S.orgA}/students/x.jpg`];
  if (name === 'p_to') return type === 'date' ? [today] : ['01000000001'];
  if (['p_student_phone', 'p_father_phone', 'p_mother_phone'].includes(name)) return ['01000000001'];
  if (name === 'p_from') return [S.from];
  if (['p_date', 'p_starts_on', 'p_ends_on'].includes(name)) return [today];
  if (name === 'p_amount') return [5];
  if (name === 'p_total') return [10];
  if (name === 'p_score') return [5];
  if (name === 'p_limit') return [30];
  if (name === 'p_start') return [90000];
  if (name === 'p_count') return [3];
  if (name === 'p_len') return [5];
  if (name === 'p_min' || name === 'p_threshold') return [1];
  if (name === 'p_special_price') return [null];
  if (type === 'uuid') return [randomUUID()];
  if (type === 'text') return ['HACKED'];
  if (type === 'integer' || type === 'numeric') return [1];
  if (type === 'boolean') return [false, true];
  if (type === 'date') return [today];
  if (type === 'jsonb') return [{}];
  if (type === 'uuid[]') return [P.student];
  if (type === 'text[]') return [P.codes.slice(0, 2)];
  return [null];
}

const SPECIAL = {
  restore_item: (P) => [['students', 'student'], ['groups', 'group'], ['centers', 'center'], ['assessments', 'assessment'], ['expenses', 'expense']]
    .map(([e, k]) => ({ p_entity: e, p_id: (P[k] && P[k][0]) || randomUUID() })),
};

async function funcMeta() {
  return (await admin(`
    select p.proname as name, coalesce(p.proargnames, '{}') as names,
           array(select format_type(t, null) from unnest(p.proargtypes::oid[]) with ordinality x(t, i) order by i) as types
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prokind = 'f' order by 1`)).rows.filter((f) => !SKIP.has(f.name));
}

// بصمة صفوف محمية: md5 على XML ناتج الاستعلام نفسه (ترتيب ثابت)
const hash = async (query) => (await admin("select md5(query_to_xml($1, true, false, '')::text) h", [query])).rows[0].h;
async function snapshotOrg() {
  const tabs = (await admin(`select c.table_name t from information_schema.columns c join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name
                              where c.table_schema = 'public' and c.column_name = 'org_id' and t.table_type = 'BASE TABLE' order by 1`)).rows.map((r) => r.t);
  const out = { orgs: await hash(`select o.* from public.orgs o where o.id = '${S.orgA}' order by o::text`) };
  for (const t of tabs) out[t] = await hash(`select x.* from public.${t} x where x.org_id = '${S.orgA}' order by x::text`);
  return out;
}
async function snapshotCenter() {
  const tabs = (await admin(`select c.table_name t from information_schema.columns c join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name
                              where c.table_schema = 'public' and c.column_name = 'center_id' and t.table_type = 'BASE TABLE' order by 1`)).rows.map((r) => r.t);
  const out = { orgs: await hash(`select o.* from public.orgs o where o.id = '${S.orgA}' order by o::text`) };
  for (const t of tabs) out[`${t}@c2`] = await hash(`select x.* from public.${t} x where x.org_id = '${S.orgA}' and x.center_id = '${S.c2}' order by x::text`);
  for (const t of ['staff', 'invites', 'cards', 'terms', 'message_templates', 'centers']) out[t] = await hash(`select x.* from public.${t} x where x.org_id = '${S.orgA}' order by x::text`);
  return out;
}
const changed = (a, b) => Object.keys(a).filter((k) => a[k] !== b[k]);

async function attack({ who, uid, pools, markers, snapshot }) {
  const funcs = await funcMeta();
  const problems = [];
  let calls = 0, okCalls = 0;
  const touched = new Set();
  for (const f of funcs) {
    const types = Object.fromEntries(f.names.map((n, i) => [n, f.types[i] === 'jsonb' ? 'jsonb' : /\[\]$/.test(f.types[i]) || f.types[i] === 'timestamp with time zone' ? f.types[i] : null]).filter(([, t]) => t));
    const lists = f.names.map((n, i) => cands(f.name, n, f.types[i], pools, S.today));
    const K = Math.min(15, Math.max(1, ...lists.map((l) => l.length)));
    let variants = Array.from({ length: K }, (_, k) => Object.fromEntries(f.names.map((n, i) => [n, lists[i][k % lists[i].length]])));
    if (SPECIAL[f.name]) variants = SPECIAL[f.name](pools);
    const before = await snapshot();
    for (const args of variants) {
      calls++;
      let text;
      try {
        text = JSON.stringify(await call(uid, f.name, args, types));
        okCalls++; touched.add(f.name);
      } catch (e) {
        text = `${e.message} ${e.detail || ''} ${e.hint || ''}`;
      }
      const hit = markers.find((m) => SOFT(text).includes(m));
      if (hit) problems.push(`${who}: ${f.name}(${Object.keys(args).join(',')}) يكشف «${hit}»`);
    }
    const diff = changed(before, await snapshot());
    if (diff.length) problems.push(`${who}: ${f.name} غيّرت بيانات محمية في: ${diff.join(', ')}`);
  }
  return { problems, calls, okCalls, funcs: funcs.length, touched };
}

// ---------------------------------------------------------------------------------------------- الاختبارات
test('ضابط الإيجابية: العلامات والبصمة تلتقط التسرب والتغيير فعلًا', async () => {
  const names = (await admin('select name from students where org_id = $1', [S.orgA])).rows.map((r) => r.name);
  const owner = SOFT(JSON.stringify(await call(S.ownerA, 'list_students', { p_limit: 200 })));
  assert.ok(names.some((n) => owner.includes(n)), 'المالك الشرعي يرى الأسماء — إذن فحص التسرب ليس فارغًا');
  const a = await snapshotOrg();
  const id = (await admin('select id from students where org_id = $1 limit 1', [S.orgA])).rows[0].id;
  await call(S.ownerA, 'update_student', { p_student_id: id, p: { name: 'اسم معدّل للضبط' } }, { p: 'jsonb' });
  assert.ok(changed(a, await snapshotOrg()).includes('students'), 'البصمة تلتقط تعديلًا مشروعًا');
  await call(S.ownerA, 'update_student', { p_student_id: id, p: { name: 'اسم أصلي مستعاد' } }, { p: 'jsonb' });
});

test('معلم مساحة أخرى: كل الدوال بمعرّفات مساحة أ — لا تسرب ولا تعديل', async () => {
  const A = {
    names: (await admin('select name from students where org_id = $1', [S.orgA])).rows.map((r) => r.name),
    phones: (await admin(`select distinct p from (select student_phone p from students where org_id = $1 union all select father_phone from students where org_id = $1 union all select mother_phone from students where org_id = $1) q where p is not null`, [S.orgA])).rows.map((r) => r.p),
    other: [(await admin('select name from orgs where id = $1', [S.orgA])).rows[0].name, S.c1Name, S.c2Name, S.inviteA, 'مصروف المركز الثاني', 'مساعد المركز الأول'],
  };
  const markers = [...A.names, ...A.phones, ...A.other].filter(Boolean);
  const r = await attack({ who: 'معلم ب', uid: S.ownerB, pools: await mkPools('org'), markers, snapshot: snapshotOrg });
  console.log(`  معلم ب: ${r.funcs} دالة، ${r.calls} استدعاء، ${r.okCalls} نجحت على بياناته هو (${[...r.touched].length} دالة)`);
  assert.ok(r.calls > 300 && r.funcs >= 60);
  assert.deepEqual(r.problems, [], `\n${r.problems.join('\n')}`);
});

test('مستخدم بلا مساحة: كل الدوال بمعرّفات مساحة أ — لا تسرب ولا تعديل', async () => {
  const names = (await admin('select name from students where org_id = $1', [S.orgA])).rows.map((r) => r.name);
  const markers = [...names, S.c1Name, S.c2Name, S.inviteA];
  const r = await attack({ who: 'بلا مساحة', uid: S.nobody, pools: await mkPools('org'), markers, snapshot: snapshotOrg });
  console.log(`  بلا مساحة: ${r.calls} استدعاء، ${r.okCalls} نجحت (${[...r.touched].join(', ')})`);
  assert.deepEqual(r.problems, [], `\n${r.problems.join('\n')}`);
});

test('مساعد مقيّد بمركز: معرّفات المركز الآخر في مساحته — لا تسرب ولا تعديل', async () => {
  const ls = await call(S.asst1, 'list_students', { p_limit: 500 });
  const visible = new Set((Array.isArray(ls) ? ls : ls.rows).map((s) => s.name));
  const foreign = (await admin('select name, student_phone, father_phone, mother_phone from students where org_id = $1 and center_id = $2', [S.orgA, S.c2])).rows;
  const foreignNames = foreign.map((s) => s.name).filter((n) => !visible.has(n));
  assert.ok(foreignNames.length >= 5, 'طلاب المركز الآخر موجودون');
  const phones = foreign.flatMap((s) => [s.student_phone, s.father_phone, s.mother_phone]).filter(Boolean);
  const visGroups = new Set((await admin(`select name from groups where org_id = $1 and center_id = $2`, [S.orgA, S.c1])).rows.map((g) => g.name));
  const foreignGroups = (await admin(`select name from groups where org_id = $1 and center_id = $2`, [S.orgA, S.c2])).rows.map((g) => g.name).filter((n) => !visGroups.has(n));
  const markers = [...foreignNames, ...phones, ...foreignGroups, S.inviteA, S.c2Name, 'مصروف المركز الثاني'];
  const r = await attack({ who: 'مساعد المركز 1', uid: S.asst1, pools: await mkPools('c2'), markers, snapshot: snapshotCenter });
  console.log(`  مساعد المركز 1: ${r.calls} استدعاء، ${r.okCalls} نجحت (${[...r.touched].join(', ')})`);
  assert.ok(r.calls > 300);
  assert.deepEqual(r.problems, [], `\n${r.problems.join('\n')}`);
});
