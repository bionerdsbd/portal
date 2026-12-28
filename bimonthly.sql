-- 📊 দ্বি-মাসিক রিপোর্ট (জানু–ফেব্রু, মার্চ–এপ্রিল, …, নভে–ডিসে)
-- স্টুডেন্ট: my_bimonthly(p_token, p_start)  ·  অ্যাডমিন: admin_bimonthly(p_token, p_batch, p_start)
-- p_start = 'YYYY-MM' (সময়কালের প্রথম মাস, বিজোড় মাস); null = সর্বশেষ সময়কাল

create or replace function _bim_start(d date) returns date language sql immutable as $$
  select make_date(extract(year from d)::int, ((extract(month from d)::int - 1) / 2) * 2 + 1, 1)
$$;

-- একটা ব্যাচের যে সময়কালগুলোতে পরীক্ষা আছে (নতুন আগে)
create or replace function _bim_periods(p_batch text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_char(s, 'YYYY-MM') order by s desc), '[]'::jsonb)
  from (select distinct _bim_start(exam_date) s from exams where batch = p_batch) t
$$;

-- একটা ব্যাচের একটা সময়কালের পূর্ণ রিপোর্ট (সব স্টুডেন্ট)
create or replace function _bim_batch(p_batch text, p_from date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_to date := (p_from + interval '2 months')::date; r jsonb;
begin
  with ex as (
    select e.id, e.title, e.subject, e.exam_date, e.total_marks::numeric tm,
           (select max(marks) from results where exam_id = e.id) hi,
           (select round(avg(marks), 2) from results where exam_id = e.id) av,
           (select count(*) from results where exam_id = e.id) n
    from exams e where e.batch = p_batch and e.exam_date >= p_from and e.exam_date < v_to),
  st as (
    select s.roll, s.name, s.institution, s.phone, s.father_phone, s.mother_phone,
           -- পরে ভর্তি = ব্যাচের প্রথম অ্যাকাউন্টগুলোর ৩ দিন পরে তৈরি; ভর্তির দিন = অ্যাকাউন্ট তৈরি বা প্রথম রেজাল্ট, যেটা আগে
           case when s.created_at::date > (select min(created_at)::date + 3 from students where batch = p_batch)
                then least(s.created_at::date, coalesce((select min(e2.exam_date) from results r2 join exams e2 on e2.id = r2.exam_id
                                                         where r2.roll = s.roll and e2.batch = p_batch), s.created_at::date))
           end joined
    from students s where s.batch = p_batch),
  cell as (
    select st.roll, ex.id, ex.tm, r.marks,
           coalesce(r.marks is null and ex.exam_date < st.joined, false) pre
    from st cross join ex left join results r on r.exam_id = ex.id and r.roll = st.roll),
  agg as (
    select roll,
           count(marks) taken,
           count(*) filter (where not pre) eligible,
           count(*) filter (where marks is not null and marks / nullif(tm, 0) >= 0.4) passed,
           coalesce(sum(marks / nullif(tm, 0) * 100), 0) tot_pct,
           coalesce(sum(marks), 0) tot,
           round(avg(marks / nullif(tm, 0) * 100), 2) avg_pct,
           jsonb_object_agg(id::text, marks) filter (where marks is not null) m,
           coalesce(jsonb_agg(id) filter (where pre), '[]'::jsonb) pre
    from cell group by roll)
  select jsonb_build_object(
    'batch', p_batch, 'start', to_char(p_from, 'YYYY-MM'),
    'exams', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'title', title, 'subject', subject, 'date', exam_date,
              'total', tm, 'hi', hi, 'avg', av, 'n', n) order by exam_date, id) from ex), '[]'::jsonb),
    'students', coalesce((select jsonb_agg(jsonb_build_object('roll', st.roll, 'name', st.name, 'institution', st.institution,
              'phone', st.phone, 'father_phone', st.father_phone, 'mother_phone', st.mother_phone,
              'taken', a.taken, 'eligible', a.eligible, 'passed', a.passed, 'total', round(a.tot, 2),
              'total_pct', round(a.tot_pct, 2), 'avg', a.avg_pct, 'm', coalesce(a.m, '{}'::jsonb), 'pre', a.pre)
              order by a.tot_pct desc, lower(st.name)) from st join agg a on a.roll = st.roll where a.taken > 0), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- স্টুডেন্ট: নিজের রিপোর্ট (অন্যদের নাম/নম্বর/মেধাক্রম যায় না)
create or replace function my_bimonthly(p_token uuid, p_start text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare who text := _session(p_token, false); b text; per jsonb; s date; v_full jsonb; mine jsonb;
begin
  select batch into b from students where roll = who;
  per := _bim_periods(b);
  if jsonb_array_length(per) = 0 then return jsonb_build_object('periods', per, 'report', null); end if;
  s := to_date(coalesce(p_start, per ->> 0) || '-01', 'YYYY-MM-DD');
  v_full := _bim_batch(b, _bim_start(s));
  select x into mine from jsonb_array_elements(v_full -> 'students') x where x ->> 'roll' = who;
  if mine is not null then mine := mine - 'phone' - 'father_phone' - 'mother_phone'; end if;
  return jsonb_build_object('periods', per,
    'report', jsonb_build_object('batch', b, 'start', v_full ->> 'start', 'exams', v_full -> 'exams', 'me', mine));
end $$;

-- অ্যাডমিন: ব্যাচের সবার রিপোর্ট (মোট % অনুযায়ী সাজানো)
create or replace function admin_bimonthly(p_token uuid, p_batch text, p_start text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare per jsonb; s date;
begin
  perform _require_admin(p_token);
  per := _bim_periods(p_batch);
  if jsonb_array_length(per) = 0 then return jsonb_build_object('periods', per, 'report', null); end if;
  s := to_date(coalesce(p_start, per ->> 0) || '-01', 'YYYY-MM-DD');
  return jsonb_build_object('periods', per, 'report', _bim_batch(p_batch, _bim_start(s)));
end $$;

revoke all on function _bim_batch(text, date) from public, anon, authenticated;
revoke all on function _bim_periods(text) from public, anon, authenticated;
grant execute on function my_bimonthly(uuid, text) to anon, authenticated;
grant execute on function admin_bimonthly(uuid, text, text) to anon, authenticated;
