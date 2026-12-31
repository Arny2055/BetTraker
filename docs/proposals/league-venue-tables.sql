-- Issue #125: Read-only RPC public.sc_league_tables(p_lid integer).
-- Proposal artifact (Fase A). Do NOT apply to production without explicit owner authorization.
-- Returns Home (local) and Away (visitante) standings tables for an active league across:
--   * 'season' (current season)
--   * '5', '10', '15' (last 5 / 10 / 15 venue FT matches per active team, crossing into
--     scanner.prev_season_fixtures when needed)
-- Columns per team: id, name, gp, w, d, l, gf, ga, gd, pts, ppg.
-- Summary per table: teams, gp, gf, ga, avg_gf, avg_ga (auditable base for Poisson calculations).
-- 0 extra API-Football calls, 0 new storage tables.

begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';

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
  v_has_prev boolean := to_regclass('scanner.prev_season_fixtures') is not null;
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

  if v_has_prev then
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
    raw_union as materialized (
      select g.id, g.season, g.kick, g.status, g.h, g.a, g.hg, g.ag
      from public.sc_games g
      where g.lid = p_lid
      union
      select p.id, p.season, p.kick, p.status, p.h, p.a, p.hg, p.ag
      from scanner.prev_season_fixtures p
      where p.lid = p_lid
    ),
    conflict_ids as (
      select r.id from raw_union r group by r.id having count(*) > 1
    ),
    ft_clean as materialized (
      select r.id, r.season, r.kick, r.h, r.a, r.hg, r.ag
      from raw_union r
      where not exists (select 1 from conflict_ids c where c.id = r.id)
        and r.status = 'FT'
        and r.id > 0 and r.season is not null
        and r.h > 0 and r.a > 0 and r.h <> r.a
        and r.hg between 0 and 30 and r.ag between 0 and 30
        and r.kick <= v_as_of - interval '90 minutes'
    ),
    dup_calendar as (
      select fc.season, fc.h, fc.a, fc.kick
      from ft_clean fc
      group by fc.season, fc.h, fc.a, fc.kick
      having count(*) > 1
    ),
    ft as materialized (
      select fc.id, fc.season, fc.kick, fc.h, fc.a, fc.hg, fc.ag
      from ft_clean fc
      where not exists (
        select 1 from dup_calendar dc
        where dc.season = fc.season and dc.h = fc.h and dc.a = fc.a and dc.kick = fc.kick
      )
    ),
    venue_games as materialized (
      select 'home'::text as side, f.h as team_id, f.season, f.kick, f.id, f.hg as gf, f.ag as ga,
        row_number() over (partition by f.h order by f.kick desc, f.id desc) as rn
      from ft f
      join active_teams t on t.team_id = f.h
      union all
      select 'away'::text as side, f.a as team_id, f.season, f.kick, f.id, f.ag as gf, f.hg as ga,
        row_number() over (partition by f.a order by f.kick desc, f.id desc) as rn
      from ft f
      join active_teams t on t.team_id = f.a
    ),
    windows(wkey, lim) as (
      values ('season'::text, 0), ('5'::text, 5), ('10'::text, 10), ('15'::text, 15)
    ),
    sides(side) as (
      values ('home'::text), ('away'::text)
    ),
    team_stats as (
      select
        w.wkey,
        s.side,
        t.team_id as id,
        t.team_name as name,
        count(v.id)::int as gp,
        count(*) filter (where v.gf > v.ga)::int as w,
        count(*) filter (where v.gf = v.ga)::int as d,
        count(*) filter (where v.gf < v.ga)::int as l,
        coalesce(sum(v.gf), 0)::int as gf,
        coalesce(sum(v.ga), 0)::int as ga,
        coalesce(sum(v.gf - v.ga), 0)::int as gd,
        (3 * count(*) filter (where v.gf > v.ga) + count(*) filter (where v.gf = v.ga))::int as pts,
        case
          when count(v.id) > 0
          then round((3 * count(*) filter (where v.gf > v.ga) + count(*) filter (where v.gf = v.ga))::numeric / count(v.id), 2)
          else 0::numeric
        end as ppg
      from windows w
      cross join sides s
      cross join active_teams t
      left join venue_games v
        on v.side = s.side
       and v.team_id = t.team_id
       and (
         (w.lim = 0 and v.season = v_season)
         or (w.lim > 0 and v.rn <= w.lim)
       )
      group by w.wkey, s.side, t.team_id, t.team_name
    ),
    by_side as (
      select
        ts.wkey,
        ts.side,
        jsonb_build_object(
          'summary', jsonb_build_object(
            'teams', count(*)::int,
            'gp', coalesce(sum(ts.gp), 0)::int,
            'gf', coalesce(sum(ts.gf), 0)::int,
            'ga', coalesce(sum(ts.ga), 0)::int,
            'avg_gf', case when sum(ts.gp) > 0 then round(sum(ts.gf)::numeric / sum(ts.gp), 3) else null end,
            'avg_ga', case when sum(ts.gp) > 0 then round(sum(ts.ga)::numeric / sum(ts.gp), 3) else null end
          ),
          'rows', coalesce(
            jsonb_agg(
              jsonb_build_object(
                'id', ts.id,
                'name', ts.name,
                'gp', ts.gp,
                'w', ts.w,
                'd', ts.d,
                'l', ts.l,
                'gf', ts.gf,
                'ga', ts.ga,
                'gd', ts.gd,
                'pts', ts.pts,
                'ppg', ts.ppg
              )
              order by ts.pts desc, ts.gd desc, ts.gf desc, ts.ppg desc, ts.name asc
            ),
            '[]'::jsonb
          )
        ) as payload
      from team_stats ts
      group by ts.wkey, ts.side
    ),
    by_win as (
      select wkey, jsonb_object_agg(side, payload) as side_map
      from by_side
      group by wkey
    )
    select coalesce(jsonb_object_agg(wkey, side_map), '{}'::jsonb)
    into v_tables
    from by_win;
  else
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
    ft_clean as materialized (
      select g.id, g.season, g.kick, g.h, g.a, g.hg, g.ag
      from public.sc_games g
      where g.lid = p_lid
        and g.status = 'FT'
        and g.id > 0 and g.season is not null
        and g.h > 0 and g.a > 0 and g.h <> g.a
        and g.hg between 0 and 30 and g.ag between 0 and 30
        and g.kick <= v_as_of - interval '90 minutes'
    ),
    dup_calendar as (
      select fc.season, fc.h, fc.a, fc.kick
      from ft_clean fc
      group by fc.season, fc.h, fc.a, fc.kick
      having count(*) > 1
    ),
    ft as materialized (
      select fc.id, fc.season, fc.kick, fc.h, fc.a, fc.hg, fc.ag
      from ft_clean fc
      where not exists (
        select 1 from dup_calendar dc
        where dc.season = fc.season and dc.h = fc.h and dc.a = fc.a and dc.kick = fc.kick
      )
    ),
    venue_games as materialized (
      select 'home'::text as side, f.h as team_id, f.season, f.kick, f.id, f.hg as gf, f.ag as ga,
        row_number() over (partition by f.h order by f.kick desc, f.id desc) as rn
      from ft f
      join active_teams t on t.team_id = f.h
      union all
      select 'away'::text as side, f.a as team_id, f.season, f.kick, f.id, f.ag as gf, f.hg as ga,
        row_number() over (partition by f.a order by f.kick desc, f.id desc) as rn
      from ft f
      join active_teams t on t.team_id = f.a
    ),
    windows(wkey, lim) as (
      values ('season'::text, 0), ('5'::text, 5), ('10'::text, 10), ('15'::text, 15)
    ),
    sides(side) as (
      values ('home'::text), ('away'::text)
    ),
    team_stats as (
      select
        w.wkey,
        s.side,
        t.team_id as id,
        t.team_name as name,
        count(v.id)::int as gp,
        count(*) filter (where v.gf > v.ga)::int as w,
        count(*) filter (where v.gf = v.ga)::int as d,
        count(*) filter (where v.gf < v.ga)::int as l,
        coalesce(sum(v.gf), 0)::int as gf,
        coalesce(sum(v.ga), 0)::int as ga,
        coalesce(sum(v.gf - v.ga), 0)::int as gd,
        (3 * count(*) filter (where v.gf > v.ga) + count(*) filter (where v.gf = v.ga))::int as pts,
        case
          when count(v.id) > 0
          then round((3 * count(*) filter (where v.gf > v.ga) + count(*) filter (where v.gf = v.ga))::numeric / count(v.id), 2)
          else 0::numeric
        end as ppg
      from windows w
      cross join sides s
      cross join active_teams t
      left join venue_games v
        on v.side = s.side
       and v.team_id = t.team_id
       and (
         (w.lim = 0 and v.season = v_season)
         or (w.lim > 0 and v.rn <= w.lim)
       )
      group by w.wkey, s.side, t.team_id, t.team_name
    ),
    by_side as (
      select
        ts.wkey,
        ts.side,
        jsonb_build_object(
          'summary', jsonb_build_object(
            'teams', count(*)::int,
            'gp', coalesce(sum(ts.gp), 0)::int,
            'gf', coalesce(sum(ts.gf), 0)::int,
            'ga', coalesce(sum(ts.ga), 0)::int,
            'avg_gf', case when sum(ts.gp) > 0 then round(sum(ts.gf)::numeric / sum(ts.gp), 3) else null end,
            'avg_ga', case when sum(ts.gp) > 0 then round(sum(ts.ga)::numeric / sum(ts.gp), 3) else null end
          ),
          'rows', coalesce(
            jsonb_agg(
              jsonb_build_object(
                'id', ts.id,
                'name', ts.name,
                'gp', ts.gp,
                'w', ts.w,
                'd', ts.d,
                'l', ts.l,
                'gf', ts.gf,
                'ga', ts.ga,
                'gd', ts.gd,
                'pts', ts.pts,
                'ppg', ts.ppg
              )
              order by ts.pts desc, ts.gd desc, ts.gf desc, ts.ppg desc, ts.name asc
            ),
            '[]'::jsonb
          )
        ) as payload
      from team_stats ts
      group by ts.wkey, ts.side
    ),
    by_win as (
      select wkey, jsonb_object_agg(side, payload) as side_map
      from by_side
      group by wkey
    )
    select coalesce(jsonb_object_agg(wkey, side_map), '{}'::jsonb)
    into v_tables
    from by_win;
  end if;

  return jsonb_build_object(
    'lid', p_lid,
    'season', v_season,
    'name', v_name,
    'country', v_country,
    'as_of', v_as_of,
    'tables', v_tables
  );
end
$function$;

revoke all on function public.sc_league_tables(integer) from public, anon;
grant execute on function public.sc_league_tables(integer) to authenticated;

notify pgrst, 'reload schema';
commit;
