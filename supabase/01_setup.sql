-- =====================================================================
--  Asset checking — ติดตั้งฐานข้อมูลบน Supabase
--  วางทั้งไฟล์ใน SQL Editor แล้วกด Run (รันซ้ำได้ ข้อมูลเดิมไม่หาย)
--  ตารางทั้งหมดอยู่ใน schema "asset_checking" แยกจากตารางอื่นในโปรเจค
--  แอปเข้าถึงข้อมูลได้ผ่านฟังก์ชัน ac_* เท่านั้น ต้องมี PIN หรือ sync key
-- =====================================================================
begin;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists asset_checking;
revoke all on schema asset_checking from public, anon, authenticated;

create sequence if not exists asset_checking.rev_seq;

create table if not exists asset_checking.assets (
  key         text primary key,               -- upper(trim(code)) ใช้จับคู่
  code        text not null,                  -- รหัสครุภัณฑ์ (คอลัมน์ B)
  sort_no     integer not null default 0,
  name        text not null default '',
  note        text not null default '',
  orig_loc    text not null default '',
  place_loc   text not null default '',
  work_type   text not null default '',
  src_floor   text not null default '',
  src_dept    text not null default '',
  status      text not null default '',       -- AJ
  floor       text not null default '',       -- AK
  dept        text not null default '',       -- AL
  room        text not null default '',       -- AM
  checked_by  text not null default '',
  checked_at  timestamptz,
  app_checked boolean not null default false, -- เคยบันทึกจากแอปนี้แล้ว
  rev         bigint not null default 0,      -- เลขรุ่น ใช้ดึงเฉพาะส่วนที่เปลี่ยน
  updated_at  timestamptz not null default now()
);
create index if not exists assets_rev_idx on asset_checking.assets (rev);

create table if not exists asset_checking.check_log (   -- ประวัติการตรวจทุกครั้ง
  id         bigint generated always as identity primary key,
  key        text not null,
  status     text not null, floor text not null, dept text not null, room text not null,
  checked_by text not null,
  checked_at timestamptz not null,
  saved_at   timestamptz not null default now(),
  applied    boolean not null                 -- false = มีผลที่ใหม่กว่าอยู่แล้ว จึงไม่ทับ
);
create index if not exists check_log_key_idx on asset_checking.check_log (key, id);

create table if not exists asset_checking.config (name text primary key, value text not null);
create table if not exists asset_checking.sessions (
  token_hash text primary key, checker text not null,
  created_at timestamptz not null default now(), expires_at timestamptz not null
);
create table if not exists asset_checking.login_fails (
  id bigint generated always as identity primary key, ip text not null, at timestamptz not null default now()
);
create index if not exists login_fails_at_idx on asset_checking.login_fails (at);

alter table asset_checking.assets      enable row level security;
alter table asset_checking.check_log   enable row level security;
alter table asset_checking.config      enable row level security;
alter table asset_checking.sessions    enable row level security;
alter table asset_checking.login_fails enable row level security;
revoke all on all tables in schema asset_checking from public, anon, authenticated;

-- ---------- ภายใน ----------
create or replace function asset_checking.sha(p text) returns text
language sql immutable set search_path = '' as
$$ select encode(extensions.digest(coalesce(p, ''), 'sha256'), 'hex') $$;

create or replace function asset_checking.bump_rev() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.rev := nextval('asset_checking.rev_seq');
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists assets_bump_rev on asset_checking.assets;
create trigger assets_bump_rev before insert or update on asset_checking.assets
  for each row execute function asset_checking.bump_rev();

-- ให้เขียนทีละคน เลขรุ่นจึงเรียงตามลำดับที่บันทึกจริง และการดึงส่วนต่างไม่ตกหล่น
create or replace function asset_checking.write_lock() returns void
language sql set search_path = '' as $$ select pg_advisory_xact_lock(727001) $$;

create or replace function asset_checking.checker_of(p_token text) returns text
language sql stable set search_path = '' as $$
  select s.checker from asset_checking.sessions s
  where s.token_hash = asset_checking.sha(p_token) and s.expires_at > now()
$$;

create or replace function asset_checking.sync_ok(p_key text) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from asset_checking.config
                 where name = 'sync_key_hash' and value = asset_checking.sha(p_key))
$$;

-- ---------- ผู้ดูแล (เรียกจาก SQL Editor เท่านั้น) ----------
create or replace function asset_checking.set_pin(p_pin text) returns text
language plpgsql set search_path = '' as $$
begin
  if length(coalesce(p_pin, '')) < 6 then raise exception 'PIN ต้องยาวอย่างน้อย 6 ตัว'; end if;
  insert into asset_checking.config values ('pin_hash', extensions.crypt(p_pin, extensions.gen_salt('bf', 8)))
  on conflict (name) do update set value = excluded.value;
  delete from asset_checking.sessions;
  delete from asset_checking.login_fails;
  return 'ตั้ง PIN แล้ว ทุกเครื่องต้องเข้าใช้ใหม่ด้วย PIN นี้';
