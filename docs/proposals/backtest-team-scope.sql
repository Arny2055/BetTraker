-- Issue #154: Backtesting optional profitable teams filter (Fase A proposal).
-- Do NOT apply to production without explicit owner authorization.
-- Design goals:
--   * Individual permission scanner.account_access.team_scope (OFF by default; never auto-granted).
--   * Separate persistent table scanner.bt_team_scope (1 row/bot, RLS + revoked from public/anon/authenticated).
--   * Zero changes to existing series[0..9], league_snapshot, models, hybrid tables, or live bots.
--   * Single-pass bulk aggregation inside public.sc_backtest_prices when permitted (0 N+1, 0 extra provider calls).
--   * Fail-closed canonical enforcement in scanner.scan, scanner.scan_poisson_windows, public.sc_bot_possibles,
--     scanner.filter_league_queue, public.sc_telegram('claim'), and public.sc_bt_league_scope.
--   * Surgical exact-match patching so unexpected function drift aborts atomically.

begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

create function pg_temp.ts_patch(sig regprocedure, old_text text, new_text text) returns void
language plpgsql set search_path = '' as $$
declare d text := pg_get_functiondef(sig);
begin
  if old_text = '' or (length(d) - length(replace(d, old_text, ''))) / length(old_text) <> 1 then
    raise exception 'Unexpected function version for %: expected exactly 1 match', sig;
  end if;
  execute replace(d, old_text, new_text);
end $$;

-- 1. Individual advanced permission (OFF by default for all non-owner accounts).
alter table scanner.account_access
  add column if not exists team_scope boolean not null default false;

-- 2. Persistent team-scope table (separate from sc_bots.leagues and scanner.bt_league_scope).
create table if not exists scanner.bt_team_scope (
  bot uuid primary key references public.sc_bots(id) on delete cascade,
  enabled boolean not null default false,
  match_mode text null check (match_mode is null or match_mode in ('any', 'both')),
  selection jsonb null,
  source jsonb null,
  rules_signature text null,
  league_revision bigint null,
  version integer not null default 1,
  revision bigint not null default 1,
  updated_at timestamptz not null default now()
);

alter table scanner.bt_team_scope enable row level security;
revoke all on table scanner.bt_team_scope from public, anon, authenticated;

-- 3. Deterministic strategy-rules signature (excludes operational toggles like active/telegram_muted/name).
create or replace function scanner.bt_team_rules_signature(b public.sc_bots)
returns text
language sql
immutable
set search_path = ''
as $$
  select md5(jsonb_build_object(
    'leagues', b.leagues,
    'markets', b.markets,
    'model', b.model,
    'poisson_window', coalesce(b.poisson_window, 0),
    'bookmaker', b.bookmaker,
    'mode', b.mode,
    'pmin', b.pmin,
    'pmax', b.pmax,
    'omin', b.omin,
    'omax', b.omax,
    'emin', b.emin,
    'emax', b.emax,
    'scan_mode', b.scan_mode,
    'scan_hours', b.scan_hours,
    'frequency_rules', coalesce(b.frequency_rules, '{}'::jsonb)
  )::text)
$$;
revoke all on function scanner.bt_team_rules_signature(public.sc_bots) from public, anon, authenticated;

-- 4. Update access-control helpers for team_scope (never auto-grants to any non-owner account).
select pg_temp.ts_patch(
  'scanner.has_access(uuid,text)',
  $old$'vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter'$old$,
  $new$'vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter','team_scope'$new$
);

select pg_temp.ts_patch(
  'scanner.account_access_json(uuid)',
  $old$'ev_filter',scanner.has_access($1,'ev_filter'),'revision'$old$,
  $new$'ev_filter',scanner.has_access($1,'ev_filter'),'team_scope',scanner.has_access($1,'team_scope'),'revision'$new$
);

select pg_temp.ts_patch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $old$if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']) or (select count(*) from jsonb_object_keys(permissions))<>8 then raise exception 'Permisos inválidos';end if;$old$,
  $new$if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']) or exists(select 1 from jsonb_object_keys(permissions) ok where ok<>all(array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter','team_scope'])) or (permissions ? 'team_scope' and jsonb_typeof(permissions->'team_scope') is distinct from 'boolean') then raise exception 'Permisos inválidos';end if;$new$
);

