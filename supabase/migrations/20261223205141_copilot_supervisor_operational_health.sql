
-- BETAGS Copilot Supervisor v1: confirmed operational evidence, independent of simulated seed.
create view scanner.copilot_supervisor_evidence with (security_invoker=true) as
select distinct on (b.id,p.fid,p.market,scanner.copilot_strategy_signature(p.rules))
 'prematch'::text modality,b.id::text bot_key,b.name bot_label,g.lid,p.market selection,p.rules->>'model' model,
 scanner.copilot_strategy_signature(p.rules) signature,p.fid,p.entry_kick kick,p.created signal_at,t.known_at,
 p.profit::numeric profit,p.prob::numeric prob,p.clv_pct::numeric clv
from public.sc_picks p join public.sc_bots b on b.id=p.bot
join public.sc_games g on g.id=p.fid and g.kick=p.entry_kick
join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>g.kick
where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b.deleted_at is null
 and p.eval_state='eligible' and p.profit<>0 and p.created<g.kick and g.status in ('FT','AET','PEN')
 and p.rules->>'model' is not null
order by b.id,p.fid,p.market,scanner.copilot_strategy_signature(p.rules),p.created,p.entry_kick;

create function scanner.copilot_live_signature(p_period text,p_model text,p_ev numeric,p_min integer,p_max integer,p_price_min numeric,p_price_max numeric,p_prob numeric)
returns text language sql immutable set search_path='' as $$
select md5(jsonb_build_array(p_period,p_model,trim_scale(p_ev),p_min,p_max,trim_scale(p_price_min),trim_scale(p_price_max),trim_scale(p_prob))::text)
$$;
create view scanner.copilot_supervisor_live_evidence with (security_invoker=true) as
select 'live'::text modality,'omg:'||p.period||':'||p.model bot_key,'One More Goal '||p.period bot_label,
 p.lid,'OMG '||p.period||' '||p.selection selection,p.model,
 scanner.copilot_live_signature(p.period,p.model,p.min_ev,p.minute_min_at,p.minute_max_at,p.price_min_at,p.price_max_at,p.min_probability_at) signature,
 p.fid,p.kick,p.recorded_at signal_at,p.settled_at known_at,p.profit/nullif(p.stake,0) profit,p.probability::numeric prob,null::numeric clv
from scanner.live_paper_picks p
join public.sc_games g on g.id=p.fid and g.kick=p.kick
where p.result_state in ('won','lost') and p.profit<>0 and p.stake>0 and p.settled_at>p.recorded_at and g.status in ('FT','AET','PEN');

create view scanner.copilot_supervisor_current with (security_invoker=true) as
select e.* from scanner.copilot_supervisor_evidence e join public.sc_bots b on b.id::text=e.bot_key
 and e.signature=scanner.copilot_strategy_signature(to_jsonb(b))
union all
select e.* from scanner.copilot_supervisor_live_evidence e join scanner.live_paper_bots b
 on e.bot_key='omg:'||b.period||':'||b.model and e.signature=scanner.copilot_live_signature(b.period,b.model,b.min_ev,b.minute_min,b.minute_max,b.price_min,b.price_max,b.min_probability);

-- Most recent 20 confirmed operational picks vs the previous 30–80. No backtest rows in drift.
create function scanner.copilot_supervisor_health(p_profit numeric[])
returns jsonb language sql immutable set search_path='' as $$
with s as (
 select v,ord from unnest(coalesce(p_profit,array[]::numeric[])) with ordinality x(v,ord) where v is not null and ord<=100
), a as (
 select count(*) filter(where ord<=20) recent_n,count(*) filter(where ord>20) prior_n,
 100*avg(v) filter(where ord<=20) recent_yield,100*avg(v) filter(where ord>20) prior_yield,
 100*(avg(v) filter(where ord<=20)+1.645*stddev_samp(v) filter(where ord<=20)/sqrt(nullif(count(*) filter(where ord<=20),0)::numeric)) recent_upper
 from s
), curve as (select ord,sum(v) over(order by ord desc rows between unbounded preceding and current row) value from s),
dd as (select greatest(0,max(greatest(0,peak)-value)) drawdown from (select value,max(value) over(order by ord desc rows between unbounded preceding and current row) peak from curve) x)
select jsonb_build_object('state',case when recent_n<20 or prior_n<30 then 'insufficient'
 when prior_yield>=3 and recent_yield<0 and recent_upper<0 then 'deteriorated'
 when prior_yield>=3 and recent_yield<0 then 'warning' else 'monitoring' end,
 'recent_n',recent_n,'prior_n',prior_n,'recent_yield',recent_yield,'prior_yield',prior_yield,'recent_upper',recent_upper,
 'drawdown',coalesce((select drawdown from dd),0)) from a
$$;

