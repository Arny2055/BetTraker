-- Proposal only; depends on precision-fixtures.sql. No external calls or writes.
create function public.sc_precision_recorded(p_league integer,p_last_season integer,p_book text default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare fixtures jsonb; output jsonb;
begin
 if scanner.verified_account() is null or (public.sc_capacity()->>'manage_accounts') is distinct from 'true' then
  raise insufficient_privilege;
 end if;
 if p_book is not null and (length(p_book)>120 or btrim(p_book)='') then
  raise exception 'Invalid bookmaker' using errcode='22023';
 end if;
 fixtures:=public.sc_precision_fixtures(p_league,p_last_season);
 with base as materialized (
  select g.*,count(*) over(partition by kick,h,a) calendar_count
  from jsonb_to_recordset(fixtures->'rows') g(id integer,season integer,kick timestamptz,status text,h integer,a integer,hg integer,ag integer)
  where season between p_last_season-2 and p_last_season
 ), matched as (
  select g.id,g.season,g.kick,g.status,g.h,g.a,g.hg,g.ag,p_league lid,c.requested,c.finished,
   c.model_snapshot->'at' as "at",c.model_snapshot->'data_policy' policy,c.model_snapshot->'engine' engine,
   c.model_snapshot->'home' snapshot_home,c.model_snapshot->'away' snapshot_away,
   c.model_snapshot->'season' snapshot_season,c.model_snapshot->'lid' snapshot_league,
   c.model_snapshot->'home_n' home_n,c.model_snapshot->'away_n' away_n,
   jsonb_build_object(
    'geo',jsonb_build_object('p',c.probabilities),
    'force',jsonb_build_object('p',c.model_snapshot#>'{force_poisson_v1,probabilities}'),
    'maher',jsonb_build_object('p',c.model_snapshot#>'{maher_poisson_v1,probabilities}','trained',c.model_snapshot#>'{maher_poisson_v1,trained_at}'),
    'dixon',jsonb_build_object('p',c.model_snapshot#>'{dixon_coles_poisson_v1,probabilities}','trained',c.model_snapshot#>'{dixon_coles_poisson_v1,trained_at}'),
    'cmp',jsonb_build_object('p',c.model_snapshot#>'{cmp_poisson_v1,probabilities}','trained',c.model_snapshot#>'{cmp_poisson_v1,trained_at}'),
    'consensus',jsonb_build_object('p',c.model_snapshot#>'{consensus_v1,probabilities}','trained',c.model_snapshot#>'{consensus_v1,trained_at}')) models,
   case when p_book is not null then c.book_prices->p_book end prices
  from base g left join lateral (
   select o.requested,o.finished,o.model_snapshot,o.probabilities,o.book_prices
   from scanner.odds_checks o
   where o.fid=g.id and o.kickoff=g.kick and o.error is null
    and o.requested>=g.kick-interval '4 hours' and o.finished>=o.requested
    and o.finished<=g.kick-interval '2 hours'
    and jsonb_typeof(o.model_snapshot)='object'
   order by abs(extract(epoch from (o.finished-(g.kick-interval '3 hours')))),o.finished,o.minutes_before
   limit 1
  ) c on true
  where g.calendar_count=1
 )
 select jsonb_build_object('rows',coalesce(jsonb_agg(to_jsonb(m) order by m.kick,m.id),'[]'::jsonb),'conflicts',fixtures->'conflicts') into output from matched m;
 return output;
end $$;
revoke all on function public.sc_precision_recorded(integer,integer,text) from public,anon,authenticated;
grant execute on function public.sc_precision_recorded(integer,integer,text) to authenticated;
