-- #127: read-only replacement of #126, not a new model. Apply only after authorization.
-- Reuse the current model's canonical FT selection; separate descriptive venue
-- means from the unique-fixture rolling league pool used by Geo/Force.
begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';

-- Do not accidentally create a new public RPC (or run against incomplete prerequisites).
do $guard$
begin
  if to_regprocedure('public.sc_league_tables(integer)') is null
     or to_regprocedure('scanner.window_training_games(integer,timestamptz)') is null then
    raise exception 'League tables or canonical window selection missing';
  end if;
end
$guard$;

create or replace function public.sc_league_tables(p_lid integer)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_season integer;
  v_name text;
  v_country text;
  v_as_of timestamptz := now();
  v_tables jsonb;
begin
  if p_lid is null or p_lid <= 0 then
    return null;
  end if;

  select l.season, l.name, l.country
  into v_season, v_name, v_country
  from public.sc_leagues l
  where l.id = p_lid and l.active and l.season is not null;
  if not found then
    return null;
  end if;

  with active_teams as materialized (
    select distinct on (team_id) team_id, team_name
    from (
      select g.h as team_id, g.home as team_name, g.kick, g.id
      from public.sc_games g
      where g.lid = p_lid and g.season = v_season and g.h > 0
      union all
      select g.a as team_id, g.away as team_name, g.kick, g.id
      from public.sc_games g
      where g.lid = p_lid and g.season = v_season and g.a > 0
    ) s
    order by team_id, kick desc, id desc
  ),
  eligible as materialized (
    select * from scanner.window_training_games(p_lid, v_as_of)
  ),
  venue_games as materialized (
    select 'home'::text as side, f.h as team_id, f.season, f.id, f.hg as gf, f.ag as ga,
      f.hg, f.ag, row_number() over (partition by f.h order by f.kick desc, f.id desc) as rn
    from eligible f join active_teams t on t.team_id = f.h
    union all
    select 'away'::text as side, f.a as team_id, f.season, f.id, f.ag as gf, f.hg as ga,
      f.hg, f.ag, row_number() over (partition by f.a order by f.kick desc, f.id desc) as rn
    from eligible f join active_teams t on t.team_id = f.a
  ),
  windows(wkey, lim) as (
    values ('season'::text, 0), ('5'::text, 5), ('10'::text, 10), ('15'::text, 15)
  ),
  sides(side) as (values ('home'::text), ('away'::text)),
  selected as materialized (
    select w.wkey, v.*
    from windows w join venue_games v
      on (w.lim = 0 and v.season = v_season) or (w.lim > 0 and v.rn <= w.lim)
  ),
  team_stats as (
    select w.wkey, w.lim, s.side, t.team_id as id, t.team_name as name,
      count(v.id)::int as gp,
      count(*) filter (where v.gf > v.ga)::int as w,
      count(*) filter (where v.gf = v.ga)::int as d,
      count(*) filter (where v.gf < v.ga)::int as l,
      coalesce(sum(v.gf), 0)::int as gf,
      coalesce(sum(v.ga), 0)::int as ga,
      coalesce(sum(v.gf - v.ga), 0)::int as gd,
      (3 * count(*) filter (where v.gf > v.ga) + count(*) filter (where v.gf = v.ga))::int as pts,
      round((3 * count(*) filter (where v.gf > v.ga) + count(*) filter (where v.gf = v.ga))::numeric
          / nullif(count(v.id), 0), 2) as ppg
    from windows w cross join sides s cross join active_teams t
    left join selected v on v.wkey = w.wkey and v.side = s.side and v.team_id = t.team_id
    group by w.wkey, w.lim, s.side, t.team_id, t.team_name
  ),
  by_side as (
    select ts.wkey, ts.side, jsonb_build_object(
      'summary', jsonb_build_object(
        'teams', count(*)::int,
        'teams_with_results', count(*) filter (where ts.gp > 0)::int,
        'complete_teams', case when max(ts.lim) > 0
          then count(*) filter (where ts.gp = ts.lim)::int else null end,
        'gp', coalesce(sum(ts.gp), 0)::int,
        'gf', coalesce(sum(ts.gf), 0)::int,
        'ga', coalesce(sum(ts.ga), 0)::int,
        'avg_gf', round(sum(ts.gf)::numeric / nullif(sum(ts.gp), 0), 3),
        'avg_ga', round(sum(ts.ga)::numeric / nullif(sum(ts.gp), 0), 3)
      ),
      'rows', jsonb_agg(jsonb_build_object(
        'id', ts.id, 'name', ts.name, 'gp', ts.gp, 'w', ts.w, 'd', ts.d, 'l', ts.l,
        'gf', ts.gf, 'ga', ts.ga, 'gd', ts.gd, 'pts', ts.pts, 'ppg', ts.ppg
      ) order by (ts.gp > 0) desc, ts.pts desc, ts.gd desc, ts.gf desc, ts.ppg desc nulls last, ts.name asc, ts.id asc)
    ) as payload
    from team_stats ts group by ts.wkey, ts.side
  ),
  by_win as (
    select wkey, jsonb_object_agg(side, payload) as side_map
    from by_side group by wkey
  ),
  -- A match contributes once, even if it is in both teams' venue samples.
  -- Mirrors lg_pool in scanner.poisson_window_fixture at the current cutoff.
  pool_unique as (
    select distinct wkey, id, hg, ag from selected where wkey <> 'season'
  ),
  pool_stats as (
    select wkey, jsonb_build_object(
      'games', count(*)::int, 'mu_home', avg(hg)::float8, 'mu_away', avg(ag)::float8
    ) as payload
    from pool_unique group by wkey
  )
  select coalesce(jsonb_object_agg(b.wkey, b.side_map ||
    case when b.wkey <> 'season' then jsonb_build_object('model_pool',
      coalesce(p.payload, jsonb_build_object('games', 0, 'mu_home', null, 'mu_away', null)))
    else '{}'::jsonb end), '{}'::jsonb)
  into v_tables
  from by_win b left join pool_stats p on p.wkey = b.wkey;

  return jsonb_build_object('lid', p_lid, 'season', v_season, 'name', v_name,
    'country', v_country, 'as_of', v_as_of, 'tables', v_tables);
end
$function$;

-- CREATE OR REPLACE retains the existing owner and ACL; no GRANT/REVOKE.
notify pgrst, 'reload schema';
commit;
