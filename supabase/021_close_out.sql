-- Close out + owner-only money.
--   * close_outs: one end-of-night close out per kitchen per day (drawer count, Clover totals, over/short).
--   * close_out_people: people the owner has allowed to do close out (without any other new powers).
--   * owner_private: the Owner view's bills and payroll, readable only by owners.
-- Run once: Supabase > SQL Editor > New query > paste > Run. Safe to run again.
do $$ begin
  if to_regclass('public.account_members') is null then raise exception 'Run supabase/setup.sql first, then this file.'; end if;
end $$;

create table if not exists close_out_people (
  account_id uuid not null references accounts(id) on delete cascade,
  user_id    uuid not null,
  added_by   uuid,
  added_at   timestamptz not null default now(),
  primary key (account_id, user_id)
);
create table if not exists close_outs (
  id             uuid primary key default gen_random_uuid(),
  account_id     uuid not null references accounts(id) on delete cascade,
  day            date not null,
  data           jsonb not null,
  submitted_by   uuid not null,
  submitted_email text,
  submitted_at   timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  edits          integer not null default 0,
  unique (account_id, day)
);
create table if not exists owner_private (
  account_id uuid primary key references accounts(id) on delete cascade,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table close_out_people enable row level security;
alter table close_outs enable row level security;
alter table owner_private enable row level security;
-- No table policies: everything goes through the functions below.

-- Owners, plus anyone the owner switched on.
create or replace function _can_close_out(p_account uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (
    select 1 from account_members m
    where m.account_id = p_account and m.user_id = auth.uid()
      and (m.role = 'owner' or exists (select 1 from close_out_people c where c.account_id = p_account and c.user_id = m.user_id)));
$$;
revoke all on function _can_close_out(uuid) from public, anon, authenticated;

create or replace function close_out_can(p_account uuid) returns boolean
language sql stable security definer set search_path = public as $$ select _can_close_out(p_account); $$;

-- Save tonight's close out. Non-owners can only do the last few days and can't overwrite someone else's.
create or replace function close_out_save(p_account uuid, p_day date, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r text; ex close_outs; who text; v_id uuid;
begin
  if auth.uid() is null then raise exception 'Not signed in' using errcode = '28000'; end if;
  if not _can_close_out(p_account) then raise exception 'You can''t do close out for this kitchen. Ask the owner to turn it on for you.' using errcode = '42501'; end if;
  r := _role_in(p_account);
  if p_day is null or p_day > current_date + 1 or (r <> 'owner' and p_day < current_date - 2) then
    raise exception 'Pick tonight or last night.' using errcode = '22023';
  end if;
  if p_data is null or jsonb_typeof(p_data) <> 'object' or length(p_data::text) > 20000 then raise exception 'That close out is too big to save.' using errcode = '22023'; end if;
  select * into ex from close_outs where account_id = p_account and day = p_day;
  if ex.id is not null and r <> 'owner' and ex.submitted_by <> auth.uid() then
    raise exception 'Someone else already closed out that night. Ask the owner to fix it.' using errcode = '42501';
  end if;
  select email into who from account_members where account_id = p_account and user_id = auth.uid();
  insert into close_outs (account_id, day, data, submitted_by, submitted_email)
  values (p_account, p_day, p_data, auth.uid(), who)
  on conflict (account_id, day) do update
    set data = excluded.data, submitted_by = excluded.submitted_by, submitted_email = excluded.submitted_email,
        updated_at = now(), edits = close_outs.edits + 1
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

-- A closer sees only their own recent close outs (to fix a typo), never the history.
create or replace function close_out_mine(p_account uuid) returns table (day date, data jsonb, submitted_at timestamptz, updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not _can_close_out(p_account) then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query select c.day, c.data, c.submitted_at, c.updated_at from close_outs c
    where c.account_id = p_account and c.submitted_by = auth.uid() and c.day >= current_date - 3 order by c.day desc;
end $$;

-- Owners only: the history.
create or replace function close_outs_list(p_account uuid, p_from date, p_to date)
returns table (id uuid, day date, data jsonb, submitted_email text, submitted_at timestamptz, updated_at timestamptz, edits integer)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  return query select c.id, c.day, c.data, c.submitted_email, c.submitted_at, c.updated_at, c.edits from close_outs c
    where c.account_id = p_account and c.day between coalesce(p_from, current_date - 60) and coalesce(p_to, current_date + 1)
    order by c.day desc limit 400;
end $$;
create or replace function close_out_delete(p_account uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  delete from close_outs where account_id = p_account and id = p_id;
end $$;

-- Owners only: who can do close out.
create or replace function close_out_people_list(p_account uuid) returns table (user_id uuid)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  return query select c.user_id from close_out_people c where c.account_id = p_account;
end $$;
create or replace function close_out_people_set(p_account uuid, p_user uuid, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  if not exists (select 1 from account_members where account_id = p_account and user_id = p_user) then
    raise exception 'They''re not on this kitchen''s team' using errcode = '22023';
  end if;
  if p_on then
    insert into close_out_people (account_id, user_id, added_by) values (p_account, p_user, auth.uid()) on conflict do nothing;
  else
    delete from close_out_people where account_id = p_account and user_id = p_user;
  end if;
end $$;

-- Owners only: the Owner view's bills and payroll.
create or replace function owner_private_get(p_account uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  return coalesce((select data from owner_private where account_id = p_account), '{}'::jsonb);
end $$;
create or replace function owner_private_set(p_account uuid, p_data jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  if p_data is null or jsonb_typeof(p_data) <> 'object' or length(p_data::text) > 200000 then raise exception 'Too much to save' using errcode = '22023'; end if;
  insert into owner_private (account_id, data) values (p_account, p_data)
  on conflict (account_id) do update set data = excluded.data, updated_at = now();
end $$;

-- Remove someone from the kitchen -> they lose close out too.
create or replace function _close_out_member_gone() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from close_out_people where account_id = old.account_id and user_id = old.user_id;
  return old;
end $$;
drop trigger if exists close_out_member_gone on account_members;
create trigger close_out_member_gone after delete on account_members for each row execute function _close_out_member_gone();

revoke all on function close_out_can(uuid), close_out_save(uuid, date, jsonb), close_out_mine(uuid), close_outs_list(uuid, date, date),
  close_out_delete(uuid, uuid), close_out_people_list(uuid), close_out_people_set(uuid, uuid, boolean),
  owner_private_get(uuid), owner_private_set(uuid, jsonb) from public, anon;
grant execute on function close_out_can(uuid), close_out_save(uuid, date, jsonb), close_out_mine(uuid), close_outs_list(uuid, date, date),
  close_out_delete(uuid, uuid), close_out_people_list(uuid), close_out_people_set(uuid, uuid, boolean),
  owner_private_get(uuid), owner_private_set(uuid, jsonb) to authenticated;