select pg_temp.ts_patch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $old$insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,ev_filter,updated_by)$old$,
  $new$insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,ev_filter,team_scope,updated_by)$new$
);

select pg_temp.ts_patch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $old$(permissions->>'ev_filter')::boolean,who)$old$,
  $new$(permissions->>'ev_filter')::boolean,coalesce((permissions->>'team_scope')::boolean,coalesce((select a.team_scope from scanner.account_access a where a.account_id=target),false)),who)$new$
);

select pg_temp.ts_patch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $old$ev_filter=excluded.ev_filter,revision=$old$,
  $new$ev_filter=excluded.ev_filter,team_scope=excluded.team_scope,revision=$new$
);

select pg_temp.ts_patch(
  'scanner.bot_access_ok(public.sc_bots)',
  $old$and (scanner.has_access(b.owner,'ev_filter') or not exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled))$old$,
  $new$and (scanner.has_access(b.owner,'ev_filter') or not exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled))
 and (not exists(select 1 from scanner.bt_team_scope ts where ts.bot=b.id and ts.enabled)
      or (scanner.has_access(b.owner,'team_scope') and scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))$new$
);

-- 5. Server status helper for bt_team_scope.
create or replace function scanner.bt_team_scope_status(b public.sc_bots)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with ctx as (
    select
      scanner.has_access(b.owner, 'team_scope')
        and scanner.has_access(b.owner, 'league_profit')
        and scanner.has_access(b.owner, 'league_mutes') as permitted,
      md5(to_jsonb(b)::text) as bot_signature,
      scanner.bt_team_rules_signature(b) as cur_rules_sig,
      ls.selection as league_selection,
      coalesce(ls.revision, 0) as cur_league_rev,
      ts.enabled,
      ts.match_mode,
      ts.selection,
      ts.source,
      coalesce(ts.version, 1) as version,
      coalesce(ts.revision, 0) as revision,
      ts.rules_signature,
      ts.league_revision,
      ts.updated_at
    from (select 1) x
    left join scanner.bt_league_scope ls on ls.bot = b.id
    left join scanner.bt_team_scope ts on ts.bot = b.id
  )
  select jsonb_build_object(
    'permitted', c.permitted,
    'enabled', coalesce(c.enabled, false),
    'effective_state', case
      when not coalesce(c.enabled, false) then 'off'
      when not c.permitted then 'revoked_permission'
      when c.rules_signature is distinct from c.cur_rules_sig then 'invalidated_rules'
      when c.league_selection is null then 'invalidated_league_reset'
      when c.league_revision is distinct from c.cur_league_rev then 'invalidated_league_scope'
      when c.selection is null or jsonb_typeof(c.selection) <> 'object' or c.selection = '{}'::jsonb
        or c.match_mode not in ('any', 'both') then 'invalidated_empty'
      else 'active'
    end,
    'match_mode', c.match_mode,
    'selection', c.selection,
    'source', c.source,
    'version', c.version,
    'revision', c.revision,
    'league_revision', c.league_revision,
    'current_league_revision', c.cur_league_rev,
    'has_league_scope', c.league_selection is not null,
    'rules_signature', c.rules_signature,
    'current_rules_signature', c.cur_rules_sig,
    'signature', c.bot_signature,
    'updated_at', c.updated_at
  )
  from ctx c
$$;
revoke all on function scanner.bt_team_scope_status(public.sc_bots) from public, anon, authenticated;

