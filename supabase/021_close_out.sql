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

-- ---------- Invites: owners can invite an owner, and say "with close out" up front ----------
alter table invites add column if not exists close_out boolean not null default false;
alter table invites drop constraint if exists invites_role_check;
alter table invites add constraint invites_role_check check (role in ('owner', 'manager', 'member', 'staff'));

create or replace function invite_member2(p_account uuid, p_email text, p_role text, p_close_out boolean) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid; e text := lower(trim(p_email)); r text;
begin
  r := _require_member(p_account, array['owner','manager']);
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email address doesn''t look right' using errcode = '22023'; end if;
  if p_role not in ('owner', 'manager', 'staff') then raise exception 'Pick owner, manager or staff' using errcode = '22023'; end if;
  if r <> 'owner' and (p_role = 'owner' or coalesce(p_close_out, false)) then raise exception 'Only an owner can invite an owner or give close out.' using errcode = '42501'; end if;
  if exists (select 1 from account_members where account_id = p_account and lower(email) = e) then raise exception 'They''re already on the team' using errcode = '23505'; end if;
  insert into invites (account_id, email, role, invited_by, close_out) values (p_account, e, p_role, auth.uid(), coalesce(p_close_out, false) and p_role <> 'owner')
  on conflict (account_id, lower(email)) where accepted_at is null do update set role = excluded.role, close_out = excluded.close_out
  returning id into v_id;
  return v_id;
end $$;

-- Pending invites that come with close out (for the team list).
create or replace function close_out_invites(p_account uuid) returns table (invite_id uuid)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  return query select i.id from invites i where i.account_id = p_account and i.accepted_at is null and i.close_out;
end $$;

-- When someone joins from an invite that came with close out, turn it on for them.
create or replace function _close_out_from_invite() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from invites i where i.account_id = new.account_id and lower(i.email) = lower(new.email) and i.accepted_at is null and i.close_out) then
    insert into close_out_people (account_id, user_id) values (new.account_id, new.user_id) on conflict do nothing;
  end if;
  return new;
end $$;
drop trigger if exists close_out_from_invite on account_members;
create trigger close_out_from_invite after insert on account_members for each row execute function _close_out_from_invite();

revoke all on function invite_member2(uuid, text, text, boolean), close_out_invites(uuid) from public, anon;
grant execute on function invite_member2(uuid, text, text, boolean), close_out_invites(uuid) to authenticated;

-- ---------- Staff phone app: close the night (closing checklist + drawer count) ----------
-- Owners pick phone-app people (Settings & team > Staff) who can count the drawer from their phone.
create table if not exists close_out_staff (
  account_id uuid not null references accounts(id) on delete cascade,
  staff_key  text not null,          -- same key as staff_pins / the staff app link
  added_by   uuid,
  added_at   timestamptz not null default now(),
  primary key (account_id, staff_key)
);
alter table close_out_staff enable row level security;   -- no policies: functions only

create or replace function close_out_staff_list(p_account uuid) returns table (staff_key text)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  return query select c.staff_key from close_out_staff c where c.account_id = p_account;
end $$;
create or replace function close_out_staff_set(p_account uuid, p_staff_key text, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner']);
  if coalesce(trim(p_staff_key), '') = '' then raise exception 'Missing person' using errcode = '22023'; end if;
  if p_on then insert into close_out_staff (account_id, staff_key, added_by) values (p_account, left(p_staff_key, 80), auth.uid()) on conflict do nothing;
  else delete from close_out_staff where account_id = p_account and staff_key = p_staff_key; end if;
end $$;

-- Server only (Netlify function cash-night, secret key): who is this phone, and may they close the night?
create or replace function cash_night_who(p_device text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d staff_devices; p staff_pins; st jsonb; cash jsonb;
begin
  select * into d from staff_devices where token = p_device and length(p_device) >= 40;
  if d.token is null then return jsonb_build_object('ok', false, 'reason', 'device'); end if;
  if d.locked_until is not null and d.locked_until > now() then return jsonb_build_object('ok', false, 'reason', 'device'); end if;
  select * into p from staff_pins where account_id = d.account_id and staff_key = d.staff_key;
  if p.pin_hash is null then return jsonb_build_object('ok', false, 'reason', 'device'); end if;
  if not exists (select 1 from close_out_staff c where c.account_id = d.account_id and c.staff_key = d.staff_key) then
    return jsonb_build_object('ok', false, 'reason', 'off');
  end if;
  select s.state into st from app_state s where s.account_id = d.account_id;
  cash := st -> 'restaurants' -> (st ->> 'current') -> 'cash';
  return jsonb_build_object('ok', true, 'account', d.account_id, 'key', d.staff_key, 'name', p.name,
    'till', coalesce((cash ->> 'till')::numeric, 200), 'drawerOk', coalesce((cash ->> 'drawerOk')::numeric, 5));
end $$;
create or replace function cash_night_closeouts(p_account uuid, p_day date) returns table (person text, clover_id text, card_tips numeric, result jsonb)
language sql stable security definer set search_path = public as $$
  select c.person, c.clover_id, c.card_tips, c.result from cash_closeouts c where c.account_id = p_account and c.day = p_day order by c.person;
$$;
create or replace function cash_night_today(p_account uuid, p_day date) returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(x) from (select c.counted_by, c.updated_at, c.data -> 'result' as result from cash_counts c
    where c.account_id = p_account and c.day = p_day and c.data ->> 'from' = 'phone' order by c.updated_at desc limit 1) x;
$$;
create or replace function cash_night_save(p_device text, p_day date, p_data jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare w jsonb; rid uuid;
begin
  w := cash_night_who(p_device);
  if not (w ->> 'ok')::boolean then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_day is null or p_day < current_date - 2 or p_day > current_date + 1 or pg_column_size(p_data) > 100000 then raise exception 'That count is not valid' using errcode = '22023'; end if;
  -- One phone count per night: a recount replaces it.
  update cash_counts set data = p_data, counted_by = left(w ->> 'name', 40), updated_at = now()
    where account_id = (w ->> 'account')::uuid and day = p_day and data ->> 'from' = 'phone' returning id into rid;
  if rid is null then
    insert into cash_counts (account_id, day, shift, counted_by, data) values ((w ->> 'account')::uuid, p_day, 'Close', left(w ->> 'name', 40), p_data) returning id into rid;
  end if;
  return rid;
end $$;

revoke all on function close_out_staff_list(uuid), close_out_staff_set(uuid, text, boolean),
  cash_night_who(text), cash_night_closeouts(uuid, date), cash_night_today(uuid, date), cash_night_save(text, date, jsonb) from public, anon, authenticated;
grant execute on function close_out_staff_list(uuid), close_out_staff_set(uuid, text, boolean) to authenticated;
grant execute on function cash_night_who(text), cash_night_closeouts(uuid, date), cash_night_today(uuid, date), cash_night_save(text, date, jsonb) to service_role;
