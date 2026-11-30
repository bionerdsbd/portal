-- BIO NERDS — প্রোগ্রাম: হাজিরার অংশ (Supabase → SQL Editor → New → পেস্ট → Run)
-- একই দিনে নিয়মিত ব্যাচ আর রিভিশন প্রোগ্রামের আলাদা হাজিরা রাখার জন্য। আবার চালালেও সমস্যা নেই।
do $$ begin
  if exists(select 1 from pg_constraint where conname = 'attendance_pkey'
            and pg_get_constraintdef(oid) = 'PRIMARY KEY (roll, att_date)') then
    update attendance a set batch = s.batch from students s where s.roll = a.roll and a.batch is null;
    alter table attendance alter column batch set not null;
    alter table attendance drop constraint attendance_pkey;
    alter table attendance add primary key (roll, att_date, batch);
  end if;
end $$;

create or replace function admin_att_delete(p_token text, p_batch text, p_date date)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform _require_admin(p_token);
  delete from attendance where att_date = p_date and batch = p_batch;
end $$;

create or replace function prog_admin_remove(p_token uuid, p_prog bigint, p_roll text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_admin(p_token);
  if exists(select 1 from payments where prog_id = p_prog and roll = p_roll) then
    raise exception 'এর নামে টাকা জমা আছে — মুছতে হলে আগে রসিদগুলো মুছো, নয়তো “বাতিল” করো'; end if;
  delete from prog_enroll where prog_id = p_prog and roll = p_roll;
  perform _prog_sync_bonus(p_prog, p_roll);
end $$;

create or replace function prog_admin_delete(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_admin(p_token);
  if exists(select 1 from prog_enroll where prog_id = p_id) then
    raise exception 'এই প্রোগ্রামে ভর্তি আছে — মোছা যাবে না, “ভর্তি বন্ধ” আর “লুকাও” করে রাখো'; end if;
  delete from programs where id = p_id;
end $$;

revoke all on function _prog_pay_insert(bigint, text, numeric, text, date, text) from public, anon, authenticated;
revoke all on function _prog_sync_bonus(bigint, text) from public, anon, authenticated;
