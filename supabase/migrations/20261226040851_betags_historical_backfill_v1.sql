-- Historical backfill v1 (isolated). Does NOT touch sc_picks, market_history, odds_checks or sc_games.
-- 1) Rescue pre-match odds API-Football only keeps for 7 days. 2) Previous-season fixtures (results only).

create table if not exists scanner.historical_odds_backfill_queue(
  fid integer primary key,
  lid integer not null,
  kick timestamptz not null,
  state text not null default 'pending' check (state in ('pending','running','done','empty','error')),
  attempts integer not null default 0,
  last_error text,
  claimed_at timestamptz,
  finished_at timestamptz
);
create index if not exists historical_odds_backfill_queue_state_kick_idx on scanner.historical_odds_backfill_queue(state, kick);

create table if not exists scanner.historical_odds_backfill(
  fid integer primary key,
  lid integer not null,
  kick timestamptz not null,
  markets jsonb not null,        -- best price per market {"1":2.1,"X":3.3,"2":3.4,"O":1.9,"U":1.95,"Y":1.8,"N":2.0}
  book_prices jsonb not null,    -- {"Bookmaker":{"1":2.05,...}}
  n_books integer not null,
  provider_at timestamptz,       -- oldest provider "update" stamp of the snapshot
  captured_at timestamptz not null default now()
);

create table if not exists scanner.prev_season_fixtures_queue(
  lid integer not null,
  season integer not null,
  state text not null default 'pending' check (state in ('pending','running','done','empty','error')),
  attempts integer not null default 0,
  results integer,
  last_error text,
  claimed_at timestamptz,
  finished_at timestamptz,
  primary key(lid, season)
);

create table if not exists scanner.prev_season_fixtures(
  id integer primary key,
  lid integer not null,
  season integer not null,
  kick timestamptz,
  status text,
  h integer, a integer,
  home text, away text,
  hg integer, ag integer,
  captured_at timestamptz not null default now()
);
create index if not exists prev_season_fixtures_lid_season_idx on scanner.prev_season_fixtures(lid, season);

alter table scanner.historical_odds_backfill_queue enable row level security;
alter table scanner.historical_odds_backfill enable row level security;
alter table scanner.prev_season_fixtures_queue enable row level security;
alter table scanner.prev_season_fixtures enable row level security;
revoke all on scanner.historical_odds_backfill_queue, scanner.historical_odds_backfill,
  scanner.prev_season_fixtures_queue, scanner.prev_season_fixtures from public, anon, authenticated;
grant all on scanner.historical_odds_backfill_queue, scanner.historical_odds_backfill,
  scanner.prev_season_fixtures_queue, scanner.prev_season_fixtures to service_role;

-- dedicated worker secret (random, never printed)
select vault.create_secret(replace(gen_random_uuid()::text||gen_random_uuid()::text,'-',''), 'betags_backfill_worker', 'Historical backfill worker token')
where not exists (select 1 from vault.secrets where name='betags_backfill_worker');

create or replace function public.bf_claim(p_token text, p_kind text, p_n integer default 20)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb;
begin
  if not exists (select 1 from vault.decrypted_secrets where name='betags_backfill_worker' and decrypted_secret=p_token) then
    raise exception 'denied' using errcode='42501';
  end if;
  p_n := least(greatest(coalesce(p_n,20),1),60);
  if p_kind='odds' then
    with c as (
      select fid from scanner.historical_odds_backfill_queue
      where state='pending' or (state='error' and attempts<3) or (state='running' and claimed_at<now()-interval '5 minutes')
      order by kick, fid limit p_n for update skip locked
    ), u as (
      update scanner.historical_odds_backfill_queue q set state='running', claimed_at=now(), attempts=q.attempts+1
      from c where q.fid=c.fid returning q.fid, q.kick
    ) select coalesce(jsonb_agg(jsonb_build_object('fid',fid) order by kick),'[]'::jsonb) into r from u;
  elsif p_kind='fixtures' then
    with c as (
      select lid, season from scanner.prev_season_fixtures_queue
      where state='pending' or (state='error' and attempts<3) or (state='running' and claimed_at<now()-interval '5 minutes')
      order by lid limit p_n for update skip locked
    ), u as (
      update scanner.prev_season_fixtures_queue q set state='running', claimed_at=now(), attempts=q.attempts+1
      from c where q.lid=c.lid and q.season=c.season returning q.lid, q.season
    ) select coalesce(jsonb_agg(jsonb_build_object('lid',lid,'season',season) order by lid),'[]'::jsonb) into r from u;
  else
    raise exception 'bad kind';
  end if;
  return r;
