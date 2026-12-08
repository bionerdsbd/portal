-- 🎯 অধ্যায়ভিত্তিক MCQ প্র্যাকটিস (BIO NERDS) — ২০২৬-১২-০৮
create table if not exists pr_chapters(
  ch text primary key,              -- অধ্যায়ের নাম (📚 বিষয় ও অধ্যায় তালিকার নামের সাথে হুবহু)
  is_free boolean not null default false,  -- true = বাইরের স্টুডেন্টও পারবে
  visible boolean not null default true,
  updated_at timestamptz default now());
create table if not exists pr_questions(
  id bigserial primary key, ch text not null references pr_chapters(ch) on update cascade on delete cascade,
  q text not null, opts jsonb not null, ans int not null, expl text, img text,
  created_at timestamptz default now());
create index if not exists pr_questions_ch on pr_questions(ch);
create table if not exists pr_progress(
  uid text not null, qid bigint not null references pr_questions(id) on delete cascade,
  n int not null default 0, ok int not null default 0, streak int not null default 0,
  last_ok boolean, last_at timestamptz default now(), primary key(uid, qid));
create index if not exists pr_progress_uid on pr_progress(uid, last_at desc);
alter table pr_chapters enable row level security;
alter table pr_questions enable row level security;
alter table pr_progress enable row level security;

-- কে এই অধ্যায় পারবে: অ্যাডমিন, পোর্টালের স্টুডেন্ট (সব দৃশ্যমান অধ্যায়), বাইরের স্টুডেন্ট (শুধু ফ্রি)
create or replace function _pr_ok(p_kind text, p_ch text) returns boolean language sql stable security definer set search_path=public as $$
  select case when p_kind = 'admin' then exists(select 1 from pr_chapters where ch = p_ch)
              when p_kind = 'stu' then exists(select 1 from pr_chapters where ch = p_ch and visible)
              when p_kind = 'guest' then exists(select 1 from pr_chapters where ch = p_ch and visible and is_free)
              else false end $$;

-- অধ্যায়ের তালিকা + আমার অগ্রগতি
create or replace function pr_list(p_token text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; begin
  select * into u from _oe_user(p_token) limit 1;
  return jsonb_build_object('me', case when u.uid is null then null else jsonb_build_object('uid',u.uid,'kind',u.kind) end,
   'chapters', coalesce((select jsonb_agg(x order by x->>'ch') from (
     select jsonb_build_object('ch', c.ch, 'free', c.is_free, 'visible', c.visible,
       'n', (select count(*) from pr_questions q where q.ch = c.ch),
       'open', coalesce(_pr_ok(u.kind, c.ch), false),
       'seen', (select count(*) from pr_progress p join pr_questions q on q.id = p.qid where q.ch = c.ch and p.uid = u.uid),
       'mastered', (select count(*) from pr_progress p join pr_questions q on q.id = p.qid where q.ch = c.ch and p.uid = u.uid and p.streak >= 2),
       'ok', (select coalesce(sum(p.ok),0) from pr_progress p join pr_questions q on q.id = p.qid where q.ch = c.ch and p.uid = u.uid),
       'tries', (select coalesce(sum(p.n),0) from pr_progress p join pr_questions q on q.id = p.qid where q.ch = c.ch and p.uid = u.uid)) x
     from pr_chapters c where (c.visible or u.kind = 'admin') and exists(select 1 from pr_questions q where q.ch = c.ch)) t), '[]'::jsonb));
end $$;

-- পরের প্রশ্ন: না-দেখা আর ভুল করা প্রশ্নের ওজন বেশি, ঠিক হতে থাকলে কমে; শেষ কয়েকটা বাদ
create or replace function pr_next(p_token text, p_ch text, p_skip bigint[] default '{}') returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; r record; tot int; begin
  select * into u from _oe_user(p_token) limit 1;
  if u.uid is null then raise exception 'LOGIN_REQUIRED'; end if;
  if not _pr_ok(u.kind, p_ch) then raise exception 'এই অধ্যায়ের প্র্যাকটিস শুধু BIO NERDS-এর স্টুডেন্টদের জন্য'; end if;
  select count(*) into tot from pr_questions where ch = p_ch;
  select q.id, q.q, q.opts, q.img, p.n, p.streak, p.last_ok into r
    from pr_questions q left join pr_progress p on p.qid = q.id and p.uid = u.uid
   where q.ch = p_ch and (tot <= coalesce(array_length(p_skip,1),0) or not (q.id = any(coalesce(p_skip,'{}'))))
   order by -ln(greatest(random(), 1e-9)) / (case when p.qid is null then 6
                                                   when p.last_ok = false then 8
                                                   else 3.0 / (1 + 2 * p.streak) end)
   limit 1;
  if r.id is null then return null; end if;
  return jsonb_build_object('id', r.id, 'q', r.q, 'opts', r.opts, 'img', r.img, 'new', r.n is null, 'was_wrong', r.last_ok = false);
end $$;

-- উত্তর জমা → সঠিক উত্তর + ব্যাখ্যা
create or replace function pr_answer(p_token text, p_qid bigint, p_pick int) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; q record; good boolean; begin
  select * into u from _oe_user(p_token) limit 1;
  if u.uid is null then raise exception 'LOGIN_REQUIRED'; end if;
  select * into q from pr_questions where id = p_qid;
  if q.id is null or not _pr_ok(u.kind, q.ch) then raise exception 'প্রশ্নটা পাওয়া যায়নি'; end if;
  good := p_pick = q.ans;
  insert into pr_progress(uid, qid, n, ok, streak, last_ok, last_at) values(u.uid, q.id, 1, good::int, good::int, good, now())
  on conflict (uid, qid) do update set n = pr_progress.n + 1, ok = pr_progress.ok + good::int,
     streak = case when good then pr_progress.streak + 1 else 0 end, last_ok = good, last_at = now();
  return jsonb_build_object('ok', good, 'ans', q.ans, 'expl', q.expl);
end $$;

create or replace function pr_reset(p_token text, p_ch text) returns void language plpgsql security definer set search_path=public,extensions as $$
declare u record; begin
  select * into u from _oe_user(p_token) limit 1;
  if u.uid is null then raise exception 'LOGIN_REQUIRED'; end if;
  delete from pr_progress p using pr_questions q where q.id = p.qid and q.ch = p_ch and p.uid = u.uid;
end $$;

-- ===== অ্যাডমিন =====
create or replace function pr_admin_list(p_token text) returns jsonb language plpgsql security definer set search_path=public as $$
begin perform _require_admin(p_token);
  return coalesce((select jsonb_agg(jsonb_build_object('ch', c.ch, 'free', c.is_free, 'visible', c.visible,
    'n', (select count(*) from pr_questions q where q.ch = c.ch),
    'users', (select count(distinct p.uid) from pr_progress p join pr_questions q on q.id = p.qid where q.ch = c.ch),
    'tries', (select coalesce(sum(p.n),0) from pr_progress p join pr_questions q on q.id = p.qid where q.ch = c.ch)) order by c.ch) from pr_chapters c), '[]'::jsonb);
end $$;

create or replace function pr_admin_chapter(p_token text, p_ch text, p_free boolean, p_visible boolean, p_new_name text default null) returns void language plpgsql security definer set search_path=public as $$
begin perform _require_admin(p_token);
  insert into pr_chapters(ch, is_free, visible) values(p_ch, coalesce(p_free,false), coalesce(p_visible,true))
  on conflict (ch) do update set is_free = coalesce(p_free, pr_chapters.is_free), visible = coalesce(p_visible, pr_chapters.visible), updated_at = now();
  if coalesce(p_new_name,'') <> '' and p_new_name <> p_ch then update pr_chapters set ch = p_new_name where ch = p_ch; end if;
end $$;

create or replace function pr_admin_questions(p_token text, p_ch text) returns jsonb language plpgsql security definer set search_path=public as $$
begin perform _require_admin(p_token);
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'q', q.q, 'opts', q.opts, 'ans', q.ans, 'expl', q.expl, 'img', q.img,
     'tries', (select coalesce(sum(n),0) from pr_progress p where p.qid = q.id),
     'wrong', (select coalesce(sum(n - ok),0) from pr_progress p where p.qid = q.id)) order by q.id)
    from pr_questions q where q.ch = p_ch), '[]'::jsonb);
