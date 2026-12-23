create or replace function scanner.copilot_supervisor_assess()
returns trigger language plpgsql security definer set search_path='' as $$
declare p public.sc_picks%rowtype; live scanner.live_paper_picks%rowtype; sig text; a numeric[]; h jsonb; issue text; src record; age_secs numeric; provider_state text; original text:=new.decision;
begin
 if new.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then return new;end if;
 if new.modality='prematch' then
  select * into p from public.sc_picks where bot::text=new.bot_key and fid=new.fid and market=new.selection and entry_kick=new.kick
    and rules->>'model'=new.model order by created desc limit 1;
  if not found then return new;end if;
  sig:=scanner.copilot_strategy_signature(p.rules);
  select array_agg(profit order by signal_at desc,fid desc) into a from (
   select profit,signal_at,fid from scanner.copilot_supervisor_evidence
   where bot_key=new.bot_key and lid=new.lid and selection=new.selection and model=new.model and signature=sig
    and known_at<new.signal_at and signal_at<new.signal_at and fid<>new.fid
   order by signal_at desc,fid desc limit 100) x;
  if p.price is null or p.price<=1 or p.prob is null or p.prob<0 or p.prob>1 then issue:='invalid_quote';
  elsif p.seen is null or p.seen>new.signal_at+interval '5 seconds' or p.seen<new.signal_at-interval '6 hours' then issue:='stale_quote';end if;
  age_secs:=extract(epoch from new.signal_at-p.seen);
  select o.provider_checked,o.provider_updated_at,o.finished into src from scanner.odds_checks o
   where o.fid=p.fid and o.kickoff=p.entry_kick and o.finished=p.seen and o.error is null limit 1;
  if found then
   provider_state:=case when src.provider_checked then 'verified' else 'capture_only' end;
   if issue is null and not scanner.odds_source_usable(src.provider_checked,src.provider_updated_at,src.finished,new.signal_at) then issue:='stale_quote';end if;
  else provider_state:='not_available';end if;
 elsif new.modality='live' then
  select * into live from scanner.live_paper_picks lp where 'omg:'||lp.period||':'||lp.model=new.bot_key and lp.fid=new.fid and lp.kick=new.kick and lp.model=new.model;
  if not found then return new;end if;
  sig:=scanner.copilot_live_signature(live.period,live.model,live.min_ev,live.minute_min_at,live.minute_max_at,live.price_min_at,live.price_max_at,live.min_probability_at);
  select array_agg(profit order by signal_at desc,fid desc) into a from (
   select profit,signal_at,fid from scanner.copilot_supervisor_live_evidence
   where bot_key=new.bot_key and lid=new.lid and selection=new.selection and model=new.model and signature=sig
    and known_at<new.signal_at and signal_at<new.signal_at and fid<>new.fid
   order by signal_at desc,fid desc limit 100) x;
  if live.price is null or live.price<=1 or live.probability is null or live.probability<0 or live.probability>1 then issue:='invalid_quote';
  elsif live.provider_at is null or live.provider_at>new.signal_at+interval '5 seconds' or live.provider_at<new.signal_at-interval '90 seconds' then issue:='stale_quote';end if;
  age_secs:=extract(epoch from new.signal_at-live.provider_at);provider_state:=case when live.provider_at is null then 'not_available' else 'verified' end;
 else return new;end if;
 h:=scanner.copilot_supervisor_health(a);
 new.supervisor:=jsonb_build_object('version',1,'original_decision',original,'health',h,'quality',coalesce(issue,'checked'),'quote_age_seconds',age_secs,'provider_state',provider_state);
 if original='candidate' then
  if issue is not null then new.decision:='watch';new.reason:=issue;
  elsif h->>'state'='deteriorated' then new.decision:='negative';new.reason:='operational_deterioration';end if;
 end if;
 return new;
exception when others then
 new.supervisor:=jsonb_build_object('version',1,'quality','assessment_unavailable','original_decision',original);
 -- If the new supervisor fails, preserve the original verdict; don't even interrupt pick generation.
 raise warning 'Copilot supervisor skipped: %',sqlstate;
 return new;
end $$;