-- 6. Canonical fail-closed match predicate used by scanner, possibles, queue trigger, and dispatch.
create or replace function scanner.bt_team_scope_match(
  b public.sc_bots,
  p_lid integer,
  p_market text,
  p_h integer,
  p_a integer
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ts scanner.bt_team_scope%rowtype;
  ls scanner.bt_league_scope%rowtype;
  home_ok boolean;
  away_ok boolean;
begin
  select * into ts from scanner.bt_team_scope where bot = b.id;
  if not found or not ts.enabled then
    return true;
  end if;

  -- Fail-closed on missing permission, rule drift, missing/changed league scope, or invalid fixture IDs.
  if not (
    scanner.has_access(b.owner, 'team_scope')
    and scanner.has_access(b.owner, 'league_profit')
    and scanner.has_access(b.owner, 'league_mutes')
  ) then
    return false;
  end if;

  if ts.rules_signature is distinct from scanner.bt_team_rules_signature(b) then
    return false;
  end if;

  select * into ls from scanner.bt_league_scope where bot = b.id;
  if not found or ls.selection is null or ts.league_revision is distinct from ls.revision then
    return false;
  end if;

  if p_lid is null or p_lid <= 0 or p_market is null
     or p_h is null or p_h <= 0 or p_a is null or p_a <= 0 or p_h = p_a then
    return false;
  end if;

  if not (p_lid = any(b.leagues) and p_market = any(b.markets)
          and coalesce((ls.selection -> p_market) @> to_jsonb(array[p_lid]), false)) then
    return false;
  end if;

  if ts.selection is null or jsonb_typeof(ts.selection) <> 'object' or ts.selection = '{}'::jsonb then
    return false;
  end if;

  home_ok := coalesce((ts.selection -> p_market -> p_lid::text -> 'home') @> to_jsonb(array[p_h]), false);
  away_ok := coalesce((ts.selection -> p_market -> p_lid::text -> 'away') @> to_jsonb(array[p_a]), false);

  if ts.match_mode = 'any' then
    return home_ok or away_ok;
  elsif ts.match_mode = 'both' then
    return home_ok and away_ok;
  end if;

  return false;
end
$$;
revoke all on function scanner.bt_team_scope_match(public.sc_bots,integer,text,integer,integer) from public, anon, authenticated;

-- 7. Single-pass bulk aggregation inside public.sc_backtest_prices (0 extra queries, 0 changes to series[0..9]).
select pg_temp.ts_patch(
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  $old$declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean;$old$,
  $new$declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean; can_team_scope boolean;$new$
);

select pg_temp.ts_patch(
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  $old$can_leagues:=scanner.has_access(b.owner,'league_profit');$old$,
  $new$can_leagues:=scanner.has_access(b.owner,'league_profit');can_team_scope:=can_leagues and scanner.has_access(b.owner,'league_mutes') and scanner.has_access(b.owner,'team_scope');$new$
);

select pg_temp.ts_patch(
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  $old$if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;$old$,
  $new$if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;
if can_team_scope then
 output:=output||jsonb_build_object('team_scope',scanner.bt_team_scope_status(b),'team_report',(
  with ls as (
   select selection,revision from scanner.bt_league_scope where bot=b.id
  ),
  raw_series as (
   select (v->>0)::int as fid,(v->>1)::int as lid,v->>2 as market,(v->>3)::numeric as profit,
     (v->>5)::double precision as kick_epoch
   from jsonb_array_elements(output->'series') v
  ),
  scoped as materialized (
   select rs.fid,rs.lid,rs.market,rs.profit,g.kick,rs.kick_epoch,g.season,g.h,g.a,g.home,g.away
   from raw_series rs
   join ls on ls.selection is not null
   left join public.sc_games g on g.id=rs.fid and g.lid=rs.lid and abs(extract(epoch from g.kick)-rs.kick_epoch)<1
   where rs.lid=any(b.leagues) and rs.market=any(b.markets)
     and coalesce((ls.selection->rs.market) @> to_jsonb(array[rs.lid]),false)
  ),
  resolved as materialized (
   select s.* from scoped s
   where s.h is not null and s.h>0 and s.a is not null and s.a>0 and s.h<>s.a
  ),
  sig_arr as (
   select coalesce(jsonb_agg(jsonb_build_array(s.fid,s.lid,s.market,s.h,s.a,s.profit,s.kick_epoch)
     order by s.kick_epoch,s.fid,s.market),'[]'::jsonb) as items
   from resolved s
  ),
  attributed as (
   select s.fid,s.lid,s.market,s.season,s.kick_epoch,s.profit,'home'::text as side,s.h as team_id,coalesce(nullif(btrim(s.home),''),'Equipo '||s.h::text) as team_name
   from resolved s
   union all
   select s.fid,s.lid,s.market,s.season,s.kick_epoch,s.profit,'away'::text as side,s.a as team_id,coalesce(nullif(btrim(s.away),''),'Equipo '||s.a::text) as team_name
   from resolved s
  ),
  grouped as (
   select
     a.lid,a.market,a.team_id,a.side,
     (array_agg(a.team_name order by a.kick_epoch desc,a.fid desc))[1] as team_name,
     coalesce((select jsonb_agg(distinct sv order by sv) from unnest(array_agg(a.season)) sv where sv is not null),'[]'::jsonb) as seasons,
     count(distinct a.fid)::int as matches,
     count(*)::int as signals,
     count(*) filter(where a.profit>0)::int as wins,
     count(*) filter(where a.profit<0)::int as losses,
     count(*) filter(where a.profit=0)::int as voids,
     coalesce(sum(a.profit),0)::numeric as net,
     coalesce(sum(a.profit),0)::numeric*b.stake as profit,
     round(100*coalesce(sum(a.profit),0)::numeric/nullif(count(*),0),4) as yield
   from attributed a
   group by a.lid,a.market,a.team_id,a.side
  )
  select jsonb_build_object(
   'has_league_scope',exists(select 1 from ls where selection is not null),
   'league_revision',coalesce((select revision from ls),0),
   'coverage',jsonb_build_object(
     'total_in_league_scope',(select count(*)::int from scoped),
     'resolved_signals',(select count(*)::int from resolved),
     'excluded_missing_id',(select count(*)::int from scoped)-(select count(*)::int from resolved),
     'seasons',coalesce((select jsonb_agg(distinct s.season order by s.season) from resolved s where s.season is not null),'[]'::jsonb)
   ),
   'groups',coalesce((select jsonb_agg(jsonb_build_object(
     'lid',g.lid,'market',g.market,'team_id',g.team_id,'side',g.side,'team_name',g.team_name,
     'seasons',g.seasons,'matches',g.matches,'signals',g.signals,'wins',g.wins,'losses',g.losses,'voids',g.voids,
     'net',g.net,'profit',g.profit,'yield',g.yield
   ) order by g.market,g.lid,g.yield desc,g.matches desc,g.team_id,g.side) from grouped g),'[]'::jsonb),
   'signals',(select items from sig_arr),
   'team_snapshot',md5((select items::text from sig_arr))
  )
 ));
end if;$new$
);

-- 8. Dedicated RPC public.sc_bt_team_scope (get / apply / reset) with full server validation.
create or replace function public.sc_bt_team_scope(
  target uuid,
  operation text default 'get',
  first_day date default null,
  last_day date default null,
  house text default null,
  snapshot text default null,
  team_snapshot text default null,
  signature text default null,
  expected_revision bigint default null,
  expected_league_revision bigint default null,
  match_mode text default null,
  selected jsonb default null,
  min_sample integer default 5,
  min_profit numeric default 0,
  min_yield numeric default 0
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '60s'
as $function$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots%rowtype;
  ls scanner.bt_league_scope%rowtype;
  current_status jsonb;
  report jsonb;
  new_selection jsonb;
  evidence jsonb;
  expected_count integer;
  distinct_count integer;
  matched_count integer;
  paused_alerts integer := 0;
begin
  if uid is null then
    raise insufficient_privilege;
  end if;

  select * into b from public.sc_bots
  where id = target and owner = uid and deleted_at is null;
  if not found then
    raise exception 'Bot no disponible' using errcode = '42501';
  end if;

  current_status := scanner.bt_team_scope_status(b);
  if operation = 'get' then
    return current_status;
  end if;

  if operation not in ('apply', 'reset') then
    raise exception 'Acción no válida';
  end if;

  if expected_revision is null or expected_revision <> (current_status->>'revision')::bigint then
    raise exception 'La selección de equipos cambió. Actualiza el bot.';
  end if;

  if operation = 'apply' then
    if not (current_status->>'permitted')::boolean then
      raise insufficient_privilege;
    end if;

    if not (current_status->>'has_league_scope')::boolean then
      raise exception 'Primero confirma una selección de ligas rentables en el bot.';
    end if;

    if expected_league_revision is null or expected_league_revision <> (current_status->>'current_league_revision')::bigint then
      raise exception 'La selección de ligas cambió. Actualiza el backtesting antes de guardar equipos.';
    end if;

    if signature is distinct from current_status->>'signature' then
      raise exception 'Las reglas del bot cambiaron. Ejecuta de nuevo el backtesting.';
    end if;

    if match_mode is null or match_mode not in ('any', 'both') then
      raise exception 'Elige explícitamente el modo de coincidencia (al menos uno o ambos equipos).';
    end if;

    if first_day is null or last_day is null or first_day > last_day
       or last_day >= (now() at time zone 'America/Mexico_City')::date + 1 then
      raise exception 'Revisa las fechas';
    end if;

    if min_sample is null or min_sample not between 1 and 5000
       or min_profit is null or min_profit < 0 or min_profit > 1000000
       or min_yield is null or min_yield not between 0 and 1000 then
      raise exception 'Revisa los filtros de rentabilidad de equipos';
    end if;

    if selected is null or jsonb_typeof(selected) <> 'array' then
      raise exception 'Selecciona al menos un equipo rentable';
    end if;

    expected_count := jsonb_array_length(selected);
    if expected_count < 1 or expected_count > 2000 then
      raise exception 'Selecciona entre 1 y 2000 combinaciones de equipo';
    end if;

    -- Reject malformed items, invalid sides/IDs, or duplicate keys strictly.
    if exists (
      select 1 from jsonb_array_elements(selected) el
      where jsonb_typeof(el) <> 'object'
        or not (el ?& array['lid', 'market', 'team_id', 'side'])
        or jsonb_typeof(el->'lid') <> 'number'
        or jsonb_typeof(el->'team_id') <> 'number'
        or jsonb_typeof(el->'market') <> 'string'
        or jsonb_typeof(el->'side') <> 'string'
        or (el->>'lid')::numeric <> trunc((el->>'lid')::numeric)
        or (el->>'team_id')::numeric <> trunc((el->>'team_id')::numeric)
        or (el->>'lid')::int <= 0
        or (el->>'team_id')::int <= 0
        or (el->>'side') not in ('home', 'away')
    ) then
      raise exception 'Selección de equipos inválida';
    end if;

    select count(*) into distinct_count
    from (
      select distinct (el->>'lid')::int, el->>'market', (el->>'team_id')::int, el->>'side'
      from jsonb_array_elements(selected) el
    ) d;
    if distinct_count <> expected_count then
      raise exception 'La selección contiene equipos duplicados';
    end if;

    -- Single server-side Backtesting evaluation: never trust client profit, counts, or snapshots.
    report := public.sc_backtest_prices(target, first_day, last_day, house, 0);
    if snapshot is null
       or team_snapshot is null
       or snapshot is distinct from report->>'league_snapshot'
       or signature is distinct from report->'league_scope'->>'signature'
       or report->'team_report' is null
       or not coalesce((report->'team_report'->>'has_league_scope')::boolean, false)
       or expected_league_revision is distinct from (report->'team_report'->>'league_revision')::bigint
       or team_snapshot is distinct from report->'team_report'->>'team_snapshot' then
      raise exception 'Los datos del backtesting cambiaron. Ejecuta de nuevo la simulación.';
    end if;

    select * into ls from scanner.bt_league_scope where bot = target;
    if not found or ls.selection is null or ls.revision <> expected_league_revision then
      raise exception 'La selección de ligas cambió. Actualiza el backtesting antes de guardar equipos.';
    end if;

    with asked as (
      select distinct
        (el->>'lid')::int as lid,
        el->>'market' as market,
        (el->>'team_id')::int as team_id,
        el->>'side' as side
      from jsonb_array_elements(selected) el
    ),
    stats as (
      select
        (g->>'lid')::int as lid,
        g->>'market' as market,
        (g->>'team_id')::int as team_id,
        g->>'side' as side,
        g->>'team_name' as team_name,
        g->'seasons' as seasons,
        (g->>'matches')::int as matches,
        (g->>'signals')::int as signals,
        (g->>'wins')::int as wins,
        (g->>'losses')::int as losses,
        (g->>'voids')::int as voids,
        (g->>'net')::numeric as net,
        (g->>'profit')::numeric as profit,
        (g->>'yield')::numeric as yield
      from jsonb_array_elements(report->'team_report'->'groups') g
    ),
    valid as materialized (
      select s.*
      from stats s
      join asked a using (lid, market, team_id, side)
      where s.lid = any(b.leagues)
        and s.market = any(b.markets)
        and coalesce((ls.selection -> s.market) @> to_jsonb(array[s.lid]), false)
        and s.matches >= min_sample
        and s.net > 0
        and s.profit >= min_profit
        and 100 * s.net >= min_yield * s.signals
    ),
    by_league as (
      select
        market,
        lid,
        jsonb_build_object(
          'home', coalesce(jsonb_agg(team_id order by team_id) filter (where side = 'home'), '[]'::jsonb),
          'away', coalesce(jsonb_agg(team_id order by team_id) filter (where side = 'away'), '[]'::jsonb)
        ) as sides
      from valid
      group by market, lid
    ),
    by_market as (
      select market, jsonb_object_agg(lid::text, sides) as leagues
      from by_league
      group by market
    )
    select
      (select count(*)::int from valid),
      (select jsonb_object_agg(market, leagues) from by_market),
      (select jsonb_agg(jsonb_build_object(
        'lid', lid, 'market', market, 'team_id', team_id, 'side', side, 'team_name', team_name,
        'seasons', seasons, 'matches', matches, 'signals', signals, 'wins', wins, 'losses', losses, 'voids', voids,
        'net', net, 'profit', profit, 'yield', yield
      ) order by market, lid, side, team_id) from valid)
    into matched_count, new_selection, evidence;

    if matched_count <> expected_count or new_selection is null then
      raise exception 'Algún equipo seleccionado no cumple los umbrales o está fuera de las ligas confirmadas. Ejecuta de nuevo el backtesting.';
    end if;
  end if;

  -- Serialize with scanner & Telegram dispatch using the canonical advisory locks.
  perform pg_advisory_xact_lock(712092);
  perform pg_advisory_xact_lock(712093);

  select * into b from public.sc_bots
  where id = target and owner = uid and deleted_at is null
  for update;
  if not found then
    raise insufficient_privilege;
  end if;

  current_status := scanner.bt_team_scope_status(b);
  if expected_revision <> (current_status->>'revision')::bigint then
    raise exception 'La selección de equipos cambió. Actualiza el bot.';
  end if;

  if operation = 'apply' then
    if not (current_status->>'permitted')::boolean then
      raise insufficient_privilege;
    end if;
    if signature is distinct from current_status->>'signature' then
      raise exception 'El bot cambió. Ejecuta de nuevo el backtesting.';
    end if;
    if not (current_status->>'has_league_scope')::boolean
       or expected_league_revision <> (current_status->>'current_league_revision')::bigint then
      raise exception 'La selección de ligas cambió. Actualiza el backtesting antes de guardar equipos.';
    end if;

    insert into scanner.bt_team_scope(
      bot, enabled, match_mode, selection, source, rules_signature, league_revision, version, revision, updated_at
    )
    values (
      target, true, match_mode, new_selection,
      jsonb_build_object(
        'version', 1,
        'match_mode', match_mode,
        'first_day', first_day,
        'last_day', last_day,
        'house', report->'house',
        'min_sample', min_sample,
        'min_profit', min_profit,
        'min_yield', min_yield,
        'snapshot', snapshot,
        'team_snapshot', team_snapshot,
        'league_revision', expected_league_revision,
        'model', b.model,
        'poisson_window', coalesce(b.poisson_window, 0),
        'coverage', report->'team_report'->'coverage',
        'groups', evidence
      ),
      scanner.bt_team_rules_signature(b),
      expected_league_revision,
      1, 1, clock_timestamp()
    )
    on conflict (bot) do update set
      enabled = true,
      match_mode = excluded.match_mode,
      selection = excluded.selection,
      source = excluded.source,
      rules_signature = excluded.rules_signature,
      league_revision = excluded.league_revision,
      version = excluded.version,
      revision = scanner.bt_team_scope.revision + 1,
      updated_at = clock_timestamp();

    update scanner.alerts a set state = 'expired'
    from public.sc_games g
    where a.bot = target and a.state = 'queued' and g.id = a.fid
      and not scanner.bt_team_scope_match(b, g.lid, a.market, g.h, g.a);
    get diagnostics paused_alerts = row_count;
  else
    -- Reset ONLY team scope; preserve scanner.bt_league_scope, rules, and history intact.
    insert into scanner.bt_team_scope(
      bot, enabled, match_mode, selection, source, rules_signature, league_revision, version, revision, updated_at
    )
    values (target, false, null, null, null, null, null, 1, 1, clock_timestamp())
    on conflict (bot) do update set
      enabled = false,
      match_mode = null,
      selection = null,
      source = null,
      rules_signature = null,
      league_revision = null,
      revision = scanner.bt_team_scope.revision + 1,
      updated_at = clock_timestamp();
  end if;

  return scanner.bt_team_scope_status(b) || jsonb_build_object('expired_unsent', paused_alerts);
end
$function$;

revoke all on function public.sc_bt_team_scope(uuid,text,date,date,text,text,text,text,bigint,bigint,text,jsonb,integer,numeric,numeric) from public, anon, authenticated;
grant execute on function public.sc_bt_team_scope(uuid,text,date,date,text,text,text,text,bigint,bigint,text,jsonb,integer,numeric,numeric) to authenticated;

-- 9. Canonical server-side enforcement across scanner, possibles, queue trigger, dispatch, and league scope updates.
select pg_temp.ts_patch(
  'scanner.scan()',
  $old$select id,lid,kick,probs,$old$,
  $new$select id,lid,h,a,kick,probs,$new$
);

select pg_temp.ts_patch(
  'scanner.scan()',
  $old$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))$old$,
  $new$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))