alter table public.sc_copilot_decisions add column supervisor jsonb;
-- Decision enrichment happens only for NEW snapshots. Never delete a pick, modify the existing gate modes,
-- edit old decisions or update the actual bot.
create function scanner.copilot_supervisor_assess()
returns trigger language plpgsql security definer set search_path='' as $$
declare p public.sc_picks%rowtype; live scanner.live_paper_picks%rowtype; sig text; a numeric[]; h jsonb; issue text; original text:=new.decision;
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
 elsif new.modality='live' then
  select * into live from scanner.live_paper_picks p where 'omg:'||p.period||':'||p.model=new.bot_key and p.fid=new.fid and p.kick=new.kick and p.model=new.model;
  if not found then return new;end if;
  sig:=scanner.copilot_live_signature(live.period,live.model,live.min_ev,live.minute_min_at,live.minute_max_at,live.price_min_at,live.price_max_at,live.min_probability_at);
  select array_agg(profit order by signal_at desc,fid desc) into a from (
   select profit,signal_at,fid from scanner.copilot_supervisor_live_evidence
   where bot_key=new.bot_key and lid=new.lid and selection=new.selection and model=new.model and signature=sig
    and known_at<new.signal_at and signal_at<new.signal_at and fid<>new.fid
   order by signal_at desc,fid desc limit 100) x;
  if live.price is null or live.price<=1 or live.probability is null or live.probability<0 or live.probability>1 then issue:='invalid_quote';
  elsif live.provider_at is null or live.provider_at>new.signal_at+interval '5 seconds' or live.provider_at<new.signal_at-interval '90 seconds' then issue:='stale_quote';end if;
 else return new;end if;
 h:=scanner.copilot_supervisor_health(a);
 new.supervisor:=jsonb_build_object('version',1,'original_decision',original,'health',h,'quality',coalesce(issue,'checked'));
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
create trigger copilot_supervisor_before_decision before insert on public.sc_copilot_decisions for each row execute function scanner.copilot_supervisor_assess();

-- Owner dashboard: no provider calls. Read a small persisted snapshot refreshed by pg_cron.
create table scanner.copilot_supervisor_snapshot(singleton boolean primary key default true check(singleton),checked_at timestamptz not null,payload jsonb not null);
alter table scanner.copilot_supervisor_snapshot enable row level security;
revoke all on scanner.copilot_supervisor_snapshot from public,anon,authenticated;

create function scanner.refresh_copilot_supervisor()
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
  select p.fid,p.entry_kick kick,p.market selection,b.id::text bot_key,p.rules->>'model' model
  from public.sc_picks p join public.sc_bots b on b.id=p.bot join public.sc_games g on g.id=p.fid and g.kick=p.entry_kick
  where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b.active and b.deleted_at is null and p.eval_state='eligible'
  and g.status='NS' and g.kick>asof
 ), exposure as (
  select p.fid,p.kick,p.selection,count(distinct bot_key) overlapping_bots,count(distinct model) models
  from pending_signals p group by p.fid,p.kick,p.selection having count(distinct bot_key)>1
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
  'groups',(select coalesce(jsonb_agg(to_jsonb(x) order by x.n desc,x.bot_label),'[]'::jsonb) from
   (select m.*,coalesce(l.name,m.lid::text) league from group_metrics m left join public.sc_leagues l on l.id=m.lid order by m.n desc,m.bot_label limit 400) x),
  'lab',(select coalesce(jsonb_agg(to_jsonb(x) order by x.train_lower desc),'[]'::jsonb) from
   (select r.*,coalesce(l.name,r.lid::text) league from lab r left join public.sc_leagues l on l.id=r.lid order by r.train_lower desc limit 100) x),
  'lab_tested',(select count(*) from split),
  'overlap_count',(select count(*) from exposure),
  'overlap',(select coalesce(jsonb_agg(to_jsonb(x) order by x.overlapping_bots desc,x.kick),'[]'::jsonb) from
   (select e.*,g.home,g.away from exposure e join public.sc_games g on g.id=e.fid and g.kick=e.kick order by e.overlapping_bots desc,e.kick limit 30) x),
  'api',(select coalesce(jsonb_agg(to_jsonb(a) order by a.n desc),'[]'::jsonb) from api_counts a),
  'quota',(select jsonb_build_object('used',u.used,'daily_limit',u.daily_limit,'checked_at',u.checked_at) from scanner.api_football_usage u where singleton)
 ) into result;
 insert into scanner.copilot_supervisor_snapshot values(true,asof,result)
 on conflict(singleton) do update set checked_at=excluded.checked_at,payload=excluded.payload;
end $$;

create function public.sc_copilot_supervisor()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if scanner.verified_account() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege;end if;
 return (select jsonb_build_object('checked_at',checked_at)||payload from scanner.copilot_supervisor_snapshot where singleton);
end $$;
revoke all on function public.sc_copilot_supervisor() from public,anon,authenticated;
grant execute on function public.sc_copilot_supervisor() to authenticated;
revoke all on scanner.copilot_supervisor_evidence,scanner.copilot_supervisor_live_evidence,scanner.copilot_supervisor_current from public,anon,authenticated;
revoke all on function scanner.copilot_live_signature(text,text,numeric,integer,integer,numeric,numeric,numeric),scanner.copilot_supervisor_health(numeric[]),scanner.copilot_supervisor_assess(),scanner.refresh_copilot_supervisor() from public,anon,authenticated;
select scanner.refresh_copilot_supervisor();
select cron.schedule('betags-copilot-supervisor','4,19,34,49 * * * *','select scanner.refresh_copilot_supervisor()');