create or replace function scanner.refresh_copilot_supervisor()
returns void language plpgsql set search_path='' as $$
declare result jsonb; asof timestamptz:=clock_timestamp();
begin
 if not pg_try_advisory_xact_lock(714096) then return;end if;
 with ev as materialized (
  select * from scanner.copilot_supervisor_current where known_at<asof and signal_at<asof
 ), group_metrics as (
  select modality,bot_key,bot_label,lid,selection,model,signature,count(*) n,sum(profit) profit,100*avg(profit) yield_pct,
   avg(clv) clv_avg,count(clv) clv_n,100*avg(prob) predicted_pct,
   100*avg((profit>0)::int) actual_pct,avg(power(prob-(profit>0)::int,2)) brier,
   scanner.copilot_supervisor_health(array_agg(profit order by signal_at desc,fid desc)) health
  from ev group by modality,bot_key,bot_label,lid,selection,model,signature
 ), fixture_times as (
  select distinct modality,lid,selection,fid,kick from ev
 ), cutoffs as (
  select modality,lid,selection,percentile_disc(0.7) within group(order by kick) as cutoff from fixture_times group by 1,2,3
 ), split as (
  select e.modality,e.lid,e.selection,e.bot_key,e.bot_label,e.model,e.signature,c.cutoff,
   count(*) filter(where e.kick<c.cutoff) train_n,count(*) filter(where e.kick>=c.cutoff) test_n,
   100*avg(e.profit) filter(where e.kick<c.cutoff) train_yield,100*avg(e.profit) filter(where e.kick>=c.cutoff) test_yield,
   100*(avg(e.profit) filter(where e.kick<c.cutoff)-1.96*stddev_samp(e.profit) filter(where e.kick<c.cutoff)/sqrt(nullif(count(*) filter(where e.kick<c.cutoff),0)::numeric)) train_lower,
   100*(avg(e.profit) filter(where e.kick>=c.cutoff)-1.96*stddev_samp(e.profit) filter(where e.kick>=c.cutoff)/sqrt(nullif(count(*) filter(where e.kick>=c.cutoff),0)::numeric)) test_lower
  from ev e join cutoffs c using(modality,lid,selection)
  group by e.modality,e.lid,e.selection,e.bot_key,e.bot_label,e.model,e.signature,c.cutoff
 ), ranked as (
  select s.*,row_number() over(partition by modality,lid,selection order by train_lower desc nulls last,bot_key,model) train_rank
  from split s where train_n>=30 and train_yield>=3 and train_lower>0
 ), lab as (
  select r.*,case when test_n<30 then 'insufficient' when test_yield>=3 and test_lower>0 then 'paper_candidate' else 'not_confirmed' end verdict
  from ranked r where train_rank=1
 ), pending_signals as (
  select p.fid,p.entry_kick kick,p.market selection,b.id::text bot_key,p.rules->>'model' model,p.prob
  from public.sc_picks p join public.sc_bots b on b.id=p.bot join public.sc_games g on g.id=p.fid and g.kick=p.entry_kick
  where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b.active and b.deleted_at is null and p.eval_state='eligible'
  and g.status='NS' and g.kick>asof
 ), exposure as (
  select p.fid,p.kick,p.selection,count(distinct bot_key) overlapping_bots,count(distinct model) models,100*(max(prob)-min(prob)) probability_spread
  from pending_signals p group by p.fid,p.kick,p.selection having count(distinct bot_key)>1
 ), match_exposure as (
  select fid,kick,count(*) signals,count(distinct bot_key) bots,count(distinct selection) selections,count(distinct model) models
  from pending_signals group by fid,kick having count(distinct bot_key)>1 or count(distinct selection)>1
 ), repeat_checks as (
  select count(*) n from (
   select ts,lag(ts) over(partition by path order by ts,id) prior from scanner.log
   where ts>asof-interval '24 hours' and (path like 'fixtures?%' or path like 'odds?fixture=%')
  ) x where ts-prior<interval '10 seconds'
 ), modality_stats as (
  select modality,count(*) groups,sum(n) signals,count(*) filter(where health->>'state'='deteriorated') deteriorated,
  count(*) filter(where health->>'state'='warning') warning,count(*) filter(where health->>'state'='insufficient') insufficient
  from group_metrics group by modality
 ), api_counts as (
  select case when path like 'fixtures?league=%' then 'Actualización ligas'
  when path like 'fixtures%' then 'Partidos y marcadores' when path like 'odds%' then 'Cuotas prepartido'
  when path like 'research:live:odds%' then 'Cuotas live' when path like 'research:live:stats%' then 'Estadísticas live'
  when path like 'research:live:results%' then 'Resultados live' when path like 'research:%' then 'Investigación live'
  when path like 'leagues%' then 'Catálogo de ligas' else 'Otros procesos' end category,count(*) n
  from scanner.log where ts>asof-interval '24 hours' group by 1
  union all select 'Estadísticas de partidos',count(*) from scanner.match_stat_calls where ts>asof-interval '24 hours'
 )
 select jsonb_build_object(
  'group_count',(select count(*) from group_metrics),'signal_count',(select count(*) from ev),
 'modality_stats',(select coalesce(jsonb_object_agg(m.modality,to_jsonb(m)-'modality'),'{}'::jsonb) from modality_stats m),
  'groups',(select coalesce(jsonb_agg(to_jsonb(x) order by x.n desc,x.bot_label),'[]'::jsonb) from
   (select m.*,coalesce(l.name,m.lid::text) league from group_metrics m left join public.sc_leagues l on l.id=m.lid order by m.n desc,m.bot_label limit 400) x),
  'lab',(select coalesce(jsonb_agg(to_jsonb(x) order by x.train_lower desc),'[]'::jsonb) from
   (select r.*,coalesce(l.name,r.lid::text) league from lab r left join public.sc_leagues l on l.id=r.lid order by r.train_lower desc limit 100) x),
  'lab_tested',(select count(*) from split),
  'overlap_count',(select count(*) from exposure),
  'overlap',(select coalesce(jsonb_agg(to_jsonb(x) order by x.overlapping_bots desc,x.kick),'[]'::jsonb) from
   (select e.*,g.home,g.away from exposure e join public.sc_games g on g.id=e.fid and g.kick=e.kick order by e.overlapping_bots desc,e.kick limit 30) x),
  'match_overlap_count',(select count(*) from match_exposure),
  'match_overlap',(select coalesce(jsonb_agg(to_jsonb(x) order by x.signals desc,x.kick),'[]'::jsonb) from
   (select e.*,g.home,g.away from match_exposure e join public.sc_games g on g.id=e.fid and g.kick=e.kick order by e.signals desc,e.kick limit 30) x),
  'rapid_repeats',(select n from repeat_checks),
  'api',(select coalesce(jsonb_agg(to_jsonb(a) order by a.n desc),'[]'::jsonb) from api_counts a),
  'quota',(select jsonb_build_object('used',u.used,'daily_limit',u.daily_limit,'checked_at',u.checked_at) from scanner.api_football_usage u where singleton)
 ) into result;
 insert into scanner.copilot_supervisor_snapshot values(true,asof,result)
 on conflict(singleton) do update set checked_at=excluded.checked_at,payload=excluded.payload;
end $$;


select scanner.refresh_copilot_supervisor();