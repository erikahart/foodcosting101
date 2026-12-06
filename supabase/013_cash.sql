-- Cash: server closeouts (from the staff app) and drawer counts (managers), checked against Clover.
-- Run once after 005_tablet_book.sql: Supabase > SQL Editor > New query > paste all of this > Run. Safe to run again.
do $$ begin
  if to_regclass('public.book_shares') is null then
    raise exception 'Run supabase/005_tablet_book.sql first (in the project your app uses), then this file.';
  end if;
end $$;

-- One closeout per server per day. Closing out again the same day replaces it.
create table if not exists cash_closeouts (
  id          uuid primary key default gen_random_uuid(),
  account_id  uuid not null references accounts(id) on delete cascade,
  day         date not null,
  person      text not null,            -- name as it shows on the schedule
  person_id   text,                     -- schedule person id
  clover_id   text,                     -- the server's Clover employee id, once matched
  card_tips   numeric(10,2) not null default 0,   -- card tips they took in cash
  hand_in     numeric(10,2) not null default 0,   -- all the cash they handed in
  bank        numeric(10,2) not null default 0,   -- starting bank they were given
  clover      jsonb,                    -- that server's Clover numbers when it was checked
  result      jsonb,                    -- expected, over/short, tips gap, status
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists cash_closeouts_one_a_day on cash_closeouts (account_id, day, lower(person));
create index if not exists cash_closeouts_account_day on cash_closeouts (account_id, day desc);
alter table cash_closeouts enable row level security;   -- no policies: functions only

create table if not exists cash_counts (
  id          uuid primary key default gen_random_uuid(),
  account_id  uuid not null references accounts(id) on delete cascade,
  day         date not null,
  shift       text not null default 'Close',
  data        jsonb not null default '{}'::jsonb,   -- the count, paid-outs, Clover numbers and result
  counted_by  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists cash_counts_account_day on cash_counts (account_id, day desc);
alter table cash_counts enable row level security;   -- no policies: functions only

-- ---------- server only (the staff app's closeout goes through a Netlify function that checks Clover) ----------
create or replace function cash_token_account(p_token text) returns uuid
language sql stable security definer set search_path = public as $$
  select account_id from book_shares where token = p_token and length(p_token) >= 40;
$$;

-- The Clover employee each person was matched to last time, so names only need matching once.
create or replace function cash_clover_ids(p_account uuid) returns table (person text, person_id text, clover_id text)
language sql stable security definer set search_path = public as $$
  select distinct on (lower(c.person)) c.person, c.person_id, c.clover_id
  from cash_closeouts c where c.account_id = p_account and c.clover_id is not null
  order by lower(c.person), c.updated_at desc;
$$;

create or replace function cash_closeout_save(p_token text, p_day date, p_person text, p_person_id text, p_clover_id text,
  p_card_tips numeric, p_hand_in numeric, p_bank numeric, p_clover jsonb, p_result jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare acct uuid; rid uuid;
begin
  acct := cash_token_account(p_token);
  if acct is null then return jsonb_build_object('ok', false, 'reason', 'link'); end if;
  if coalesce(trim(p_person), '') = '' or p_day is null or p_day < current_date - 1 or p_day > current_date + 1 then return jsonb_build_object('ok', false, 'reason', 'bad'); end if;
  if coalesce(p_card_tips, 0) < 0 or coalesce(p_hand_in, 0) < 0 or coalesce(p_bank, 0) < 0 or greatest(coalesce(p_card_tips,0), coalesce(p_hand_in,0), coalesce(p_bank,0)) > 100000 then
    return jsonb_build_object('ok', false, 'reason', 'bad'); end if;
  if (select count(*) from cash_closeouts where account_id = acct and day = p_day) >= 60 then return jsonb_build_object('ok', false, 'reason', 'cap'); end if;
  insert into cash_closeouts (account_id, day, person, person_id, clover_id, card_tips, hand_in, bank, clover, result)
    values (acct, p_day, left(trim(p_person), 40), left(p_person_id, 40), left(p_clover_id, 40), coalesce(p_card_tips, 0), coalesce(p_hand_in, 0), coalesce(p_bank, 0), p_clover, p_result)
  on conflict (account_id, day, lower(person)) do update set person_id = excluded.person_id, clover_id = coalesce(excluded.clover_id, cash_closeouts.clover_id),
    card_tips = excluded.card_tips, hand_in = excluded.hand_in, bank = excluded.bank, clover = excluded.clover, result = excluded.result, updated_at = now()
  returning id into rid;
  return jsonb_build_object('ok', true, 'id', rid);
end $$;

-- ---------- for the staff app (no login): who has closed out today ----------
create or replace function book_closeouts(p_token text, p_day date) returns table (person text, status text, updated_at timestamptz)
language sql stable security definer set search_path = public as $$
  select c.person, c.result->>'status', c.updated_at
  from book_shares s join cash_closeouts c on c.account_id = s.account_id
  where s.token = p_token and length(p_token) >= 40 and c.day = p_day
  order by c.updated_at;
$$;

-- ---------- for owners and managers in the app ----------
create or replace function cash_closeouts_list(p_account uuid, p_from date, p_to date) returns setof cash_closeouts
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  return query select * from cash_closeouts c where c.account_id = p_account and c.day between p_from and least(p_to, p_from + 120) order by c.day desc, c.person;
end $$;

-- Re-check against Clover later (e.g. after tickets were closed): replaces the Clover numbers and result.
create or replace function cash_closeout_recheck(p_account uuid, p_id uuid, p_clover_id text, p_clover jsonb, p_result jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  update cash_closeouts set clover_id = coalesce(left(p_clover_id, 40), clover_id), clover = p_clover, result = p_result, updated_at = now() where id = p_id and account_id = p_account;
  return found;
end $$;

create or replace function cash_closeout_delete(p_account uuid, p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  delete from cash_closeouts where id = p_id and account_id = p_account;
  return found;
end $$;

create or replace function cash_counts_list(p_account uuid, p_from date, p_to date) returns setof cash_counts
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_member(p_account, array['owner','manager']);
  return query select * from cash_counts c where c.account_id = p_account and c.day between p_from and least(p_to, p_from + 120) order by c.day desc, c.updated_at desc;
end $$;

create or replace function cash_count_save(p_account uuid, p_id uuid, p_day date, p_shift text, p_counted_by text, p_data jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  perform _require_member(p_account, array['owner','manager']);
  if p_day is null or pg_column_size(p_data) > 200000 then raise exception 'That count is not valid' using errcode = '22023'; end if;
  if p_id is not null then
    update cash_counts set day = p_day, shift = left(coalesce(nullif(trim(p_shift), ''), 'Close'), 20), counted_by = left(nullif(trim(p_counted_by), ''), 40), data = coalesce(p_data, '{}'::jsonb), updated_at = now()
      where id = p_id and account_id = p_account returning id into rid;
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
  perform _require_member(p_account, array['owner','manager']);
  delete from cash_counts where id = p_id and account_id = p_account;
  return found;
end $$;

revoke all on function cash_token_account(text), cash_clover_ids(uuid), cash_closeout_save(text, date, text, text, text, numeric, numeric, numeric, jsonb, jsonb),
  book_closeouts(text, date), cash_closeouts_list(uuid, date, date), cash_closeout_recheck(uuid, uuid, text, jsonb, jsonb), cash_closeout_delete(uuid, uuid),
  cash_counts_list(uuid, date, date), cash_count_save(uuid, uuid, date, text, text, jsonb), cash_count_delete(uuid, uuid) from public, anon, authenticated;
grant execute on function cash_token_account(text), cash_clover_ids(uuid), cash_closeout_save(text, date, text, text, text, numeric, numeric, numeric, jsonb, jsonb) to service_role;
grant execute on function book_closeouts(text, date) to anon, authenticated;
grant execute on function cash_closeouts_list(uuid, date, date), cash_closeout_recheck(uuid, uuid, text, jsonb, jsonb), cash_closeout_delete(uuid, uuid),
  cash_counts_list(uuid, date, date), cash_count_save(uuid, uuid, date, text, text, jsonb), cash_count_delete(uuid, uuid) to authenticated;