end $$;

create or replace function asset_checking.new_sync_key() returns text
language plpgsql set search_path = '' as $$
declare k text := encode(extensions.gen_random_bytes(24), 'hex');
begin
  insert into asset_checking.config values ('sync_key_hash', asset_checking.sha(k))
  on conflict (name) do update set value = excluded.value;
  return k;
end $$;

-- ---------- ฟังก์ชันสำหรับแอป ----------
create or replace function public.ac_login(p_pin text, p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_ip text := coalesce(h->>'cf-connecting-ip', h->>'x-forwarded-for', '-');
  v_name text := left(btrim(coalesce(p_name, '')), 60);
  v_hash text; t text;
begin
  if length(v_name) < 2 then return jsonb_build_object('ok', false, 'error', 'name'); end if;
  delete from asset_checking.login_fails where at < now() - interval '10 minutes';
  if (select count(*) from asset_checking.login_fails where ip = v_ip) >= 20
     or (select count(*) from asset_checking.login_fails) >= 200 then
    return jsonb_build_object('ok', false, 'error', 'locked');
  end if;
  select value into v_hash from asset_checking.config where name = 'pin_hash';
  if v_hash is null then return jsonb_build_object('ok', false, 'error', 'pin_not_set'); end if;
  if extensions.crypt(left(coalesce(p_pin, ''), 72), v_hash) <> v_hash then
    insert into asset_checking.login_fails (ip) values (v_ip);
    return jsonb_build_object('ok', false, 'error', 'pin');
  end if;
  delete from asset_checking.login_fails where ip = v_ip;
  delete from asset_checking.sessions where expires_at < now();
  t := encode(extensions.gen_random_bytes(24), 'hex');
  insert into asset_checking.sessions (token_hash, checker, expires_at)
  values (asset_checking.sha(t), v_name, now() + interval '30 days');
  return jsonb_build_object('ok', true, 'token', t, 'name', v_name);
end $$;

create or replace function public.ac_logout(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  delete from asset_checking.sessions where token_hash = asset_checking.sha(p_token);
  return jsonb_build_object('ok', true);
end $$;

-- ดึงเฉพาะแถวที่เปลี่ยนหลังเลขรุ่น p_after
create or replace function public.ac_pull(p_token text, p_after bigint default 0, p_limit integer default 4000) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r jsonb; n integer; v_last bigint; v_max bigint; lim integer := least(greatest(coalesce(p_limit, 4000), 1), 5000);
begin
  if asset_checking.checker_of(p_token) is null then return jsonb_build_object('ok', false, 'error', 'auth'); end if;
  select coalesce(max(rev), 0) into v_max from asset_checking.assets;
  select coalesce(jsonb_agg(jsonb_build_array(code, sort_no, name, note, orig_loc, place_loc, work_type, src_floor, src_dept,
           status, floor, dept, room, checked_by, checked_at) order by rev), '[]'::jsonb), count(*), max(rev)
    into r, n, v_last
  from (select * from asset_checking.assets where rev > coalesce(p_after, 0) order by rev limit lim) x;
  return jsonb_build_object('ok', true, 'rows', r, 'last', coalesce(v_last, p_after, 0), 'max', v_max, 'more', n = lim);
end $$;

create or replace function public.ac_save(p_token text, p_updates jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_by text := asset_checking.checker_of(p_token);
  u jsonb; a asset_checking.assets; k text; v_at timestamptz; res jsonb := '[]';
  s text; f text; d text; m text; e text; w text;
begin
  if v_by is null then return jsonb_build_object('ok', false, 'error', 'auth'); end if;
  if jsonb_typeof(p_updates) is distinct from 'array' or jsonb_array_length(p_updates) > 200 then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  perform asset_checking.write_lock();
  for u in select value from jsonb_array_elements(p_updates) loop
    k := upper(btrim(coalesce(u->>'code', '')));
    e := null;
    s := coalesce(u->>'status', '');
    f := left(btrim(coalesce(u->>'floor', '')), 200);
    d := left(btrim(coalesce(u->>'dept', '')), 200);
    m := left(btrim(coalesce(u->>'room', '')), 200);
    w := coalesce(nullif(left(btrim(coalesce(u->>'by', '')), 60), ''), v_by);  -- ผู้ตรวจ ณ ตอนกดบันทึก
    begin v_at := least((u->>'at')::timestamptz, now()); exception when others then v_at := null; end;
    v_at := coalesce(v_at, now());
    select * into a from asset_checking.assets where key = k;
    if not found then e := 'not_found';
    elsif s not in ('ติดแล้ว พื้นผิวปกติ', 'ติดแล้ว พิ้นผิวโลหะ', 'ไม่พบ') then e := 'bad_status';
    elsif a.checked_at = v_at and (a.status, a.floor, a.dept, a.room) = (s, f, d, m) then null;  -- ส่งซ้ำ
    else
      insert into asset_checking.check_log (key, status, floor, dept, room, checked_by, checked_at, applied)
      values (k, s, f, d, m, w, v_at, a.checked_at is null or v_at >= a.checked_at);
      if a.checked_at is null or v_at >= a.checked_at then
        update asset_checking.assets set status = s, floor = f, dept = d, room = m,
               checked_by = w, checked_at = v_at, app_checked = true where key = k;
      else e := 'stale';
      end if;
    end if;
    res := res || jsonb_build_object('code', u->>'code', 'error', e);
  end loop;
  return jsonb_build_object('ok', true, 'results', res);
end $$;

-- ---------- ฟังก์ชันสำหรับ Google Sheet (Apps Script) ----------
-- แถว: [code, ลำดับ, name, note, orig_loc, place_loc, work_type, src_floor, src_dept, status, floor, dept, room]
create or replace function public.ac_sheet_import(p_key text, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  if not asset_checking.sync_ok(p_key) then return jsonb_build_object('ok', false, 'error', 'auth'); end if;
  perform asset_checking.write_lock();
  insert into asset_checking.assets as t
    (key, code, sort_no, name, note, orig_loc, place_loc, work_type, src_floor, src_dept, status, floor, dept, room)
  select distinct on (upper(btrim(r->>0))) upper(btrim(r->>0)), btrim(r->>0), coalesce((r->>1)::integer, 0),
    coalesce(r->>2,''), coalesce(r->>3,''), coalesce(r->>4,''), coalesce(r->>5,''), coalesce(r->>6,''), coalesce(r->>7,''),
    coalesce(r->>8,''), coalesce(r->>9,''), coalesce(r->>10,''), coalesce(r->>11,''), coalesce(r->>12,'')
  from jsonb_array_elements(p_rows) with ordinality as x(r, o)
  where btrim(coalesce(r->>0, '')) <> '' order by upper(btrim(r->>0)), o
  on conflict (key) do update set
    name = excluded.name, note = excluded.note, orig_loc = excluded.orig_loc, place_loc = excluded.place_loc,
    work_type = excluded.work_type, src_floor = excluded.src_floor, src_dept = excluded.src_dept,
    -- ผลที่บันทึกจากแอปแล้วจะไม่ถูกค่าจาก Sheet ทับ
    status = case when t.app_checked then t.status else excluded.status end,
    floor  = case when t.app_checked then t.floor  else excluded.floor  end,
    dept   = case when t.app_checked then t.dept   else excluded.dept   end,
    room   = case when t.app_checked then t.room   else excluded.room   end
  where (t.name, t.note, t.orig_loc, t.place_loc, t.work_type, t.src_floor, t.src_dept)
        is distinct from (excluded.name, excluded.note, excluded.orig_loc, excluded.place_loc, excluded.work_type, excluded.src_floor, excluded.src_dept)
     or (not t.app_checked and (t.status, t.floor, t.dept, t.room) is distinct from (excluded.status, excluded.floor, excluded.dept, excluded.room));
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'changed', n, 'total', (select count(*) from asset_checking.assets));
end $$;

-- ผลตรวจจากแอปที่เปลี่ยนหลังเลขรุ่น p_after เพื่อเขียนลง AJ:AM
create or replace function public.ac_sheet_changes(p_key text, p_after bigint default 0, p_limit integer default 200) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r jsonb; n integer; v_last bigint; lim integer := least(greatest(coalesce(p_limit, 200), 1), 1000);
begin
  if not asset_checking.sync_ok(p_key) then return jsonb_build_object('ok', false, 'error', 'auth'); end if;
  select coalesce(jsonb_agg(jsonb_build_array(code, status, floor, dept, room) order by rev), '[]'::jsonb), count(*), max(rev)
    into r, n, v_last
  from (select * from asset_checking.assets where app_checked and rev > coalesce(p_after, 0) order by rev limit lim) x;
  return jsonb_build_object('ok', true, 'rows', r, 'last', coalesce(v_last, p_after, 0), 'more', n = lim);
end $$;

revoke all on all functions in schema asset_checking from public, anon, authenticated;
revoke all on function public.ac_login(text, text), public.ac_logout(text), public.ac_pull(text, bigint, integer),
  public.ac_save(text, jsonb), public.ac_sheet_import(text, jsonb), public.ac_sheet_changes(text, bigint, integer) from public;
grant execute on function public.ac_login(text, text), public.ac_logout(text), public.ac_pull(text, bigint, integer),
  public.ac_save(text, jsonb), public.ac_sheet_import(text, jsonb), public.ac_sheet_changes(text, bigint, integer) to anon, authenticated;

commit;
notify pgrst, 'reload schema';
select 'ติดตั้งฐานข้อมูล Asset checking เรียบร้อย ไปต่อที่ไฟล์ 02_pin_and_key.sql' as result;