end $$;

-- প্রশ্ন যোগ: p_qs = [{id?, q, opts[], ans, expl, img}] — id থাকলে বদলায়, না থাকলে নতুন
create or replace function pr_admin_add(p_token text, p_ch text, p_qs jsonb) returns jsonb language plpgsql security definer set search_path=public as $$
declare x jsonb; a int := 0; e int := 0; begin perform _require_admin(p_token);
  insert into pr_chapters(ch) values(p_ch) on conflict do nothing;
  for x in select * from jsonb_array_elements(p_qs) loop
    if (x->>'id') is not null then
      update pr_questions set q = x->>'q', opts = x->'opts', ans = (x->>'ans')::int, expl = nullif(x->>'expl',''), img = coalesce(nullif(x->>'img',''), img) where id = (x->>'id')::bigint and ch = p_ch;
      e := e + 1;
    else
      insert into pr_questions(ch, q, opts, ans, expl, img) values(p_ch, x->>'q', x->'opts', (x->>'ans')::int, nullif(x->>'expl',''), nullif(x->>'img',''));
      a := a + 1;
    end if;
  end loop;
  return jsonb_build_object('added', a, 'edited', e, 'total', (select count(*) from pr_questions where ch = p_ch));
end $$;

create or replace function pr_admin_delete(p_token text, p_ids bigint[]) returns void language plpgsql security definer set search_path=public as $$
begin perform _require_admin(p_token); delete from pr_questions where id = any(p_ids); end $$;

create or replace function pr_admin_delete_chapter(p_token text, p_ch text) returns void language plpgsql security definer set search_path=public as $$
begin perform _require_admin(p_token); delete from pr_chapters where ch = p_ch; end $$;

grant execute on function pr_list(text), pr_next(text,text,bigint[]), pr_answer(text,bigint,int), pr_reset(text,text),
  pr_admin_list(text), pr_admin_chapter(text,text,boolean,boolean,text), pr_admin_questions(text,text), pr_admin_add(text,text,jsonb),
  pr_admin_delete(text,bigint[]), pr_admin_delete_chapter(text,text) to anon, authenticated;
revoke execute on function _pr_ok(text,text) from public, anon, authenticated;
