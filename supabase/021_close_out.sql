-- Owner-only money + close out for chosen people.
--   * close_out_people: people the owner ticked "Can do close out" for (Settings & team > Team).
--     They get the Cash page (server closeouts and drawer counts) for the last few days, nothing else.
--   * Cash page: owners see everything (45-day history, server report, deleting). Managers no longer
--     get cash automatically; the owner ticks them like anyone else.
--   * owner_private: the Owner view's bills and payroll, readable only by owners.
-- Needs 013_cash.sql (already run). Run once: Supabase > SQL Editor > New query > paste > Run. Safe to run again.
do $$ begin
  if to_regclass('public.cash_counts') is null then raise exception 'Run supabase/013_cash.sql first, then this file.'; end if;
end $$;

create table if not exists close_out_people (
  account_id uuid not null references accounts(id) on delete cascade,
  user_id    uuid not null,
  added_by   uuid,
  added_at   timestamptz not null default now(),
  primary key (account_id, user_id)
);
create table if not exists owner_private (
  account_id uuid primary key references accounts(id) on delete cascade,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table close_out_people enable row level security;
alter table owner_private enable row level security;   -- no policies: functions only

-- Owners, plus anyone the owner ticked.
create or replace function _can_close_out(p_account uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (
    select 1 from account_members m
    where m.account_id = p_account and m.user_id = auth.uid()
      and (m.role = 'owner' or exists (select 1 from close_out_people c where c.account_id = p_account and c.user_id = m.user_id)));
$$;
-- Raises unless the caller can close out; returns true for owners.
create or replace function _close_out_guard(p_account uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not signed in' using errcode = '28000'; end if;
  if not _can_close_out(p_account) then raise exception 'Ask the owner to turn on close out for you.' using errcode = '42501'; end if;
  return _role_in(p_account) = 'owner';
end $$;
revoke all on function _can_close_out(uuid), _close_out_guard(uuid) from public, anon, authenticated;

create or replace function close_out_can(p_account uuid) returns boolean
language sql stable security definer set search_path = public as $$ select _can_close_out(p_account); $$;

-- ---------- Cash page (replaces the owner/manager checks from 013_cash.sql) ----------
create or replace function cash_closeouts_list(p_account uuid, p_from date, p_to date) returns setof cash_closeouts
language plpgsql stable security definer set search_path = public as $$
declare own boolean; f date;
begin
  own := _close_out_guard(p_account);
  f := case when own then p_from else greatest(p_from, current_date - 3) end;
  return query select * from cash_closeouts c where c.account_id = p_account and c.day between f and least(p_to, f + 120) order by c.day desc, c.person;
end $$;

create or replace function cash_closeout_recheck(p_account uuid, p_id uuid, p_clover_id text, p_clover jsonb, p_result jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
declare own boolean;
begin
  own := _close_out_guard(p_account);
  update cash_closeouts set clover_id = coalesce(left(p_clover_id, 40), clover_id), clover = p_clover, result = p_result, updated_at = now()
    where id = p_id and account_id = p_account and (own or day >= current_date - 3);
  return found;
end $$;

create or replace function cash_closeout_delete(p_account uuid, p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  delete from cash_closeouts where id = p_id and account_id = p_account;
  return found;
end $$;

create or replace function cash_counts_list(p_account uuid, p_from date, p_to date) returns setof cash_counts
language plpgsql stable security definer set search_path = public as $$
declare own boolean; f date;
begin
  own := _close_out_guard(p_account);
  f := case when own then p_from else greatest(p_from, current_date - 3) end;
  return query select * from cash_counts c where c.account_id = p_account and c.day between f and least(p_to, f + 120) order by c.day desc, c.updated_at desc;
end $$;

create or replace function cash_count_save(p_account uuid, p_id uuid, p_day date, p_shift text, p_counted_by text, p_data jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid; own boolean;
begin
  own := _close_out_guard(p_account);
  if p_day is null or pg_column_size(p_data) > 200000 then raise exception 'That count is not valid' using errcode = '22023'; end if;
  if not own and p_day < current_date - 3 then raise exception 'Only the owner can change older counts.' using errcode = '42501'; end if;
  if p_id is not null then
    update cash_counts set day = p_day, shift = left(coalesce(nullif(trim(p_shift), ''), 'Close'), 20), counted_by = left(nullif(trim(p_counted_by), ''), 40), data = coalesce(p_data, '{}'::jsonb), updated_at = now()
      where id = p_id and account_id = p_account and (own or day >= current_date - 3) returning id into rid;
  end if;
  if rid is null then
    insert into cash_counts (account_id, day, shift, counted_by, data) values (p_account, p_day, left(coalesce(nullif(trim(p_shift), ''), 'Close'), 20), left(nullif(trim(p_counted_by), ''), 40), coalesce(p_data, '{}'::jsonb))
      returning id into rid;
  end if;
  return rid;
end $$;

create or replace function cash_count_delete(p_account uuid, p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  delete from cash_counts where id = p_id and account_id = p_account;
  return found;
end $$;

-- ---------- Who can close out (owners only) ----------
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

-- ---------- Owner view bills and payroll (owners only) ----------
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

-- Someone removed from the kitchen loses close out too.
create or replace function _close_out_member_gone() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from close_out_people where account_id = old.account_id and user_id = old.user_id;
  return old;
end $$;
drop trigger if exists close_out_member_gone on account_members;
create trigger close_out_member_gone after delete on account_members for each row execute function _close_out_member_gone();

revoke all on function close_out_can(uuid), close_out_people_list(uuid), close_out_people_set(uuid, uuid, boolean),
  owner_private_get(uuid), owner_private_set(uuid, jsonb),
  cash_closeouts_list(uuid, date, date), cash_closeout_recheck(uuid, uuid, text, jsonb, jsonb), cash_closeout_delete(uuid, uuid),
  cash_counts_list(uuid, date, date), cash_count_save(uuid, uuid, date, text, text, jsonb), cash_count_delete(uuid, uuid) from public, anon;
grant execute on function close_out_can(uuid), close_out_people_list(uuid), close_out_people_set(uuid, uuid, boolean),
  owner_private_get(uuid), owner_private_set(uuid, jsonb),
  cash_closeouts_list(uuid, date, date), cash_closeout_recheck(uuid, uuid, text, jsonb, jsonb), cash_closeout_delete(uuid, uuid),
  cash_counts_list(uuid, date, date), cash_count_save(uuid, uuid, date, text, text, jsonb), cash_count_delete(uuid, uuid) to authenticated;