end $$;

create or replace function public.bf_save_odds(p_token text, p_fid integer, p_state text, p_err text, p_data jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from vault.decrypted_secrets where name='betags_backfill_worker' and decrypted_secret=p_token) then
    raise exception 'denied' using errcode='42501';
  end if;
  if p_state not in ('done','empty','error') then raise exception 'bad state'; end if;
  if p_state='done' then
    insert into scanner.historical_odds_backfill(fid,lid,kick,markets,book_prices,n_books,provider_at)
    select q.fid,q.lid,q.kick,p_data->'markets',p_data->'books',(select count(*) from jsonb_object_keys(p_data->'books')),nullif(p_data->>'provider_at','')::timestamptz
    from scanner.historical_odds_backfill_queue q where q.fid=p_fid
    on conflict (fid) do update set markets=excluded.markets, book_prices=excluded.book_prices, n_books=excluded.n_books, provider_at=excluded.provider_at, captured_at=now();
  end if;
  update scanner.historical_odds_backfill_queue set state=p_state, last_error=left(p_err,300), finished_at=case when p_state='error' then null else now() end where fid=p_fid;
end $$;

create or replace function public.bf_save_fixtures(p_token text, p_lid integer, p_season integer, p_state text, p_err text, p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer := 0;
begin
  if not exists (select 1 from vault.decrypted_secrets where name='betags_backfill_worker' and decrypted_secret=p_token) then
    raise exception 'denied' using errcode='42501';
  end if;
  if p_state not in ('done','empty','error') then raise exception 'bad state'; end if;
  if p_state='done' then
    insert into scanner.prev_season_fixtures(id,lid,season,kick,status,h,a,home,away,hg,ag)
    select (x->>'id')::int,p_lid,p_season,(x->>'kick')::timestamptz,x->>'status',(x->>'h')::int,(x->>'a')::int,x->>'home',x->>'away',(x->>'hg')::int,(x->>'ag')::int
    from jsonb_array_elements(p_rows) x
    on conflict (id) do update set kick=excluded.kick,status=excluded.status,hg=excluded.hg,ag=excluded.ag,captured_at=now();
    get diagnostics n = row_count;
  end if;
  update scanner.prev_season_fixtures_queue set state=p_state, results=case when p_state='error' then null else n end, last_error=left(p_err,300), finished_at=case when p_state='error' then null else now() end where lid=p_lid and season=p_season;
  return n;
end $$;

revoke all on function public.bf_claim(text,text,integer), public.bf_save_odds(text,integer,text,text,jsonb), public.bf_save_fixtures(text,integer,integer,text,text,jsonb) from public, anon, authenticated;
grant execute on function public.bf_claim(text,text,integer), public.bf_save_odds(text,integer,text,text,jsonb), public.bf_save_fixtures(text,integer,integer,text,text,jsonb) to service_role;

-- seed 1: finished fixtures (last 8 days, active leagues) without any valid odds_checks snapshot
insert into scanner.historical_odds_backfill_queue(fid,lid,kick)
select g.id,g.lid,g.kick from public.sc_games g
join public.sc_leagues l on l.id=g.lid and l.active
where g.status in ('FT','AET','PEN') and g.kick>=now()-interval '8 days'
  and not exists (select 1 from scanner.odds_checks o where o.fid=g.id and o.error is null and o.quotes is not null)
on conflict (fid) do nothing;

-- seed 2: previous season of each active league
insert into scanner.prev_season_fixtures_queue(lid,season)
select id, season-1 from public.sc_leagues where active
on conflict (lid,season) do nothing;
