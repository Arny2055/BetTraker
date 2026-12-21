-- Increase only the isolated live research budget; rolling 24 h.
-- 450 non-result maximum reserves 50 slots at full load for results.
-- Global daily and per-minute guards, quotas, roles, and claims unchanged.
CREATE OR REPLACE FUNCTION scanner.live_intelligence_budget(p_kind text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select (select count(*) from scanner.log where ts>now()-interval '24 hours')<5100
 and (select count(*) from scanner.log where ts>now()-interval '1 minute')<45
 and (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')+
 (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')<500
 and (p_kind='results' or (select count(*) from scanner.live_research_feed where kind<>'results' and claimed_at>now()-interval '24 hours')+
 (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')<450)
 and (p_kind not in ('odds','catalog') or (select count(*) from scanner.live_research_feed where kind in ('odds','catalog') and claimed_at>now()-interval '24 hours')<200)
 and (p_kind<>'stats' or (select count(*) from scanner.live_research_feed where kind='stats' and claimed_at>now()-interval '24 hours')<250)
 and not exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 and not exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 and not exists(select 1 from scanner.log where path='research:fixtures' and ts>now()-interval '60 minutes' and info in ('rate_limited','low_remaining'))
 and not exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null)
$function$;

CREATE OR REPLACE FUNCTION public.sc_live_research_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return jsonb_build_object('status','research','live_ready',false,'sample',(select count(*) from scanner.live_research_games where state='ready'),'invalid',(select count(*) from scanner.live_research_games where state='invalid'),'leagues',8,
 'fit',(select fit-'dynamic'-'time_only' from scanner.live_research_fits where version='dixon_robinson_minute_v1'),'validation',(select validation from scanner.live_research_fits where version='dixon_robinson_minute_v1'),
 'live_captures',(select count(*) from scanner.live_research_feed where kind='odds' and finished_at is not null and error is null),
 'recent_calls',(select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')+(select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours'),'limit',500,
 'catalog',(select coalesce(jsonb_agg(x),'[]'::jsonb) from scanner.live_research_feed d cross join lateral jsonb_array_elements(d.payload->'response') x where d.kind='catalog' and x->>'id' in ('24','25','49','69')),
 'intelligence',jsonb_build_object(
 'mode','owner_paper_pilots','active_leagues',(select count(*) from public.sc_leagues where active),'odds_limit',200,'stats_limit',250,
 'odds_calls',(select count(*) from scanner.live_research_feed where kind in ('odds','catalog') and claimed_at>now()-interval '24 hours'),
 'stats_calls',(select count(*) from scanner.live_research_feed where kind='stats' and claimed_at>now()-interval '24 hours'),
 'result_calls',(select count(*) from scanner.live_research_feed where kind='results' and claimed_at>now()-interval '24 hours'),
 'stats_samples',(select count(*) from scanner.live_intelligence_features),
 'xg_samples',(select count(*) from scanner.live_intelligence_features where xg_h is not null and xg_a is not null),
 'delta_samples',(select count(*) from scanner.live_intelligence_deltas where delta_xg_h is not null and delta_xg_a is not null),
 'quotes',(select count(*) from scanner.live_intelligence_samples where kind='odds' and availability='ok'),
 'no_offer',(select count(*) from scanner.live_intelligence_samples where kind='odds' and availability<>'ok'),
 'matched',(select count(*) from scanner.live_intelligence_quote_features),
 'settled_matches',(select count(distinct fid) from scanner.live_intelligence_samples where kind='stats' and result_state in ('won','lost')),
 'errors',(select count(*) from scanner.live_intelligence_ingestions where error is not null),
 'last_capture',(select max(captured_at) from scanner.live_intelligence_samples where availability='ok'),
 'periods',(select coalesce(jsonb_object_agg(period,to_jsonb(i)-'period'),'{}'::jsonb) from
  (select period,count(*) filter(where kind='stats' and availability='ok') stats_samples,
  count(distinct fid) filter(where kind='stats' and result_state in ('won','lost')) matches,
  count(*) filter(where kind='odds' and result_state in ('won','lost') and p_dynamic between 0 and 1 and p_time_only between 0 and 1) evaluated,
  avg(power(p_dynamic-(result_state='won')::int,2)) filter(where kind='odds' and result_state in ('won','lost') and p_dynamic between 0 and 1 and p_time_only between 0 and 1) brier_dynamic,
  avg(power(p_time_only-(result_state='won')::int,2)) filter(where kind='odds' and result_state in ('won','lost') and p_dynamic between 0 and 1 and p_time_only between 0 and 1) brier_time_only
  from scanner.live_intelligence_samples group by period) i)));
end $function$;