and scanner.bt_team_scope_match(b,r.lid,r.market,src.h,src.a)$new$
);

select pg_temp.ts_patch(
  'scanner.scan_poisson_windows(timestamp with time zone)',
  $old$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))$old$,
  $new$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and scanner.bt_team_scope_match(b, r.lid, r.market, src.h, src.a)$new$
);

select pg_temp.ts_patch(
  'public.sc_bot_possibles(uuid)',
  $old$select g.id, g.lid, g.home, g.away, g.kick, g.hn, g.an,$old$,
  $new$select g.id, g.lid, g.h, g.a, g.home, g.away, g.kick, g.hn, g.an,$new$
);

select pg_temp.ts_patch(
  'public.sc_bot_possibles(uuid)',
  $old$select g.id, g.lid, g.home, g.away, g.kick,
      case when b.model='table_poisson_v1'$old$,
  $new$select g.id, g.lid, g.h, g.a, g.home, g.away, g.kick,
      case when b.model='table_poisson_v1'$new$
);

select pg_temp.ts_patch(
  'public.sc_bot_possibles(uuid)',
  $old$select id,lid,home,away,kick,hn,an,model_probs from boards_window$old$,
  $new$select id,lid,h,a,home,away,kick,hn,an,model_probs from boards_window$new$
);

