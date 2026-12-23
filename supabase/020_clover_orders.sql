-- Clover sales, synced every night, for recommended orders.
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run. Safe to run again.
--
-- The Clover API token is kept in its own table that nobody can read from the app, not even owners:
-- only the server job (with the project's secret key, kept in Netlify) reads it to pull sales.

do $$ begin
  if to_regclass('public.accounts') is null then
    raise exception 'Run this in the Supabase project your app uses (the one with your kitchens). It has no "accounts" table.';
  end if;
end $$;

create table if not exists clover_links (
  account_id  uuid primary key references accounts(id) on delete cascade,
  merchant_id text not null,
  token       text not null,
  linked_at   timestamptz not null default now(),
  linked_by   uuid default auth.uid(),
  last_sync   timestamptz,
  last_error  text
);
alter table clover_links enable row level security;

create table if not exists sales_days (
  account_id uuid not null references accounts(id) on delete cascade,
  day        date not null,
  lines      jsonb not null default '[]'::jsonb,   -- [{ name, qty, amount }] per register item
  total      numeric not null default 0,
  orders     integer not null default 0,
  source     text not null default 'clover',
  synced_at  timestamptz not null default now(),
  primary key (account_id, day)
);
alter table sales_days enable row level security;

-- Owners and managers: connect, check, disconnect.
create or replace function clover_link_save(p_account uuid, p_merchant text, p_token text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  if length(coalesce(trim(p_merchant),'')) < 6 or length(p_merchant) > 40 or length(coalesce(trim(p_token),'')) < 16 or length(p_token) > 200 then return false; end if;
  insert into clover_links (account_id, merchant_id, token, linked_at, linked_by, last_error)
    values (p_account, trim(p_merchant), trim(p_token), now(), auth.uid(), null)
    on conflict (account_id) do update set merchant_id = excluded.merchant_id, token = excluded.token, linked_at = now(), linked_by = auth.uid(), last_error = null;
  return true;
end $$;

create or replace function clover_link_status(p_account uuid) returns table (linked boolean, merchant_hint text, linked_at timestamptz, last_sync timestamptz, last_error text, through date, days integer)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager','member']);
  return query select (l.account_id is not null), case when l.merchant_id is null then null else '…' || right(l.merchant_id, 4) end, l.linked_at, l.last_sync, l.last_error,
    (select max(s.day) from sales_days s where s.account_id = p_account), (select count(*)::int from sales_days s where s.account_id = p_account)
  from (select p_account as a) x left join clover_links l on l.account_id = x.a;
end $$;

create or replace function clover_link_remove(p_account uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  delete from clover_links where account_id = p_account; return true;
end $$;

-- Everyone on the team (not staff): read daily sales, at most 120 days at a time.
create or replace function sales_days_list(p_account uuid, p_from date, p_to date) returns table (day date, lines jsonb, total numeric, orders integer)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager','member']);
  return query select s.day, s.lines, s.total, s.orders from sales_days s
    where s.account_id = p_account and s.day between p_from and least(p_to, p_from + 120) order by s.day;
end $$;

-- Server only (the nightly job and "Sync now").
create or replace function clover_links_due() returns table (account_id uuid, merchant_id text, token text, last_day date)
language sql stable security definer set search_path = public as $$
  select l.account_id, l.merchant_id, l.token, (select max(s.day) from sales_days s where s.account_id = l.account_id) from clover_links l;
$$;
create or replace function clover_sales_save(p_account uuid, p_day date, p_lines jsonb, p_total numeric, p_orders integer) returns void
language sql security definer set search_path = public as $$
  insert into sales_days (account_id, day, lines, total, orders, source, synced_at) values (p_account, p_day, coalesce(p_lines, '[]'::jsonb), coalesce(p_total, 0), coalesce(p_orders, 0), 'clover', now())
  on conflict (account_id, day) do update set lines = excluded.lines, total = excluded.total, orders = excluded.orders, synced_at = now();
$$;
create or replace function clover_sync_result(p_account uuid, p_error text) returns void
language sql security definer set search_path = public as $$
  update clover_links set last_sync = now(), last_error = p_error where account_id = p_account;
$$;

revoke all on function clover_link_save(uuid, text, text), clover_link_status(uuid), clover_link_remove(uuid), sales_days_list(uuid, date, date),
  clover_links_due(), clover_sales_save(uuid, date, jsonb, numeric, integer), clover_sync_result(uuid, text) from public, anon, authenticated;
grant execute on function clover_link_save(uuid, text, text), clover_link_status(uuid), clover_link_remove(uuid), sales_days_list(uuid, date, date) to authenticated;
grant execute on function clover_links_due(), clover_sales_save(uuid, date, jsonb, numeric, integer), clover_sync_result(uuid, text) to service_role;