select pg_temp.ts_patch(
  'public.sc_bot_possibles(uuid)',
  $old$select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot$old$,
  $new$select g.id, g.lid, g.h, g.a, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot$new$
);

select pg_temp.ts_patch(
  'public.sc_bot_possibles(uuid)',
  $old$select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot$old$,
  $new$select g.id, g.lid, g.h, g.a, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot$new$
);

select pg_temp.ts_patch(
  'public.sc_bot_possibles(uuid)',
  $old$and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))$old$,
  $new$and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and scanner.bt_team_scope_match(b, r.lid, r.market, r.h, r.a)$new$
);

select pg_temp.ts_patch(
  'scanner.filter_league_queue()',
  $old$(g.lid=any(b.muted_leagues) or scanner.yield_silent(b,g.lid,new.model))$old$,
  $new$(g.lid=any(b.muted_leagues) or scanner.yield_silent(b,g.lid,new.model) or not scanner.bt_team_scope_match(b,g.lid,new.market,g.h,g.a))$new$
);

select pg_temp.ts_patch(
  'public.sc_telegram(text,text,bigint,bigint,integer)',
  $old$update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);$old$,
  $new$update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and not scanner.bt_team_scope_match(b,g.lid,a.market,g.h,g.a);$new$
);

select pg_temp.ts_patch(
  'public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)',
  $old$paused_alerts int:=0;$old$,
  $new$paused_alerts int:=0; paused_team_alerts int:=0;$new$
);

select pg_temp.ts_patch(
  'public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)',
  $old$return scanner.bt_scope_status(b)||jsonb_build_object('expired_unsent',paused_alerts);$old$,
  $new$update scanner.alerts a set state='expired' from public.sc_games g where a.bot=target and a.state='queued' and g.id=a.fid and not scanner.bt_team_scope_match(b,g.lid,a.market,g.h,g.a);
 get diagnostics paused_team_alerts=row_count;
 paused_alerts:=paused_alerts+paused_team_alerts;
 return scanner.bt_scope_status(b)||jsonb_build_object('expired_unsent',paused_alerts);$new$
);

drop function pg_temp.ts_patch(regprocedure, text, text);
notify pgrst, 'reload schema';
commit;
