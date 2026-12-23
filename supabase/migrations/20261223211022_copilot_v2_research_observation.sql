
-- BETAGS Copilot V2: research-only. No changes to pick generation, dispatch gates or bot settings.
create function scanner.copilot_v2_variants(b public.sc_bots)
returns table(variant text,config jsonb) language plpgsql stable set search_path='' as $$
declare j jsonb:=to_jsonb(b); f jsonb:=coalesce(b.frequency_rules,'{}'::jsonb); m text; model_id text; n numeric; v numeric;
begin
 return query select 'baseline'::text,j;
 if b.model not in ('frequency_pure_v1','frequency_bayes_v1') then
  foreach model_id in array array['geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1'] loop
   if model_id<>b.model then return query select 'model:'||model_id,j||jsonb_build_object('model',model_id);end if;
  end loop;
  n:=greatest(55,b.pmin+5); if n<=b.pmax and n>b.pmin then return query select 'probability_min'::text,j||jsonb_build_object('pmin',n);end if;
  n:=least(80,b.pmax-5); if n>=b.pmin and n<b.pmax then return query select 'probability_max'::text,j||jsonb_build_object('pmax',n);end if;
  n:=b.emin+2; if n<=b.emax then return query select 'ev_min'::text,j||jsonb_build_object('emin',n);end if;
  n:=greatest(b.emin,20);if n<b.emax then return query select 'ev_max'::text,j||jsonb_build_object('emax',n);end if;
 end if;
 n:=greatest(b.omin,1.6);v:=least(b.omax,3.5);if n<=v and (n>b.omin or v<b.omax) then return query select 'odds_range'::text,j||jsonb_build_object('omin',n,'omax',v);end if;
 if b.scan_mode<>'hours' or b.scan_hours is distinct from array[3] then return query select 'timing_3h'::text,j||jsonb_build_object('scan_mode','hours','scan_hours',array[3]);end if;
 foreach m in array b.markets loop
  if not f ? m then f:=f||jsonb_build_object(m,jsonb_build_object('both_venue',jsonb_build_object('min',55,'max',100,'n',4)));end if;
 end loop;
 if f is distinct from coalesce(b.frequency_rules,'{}'::jsonb) then return query select 'frequency_55'::text,j||jsonb_build_object('frequency_rules',f);end if;
end $$;

create function scanner.copilot_v2_rows(b public.sc_bots,p_start timestamptz,p_end timestamptz,p_floor timestamptz default null,p_lid integer default null,p_market text default null)
returns table(out_fid integer,out_lid integer,out_selection text,out_kick timestamptz,out_observed timestamptz,out_seen timestamptz,out_known timestamptz,out_price numeric,out_profit numeric,out_hg integer,out_ag integer)
language plpgsql stable set search_path='' as $$
declare house text:=b.bookmaker;
begin
 if b.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid or b.deleted_at is not null then raise insufficient_privilege;end if;
 if p_start is null or p_end is null or p_start>=p_end or p_end-p_start>interval '29 days' then raise exception 'Invalid V2 window';end if;
 perform scanner.r2_require_market(p_start,p_end);
 return query
 with games as not materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and (p_lid is null or g.lid=p_lid) and g.kick>=p_start and g.kick<p_end and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.history_all h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=p_start and h.kick<p_end and h.market=any(b.markets) and (p_market is null or h.market=p_market)
and (p_floor is null or (h.observed>=p_floor and h.seen>=p_floor))
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and exists(select 1 from scanner.odds_checks captured where captured.fid=h.fid and captured.kickoff=h.kick and captured.finished=h.seen and captured.error is null and scanner.odds_source_usable(captured.provider_checked,captured.provider_updated_at,captured.finished,h.observed))
and (not (coalesce(b.frequency_rules,'{}'::jsonb) ? h.market) or scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot))
and (h.model='frequency_pure_v1' and h.frequency_snapshot->>'version'='2' or ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric,o.frequency_snapshot
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), chosen as (
select distinct on (fid,market) * from candidates
where (b.model='frequency_pure_v1' or (prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax)) and price between b.omin and b.omax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed,seen desc,book,price desc


 ), settled as (
 select r.fid,g.lid,r.market,r.kick,r.observed,r.seen,t.known_at,r.price,
 case when (case r.market when '1' then g.hg>g.ag when 'X' then g.hg=g.ag when '2' then g.hg<g.ag when 'O' then g.hg+g.ag>=3 when 'U' then g.hg+g.ag<=2 when 'Y' then least(g.hg,g.ag)>0 when 'N' then least(g.hg,g.ag)=0 else false end) then r.price-1 else -1 end profit,
 g.hg,g.ag
 from chosen r join games g on g.id=r.fid
 join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>g.kick and t.known_at<=now()
 )
 select x.fid,x.lid,x.market,x.kick,x.observed,x.seen,x.known_at,x.price,x.profit,x.hg,x.ag from settled x;
end $$;

create function scanner.copilot_v2_simulate(b public.sc_bots,p_first date,p_last date)
returns jsonb language sql stable set search_path='' as $$
with bounds as (
 select p_first::timestamp at time zone 'America/Mexico_City' a,(p_last+1)::timestamp at time zone 'America/Mexico_City' z
), rows as materialized (
 select r.*,a+(z-a)*0.7 cutoff from bounds cross join lateral scanner.copilot_v2_rows(b,a,z) r
), eligible as (
 select * from rows where out_kick>=cutoff or out_known<cutoff
), scored as (
 select out_lid lid,out_selection selection,count(*) filter(where out_kick<cutoff) train_n,count(*) filter(where out_kick>=cutoff) test_n,
 100*avg(out_profit) filter(where out_kick<cutoff) train_yield,
 100*avg(out_profit) filter(where out_kick>=cutoff) test_yield,
 100*(avg(out_profit) filter(where out_kick<cutoff)-1.96*stddev_samp(out_profit) filter(where out_kick<cutoff)/sqrt(nullif(count(*) filter(where out_kick<cutoff),0)::numeric)) train_lower,
 100*(avg(out_profit) filter(where out_kick>=cutoff)-1.96*stddev_samp(out_profit) filter(where out_kick>=cutoff)/sqrt(nullif(count(*) filter(where out_kick>=cutoff),0)::numeric)) test_lower
 from eligible group by out_lid,out_selection
)
select coalesce(jsonb_agg(to_jsonb(s) order by s.lid,s.selection),'[]'::jsonb) from scored s
$$;

create table scanner.copilot_v2_trials(
 bot uuid not null,base_signature text not null,variant text not null,candidate_signature text not null,
 config jsonb not null,first_day date not null,last_day date not null,checked_at timestamptz not null,
 status text not null check(status in ('ready','archive_required','failed')),groups jsonb not null default '[]',
 primary key(bot,base_signature,variant,first_day,last_day)
);
create table scanner.copilot_v2_candidates(
 id bigint generated always as identity primary key,
 bot uuid not null,base_signature text not null,candidate_signature text not null,
 lid integer not null,selection text not null,variant text not null,candidate_config jsonb not null,baseline_config jsonb not null,
 first_day date not null,last_day date not null,training jsonb not null,baseline_training jsonb,
 frozen_at timestamptz not null default clock_timestamp(),last_checked_at timestamptz,check_error text,
 stage text not null default 'experimental' check(stage in ('experimental','prospective','validated','deteriorated')),
 unique(bot,base_signature,lid,selection)
);
create table scanner.copilot_v2_paper(
 candidate_id bigint not null references scanner.copilot_v2_candidates(id) on delete cascade,
 side text not null check(side in ('challenger','champion')),fid integer not null,kick timestamptz not null,
 observed_at timestamptz not null,seen_at timestamptz not null,known_at timestamptz not null,
 price numeric not null,profit numeric not null,hg integer not null,ag integer not null,
 primary key(candidate_id,side,fid,kick)
);
create table scanner.copilot_v2_stage_log(
 candidate_id bigint not null references scanner.copilot_v2_candidates(id) on delete cascade,
 stage text not null,checked_at timestamptz not null default clock_timestamp(),metrics jsonb not null,
 primary key(candidate_id,checked_at)
);
alter table scanner.copilot_v2_trials enable row level security;
alter table scanner.copilot_v2_candidates enable row level security;
alter table scanner.copilot_v2_paper enable row level security;
alter table scanner.copilot_v2_stage_log enable row level security;
revoke all on scanner.copilot_v2_trials,scanner.copilot_v2_candidates,scanner.copilot_v2_paper,scanner.copilot_v2_stage_log from public,anon,authenticated;

-- Select exactly once per bot/rules/league/market, only when ALL prescribed trials completed.
-- Holdout metrics are displayed but never used to rank challengers.
create function scanner.copilot_v2_register(b public.sc_bots,p_first date,p_last date)
returns integer language plpgsql set search_path='' as $$
declare sig text:=scanner.copilot_strategy_signature(to_jsonb(b)); n integer;
begin
 if b.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid or b.deleted_at is not null then raise insufficient_privilege;end if;
 if exists(select 1 from scanner.copilot_v2_variants(b) v where not exists(
 select 1 from scanner.copilot_v2_trials t where t.bot=b.id and t.base_signature=sig and t.variant=v.variant and t.first_day=p_first and t.last_day=p_last and t.status='ready')) then return 0;end if;
 with exploded as (
 select t.*,g.*,to_jsonb(g) metrics
 from scanner.copilot_v2_trials t cross join lateral jsonb_to_recordset(t.groups) g(lid integer,selection text,train_n integer,test_n integer,train_yield numeric,test_yield numeric,train_lower numeric,test_lower numeric)
 where t.bot=b.id and t.base_signature=sig and t.first_day=p_first and t.last_day=p_last and t.status='ready'
 ), winners as (
 select distinct on(lid,selection) * from exploded e
 where e.variant<>'baseline' and e.candidate_signature<>sig and e.train_n>=30 and e.train_yield>=3
 order by lid,selection,train_lower desc nulls last,train_n desc,variant
 ), inserted as (
 insert into scanner.copilot_v2_candidates(bot,base_signature,candidate_signature,lid,selection,variant,candidate_config,baseline_config,first_day,last_day,training,baseline_training)
 select b.id,sig,w.candidate_signature,w.lid,w.selection,w.variant,w.config,to_jsonb(b),p_first,p_last,w.metrics,base.metrics
 from winners w left join exploded base on base.variant='baseline' and base.lid=w.lid and base.selection=w.selection
 on conflict(bot,base_signature,lid,selection) do nothing returning id,training
 )
 insert into scanner.copilot_v2_stage_log(candidate_id,stage,metrics) select id,'experimental',training from inserted;
 get diagnostics n=row_count;return n;
end $$;

-- Same fixed weekly cohort for every variant; 28 days if cached, otherwise 7 days. 
-- Compare only within identical periods, configurations, and markets.
create function scanner.run_copilot_v2_optimizer()
returns void language plpgsql set search_path='' as $$
declare b public.sc_bots%rowtype; config public.sc_bots%rowtype; selected record; v_last date:=date_trunc('week',now() at time zone 'America/Mexico_City')::date-1;
 v_first date; output jsonb; v_status text:='ready';
begin
 if not pg_try_advisory_xact_lock(714198) then return;end if;
 -- Reuse the cohort window once a trial exists; don't move the split as new trials arrive.
 select min(first_day) into v_first from scanner.copilot_v2_trials where last_day=v_last;
 if v_first is null then
  select greatest(v_last-27,(min(kickoff) at time zone 'America/Mexico_City')::date) into v_first from scanner.odds_checks where error is null and finished is not null and finished<kickoff;
  if v_first is null or v_first>v_last then return;end if;
  begin perform scanner.r2_require_market(v_first::timestamp at time zone 'America/Mexico_City',(v_last+1)::timestamp at time zone 'America/Mexico_City');
  exception when others then v_first:=greatest(v_first,v_last-6);end;
 end if;
 select b0.id,v.variant,v.config,scanner.copilot_strategy_signature(to_jsonb(b0)) sig into selected
 from public.sc_bots b0 cross join lateral scanner.copilot_v2_variants(b0) v
 left join scanner.copilot_v2_trials t on t.bot=b0.id and t.base_signature=scanner.copilot_strategy_signature(to_jsonb(b0))
  and t.variant=v.variant and t.first_day=v_first and t.last_day=v_last
 where b0.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b0.deleted_at is null
 and (t.bot is null or (t.status<>'ready' and t.checked_at<now()-case when t.status='archive_required' then interval '24 hours' else interval '6 hours' end))
 order by (v.variant='baseline') desc,t.checked_at nulls first,b0.name,v.variant limit 1;
 if not found then return;end if;
 select * into b from public.sc_bots where id=selected.id and deleted_at is null;
 if not found or scanner.copilot_strategy_signature(to_jsonb(b))<>selected.sig then return;end if;
 config:=jsonb_populate_record(null::public.sc_bots,selected.config);
 begin output:=scanner.copilot_v2_simulate(config,v_first,v_last);
 exception when others then
  v_status:=case when sqlerrm like 'Histórico en Cloudflare pendiente%' then 'archive_required' else 'failed' end;
  output:='[]'::jsonb;if v_status='failed' then raise warning 'Copilot V2 trial skipped: %',sqlstate;end if;
 end;
 insert into scanner.copilot_v2_trials values(b.id,selected.sig,selected.variant,scanner.copilot_strategy_signature(selected.config),selected.config,v_first,v_last,clock_timestamp(),v_status,output)
 on conflict(bot,base_signature,variant,first_day,last_day) do update set checked_at=excluded.checked_at,status=excluded.status,groups=excluded.groups
 where scanner.copilot_v2_trials.status<>'ready';
 if v_status='ready' then perform scanner.copilot_v2_register(b,v_first,v_last);end if;
end $$;

-- Prospective evidence is drawn ONLY from timestamped price/model captures created after freeze.
-- Historical paper signals are not inserted into sc_picks or any Telegram outbox.
create view scanner.copilot_v2_confirmed with (security_invoker=true) as
select p.* from scanner.copilot_v2_paper p join scanner.copilot_v2_candidates c on c.id=p.candidate_id
join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.hg=p.hg and g.ag=p.ag and g.lid=c.lid and g.status in ('FT','AET','PEN')
join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>g.kick and t.known_at<=now()
where p.observed_at>=c.frozen_at and p.seen_at>=c.frozen_at and p.known_at>p.kick;

create function scanner.copilot_v2_forward_metrics(p_id bigint)
returns jsonb language sql stable set search_path='' as $$
with rows as materialized (select * from scanner.copilot_v2_confirmed where candidate_id=p_id),
sides as (
 select side,count(*) n,100*avg(profit) yield_pct,100*(avg(profit)-1.96*stddev_samp(profit)/sqrt(nullif(count(*),0)::numeric)) lower_pct,
 100*(avg(profit)+1.645*stddev_samp(profit)/sqrt(nullif(count(*),0)::numeric)) upper_pct,
 scanner.copilot_supervisor_health(array_agg(profit order by observed_at desc,fid desc)) health
 from rows group by side
), paired as (
 select count(*) n,100*avg(a.profit-b.profit) delta_pct,
 100*(avg(a.profit-b.profit)-1.96*stddev_samp(a.profit-b.profit)/sqrt(nullif(count(*),0)::numeric)) lower_pct
 from rows a join rows b on b.fid=a.fid and b.kick=a.kick and b.side='champion' where a.side='challenger'
)
select jsonb_build_object('challenger',(select to_jsonb(s)-'side' from sides s where side='challenger'),
 'champion',(select to_jsonb(s)-'side' from sides s where side='champion'),'paired',(select to_jsonb(p) from paired p))
$$;

create function scanner.copilot_v2_stage(m jsonb)
returns text language sql immutable set search_path='' as $$
select case when coalesce((m#>>'{challenger,n}')::integer,0)=0 then 'experimental'
 when (m#>>'{challenger,health,state}')='deteriorated' or ((m#>>'{challenger,n}')::integer>=30 and (m#>>'{challenger,upper_pct}')::numeric<0) then 'deteriorated'
 when (m#>>'{challenger,n}')::integer>=30 and (m#>>'{challenger,yield_pct}')::numeric>=3 and (m#>>'{challenger,lower_pct}')::numeric>0 then 'validated'
 else 'prospective' end
$$;
create function scanner.run_copilot_v2_forward()
returns void language plpgsql set search_path='' as $$
declare c scanner.copilot_v2_candidates%rowtype; cfg public.sc_bots%rowtype; side_name text; v_start timestamptz; v_end timestamptz:=now();m jsonb;next_stage text;
begin
 if not pg_try_advisory_xact_lock(714199) then return;end if;
 select cc.* into c from scanner.copilot_v2_candidates cc join public.sc_bots b on b.id=cc.bot
 where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b.deleted_at is null
 and cc.base_signature=scanner.copilot_strategy_signature(to_jsonb(b)) and cc.frozen_at<v_end
 order by cc.last_checked_at nulls first,cc.id limit 1;
 if not found then return;end if;
 -- Bounded recovery window; never invent unavailable historical quotes. Previously recorded rows are retained.
 v_start:=greatest(c.frozen_at,v_end-interval '14 days');
 begin
  foreach side_name in array array['challenger','champion'] loop
   cfg:=jsonb_populate_record(null::public.sc_bots,case when side_name='challenger' then c.candidate_config else c.baseline_config end);
   insert into scanner.copilot_v2_paper(candidate_id,side,fid,kick,observed_at,seen_at,known_at,price,profit,hg,ag)
   select c.id,side_name,r.out_fid,r.out_kick,r.out_observed,r.out_seen,r.out_known,r.out_price,r.out_profit,r.out_hg,r.out_ag
   from scanner.copilot_v2_rows(cfg,v_start,v_end,c.frozen_at,c.lid,c.selection) r
   on conflict(candidate_id,side,fid,kick) do nothing;
  end loop;
  m:=scanner.copilot_v2_forward_metrics(c.id);next_stage:=scanner.copilot_v2_stage(m);
  update scanner.copilot_v2_candidates set last_checked_at=clock_timestamp(),check_error=null,stage=next_stage where id=c.id;
  if next_stage<>c.stage then insert into scanner.copilot_v2_stage_log(candidate_id,stage,metrics) values(c.id,next_stage,m);end if;
 exception when others then
  update scanner.copilot_v2_candidates set last_checked_at=clock_timestamp(),check_error=case when sqlerrm like 'Histórico en Cloudflare pendiente%' then 'archive_required' else 'failed' end where id=c.id;
  raise warning 'Copilot V2 prospective evaluation skipped: %',sqlstate;
 end;
end $$;

revoke all on scanner.copilot_v2_confirmed from public,anon,authenticated;
revoke all on function scanner.copilot_v2_variants(public.sc_bots),scanner.copilot_v2_rows(public.sc_bots,timestamptz,timestamptz,timestamptz,integer,text),scanner.copilot_v2_simulate(public.sc_bots,date,date),scanner.copilot_v2_register(public.sc_bots,date,date),scanner.run_copilot_v2_optimizer(),scanner.copilot_v2_forward_metrics(bigint),scanner.copilot_v2_stage(jsonb),scanner.run_copilot_v2_forward() from public,anon,authenticated;
select cron.schedule('betags-copilot-v2-optimizer','9 * * * *','set statement_timeout = ''40s''; select scanner.run_copilot_v2_optimizer()');
select cron.schedule('betags-copilot-v2-forward','39 * * * *','set statement_timeout = ''40s''; select scanner.run_copilot_v2_forward()');


-- Index is descriptive, not a win probability. Only show a composite score after
-- 30 distinct confirmed fixtures and at least 20 quality and probability observations.
create view scanner.copilot_v2_health with (security_invoker=true) as
with e as materialized (
 select x.*,case when x.modality='prematch' then (
   select coalesce(o.provider_checked,false) and scanner.odds_source_usable(o.provider_checked,o.provider_updated_at,o.finished,p.created)
   from public.sc_picks p join scanner.odds_checks o on o.fid=p.fid and o.kickoff=p.entry_kick and o.finished=p.seen and o.error is null
   where p.bot::text=x.bot_key and p.fid=x.fid and p.entry_kick=x.kick and p.market=x.selection and p.created=x.signal_at limit 1
 ) else (
   select p.provider_at is not null and p.provider_at<=p.recorded_at+interval '5 seconds' and p.provider_at>p.recorded_at-interval '90 seconds'
   from scanner.live_paper_picks p where 'omg:'||p.period||':'||p.model=x.bot_key and p.fid=x.fid and p.kick=x.kick limit 1
 ) end quote_verified
 from scanner.copilot_supervisor_current x where x.known_at<now()
), metrics as (
 select modality,bot_key,bot_label,model,count(*) signals,count(distinct fid) fixtures,100*avg(profit) yield_pct,
 count(*) filter(where prob between 0 and 1) calibration_n,avg(power(prob-(profit>0)::int,2)) filter(where prob between 0 and 1) brier,
 count(quote_verified) quality_n,count(*) filter(where quote_verified) verified_n,
 (scanner.copilot_supervisor_health(array_agg(profit order by signal_at desc,fid desc,selection))->>'drawdown')::numeric drawdown
 from e group by 1,2,3,4
), components as (
 select m.*,
 greatest(0,least(100,100-100*drawdown/greatest(10,least(signals,100)*0.25))) stability,
 greatest(0,least(100,50+2*yield_pct)) profitability,
 case when calibration_n>=20 then greatest(0,least(100,100*(1-brier))) end calibration,
 case when quality_n>=20 then 100*verified_n::numeric/nullif(signals,0) end quote_quality,
 least(100,fixtures::numeric) sample_score
 from metrics m
)
select c.*,case when fixtures>=30 and calibration_n>=20 and quality_n>=20 then
 round(0.25*stability+0.25*profitability+0.20*calibration+0.15*quote_quality+0.15*sample_score)::integer end score
from components c;

create function public.sc_copilot_v2()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=scanner.verified_account();out jsonb;
begin
 if uid is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege;end if;
 with bots as (
 select b.*,scanner.copilot_strategy_signature(to_jsonb(b)) sig from public.sc_bots b where b.owner=uid and b.deleted_at is null
 ), plans as (
 select b.id bot,b.sig,v.variant from public.sc_bots b0 join bots b on b.id=b0.id cross join lateral scanner.copilot_v2_variants(b0) v
 ), current_trials as materialized (
 select t.*,b.name,b.model base_model,(t.config->>'model') model
 from scanner.copilot_v2_trials t join bots b on b.id=t.bot and b.sig=t.base_signature
 ), latest_period as (
 select max(last_day) last_day from current_trials
 ), weekly as (
 select t.* from current_trials t join latest_period p using(last_day)
 ), exploded as (
 select t.bot,t.name,t.base_model,t.model,t.variant,t.first_day,t.last_day,t.checked_at,g.*
 from weekly t cross join lateral jsonb_to_recordset(t.groups) g(lid integer,selection text,train_n integer,test_n integer,train_yield numeric,test_yield numeric,train_lower numeric,test_lower numeric)
 where t.status='ready'
 ), challengers as (
 select e.*,count(*) over(partition by bot,lid,selection,first_day,last_day) alternatives,
 row_number() over(partition by bot,lid,selection,first_day,last_day order by (train_n>=30 and train_yield>=3) desc,
 case when train_n>=30 and train_yield>=3 then train_lower end desc nulls last,train_n desc,variant) rnk
 from exploded e where variant<>'baseline'
 ), comparisons as (
 select x.bot,x.name,x.base_model,x.model,x.variant,x.lid,x.selection,x.first_day,x.last_day,x.alternatives,
 x.train_n,x.train_yield,x.train_lower,x.test_n,x.test_yield,x.test_lower,
 base.train_n base_train_n,base.train_yield base_train_yield,base.test_n base_test_n,base.test_yield base_test_yield,
 coalesce(l.name,x.lid::text) league
 from challengers x join exploded base on base.bot=x.bot and base.variant='baseline' and base.lid=x.lid and base.selection=x.selection and base.first_day=x.first_day and base.last_day=x.last_day
 left join public.sc_leagues l on l.id=x.lid where x.rnk=1
 order by (x.train_n>=30 and x.train_yield>=3) desc,x.train_n desc,x.name,x.lid,x.selection limit 150
 ), registered as (
 select c.id,c.variant,c.bot,c.lid,c.selection,c.frozen_at,c.last_checked_at,c.check_error,c.stage,c.training,c.baseline_training,
 c.candidate_config->>'model' model,c.baseline_config->>'model' champion_model,
 jsonb_build_object('pmin',c.candidate_config->'pmin','pmax',c.candidate_config->'pmax','emin',c.candidate_config->'emin','emax',c.candidate_config->'emax','omin',c.candidate_config->'omin','omax',c.candidate_config->'omax','scan_mode',c.candidate_config->'scan_mode','scan_hours',c.candidate_config->'scan_hours','frequency_rules',c.candidate_config->'frequency_rules') rules,
 coalesce(l.name,c.lid::text) league,b.name,scanner.copilot_v2_forward_metrics(c.id) forward
 from scanner.copilot_v2_candidates c join bots b on b.id=c.bot and b.sig=c.base_signature
 left join public.sc_leagues l on l.id=c.lid order by c.frozen_at desc limit 150
 ), trials_memory as (
 select t.variant,t.model,t.name,t.first_day,t.last_day,t.checked_at,t.status,jsonb_array_length(t.groups) group_count,
 (select count(*) from jsonb_array_elements(t.groups) g where (g->>'train_n')::int>=30 and (g->>'train_yield')::numeric>=3) experimental,
 (select count(*) from jsonb_array_elements(t.groups) g where (g->>'train_n')::int>=30 and (g->>'train_yield')::numeric<3) below_threshold
 from current_trials t order by t.checked_at desc limit 30
 ), memory_stats as (
 select count(*) trials,count(*) filter(where status='ready') completed,count(*) filter(where status='archive_required') archive_required,count(*) filter(where status='failed') failed,
 coalesce(sum(jsonb_array_length(groups)) filter(where status='ready'),0) groups
 from scanner.copilot_v2_trials
 ), lifecycle as (
 select c.stage,count(*) n from scanner.copilot_v2_candidates c join bots b on b.id=c.bot and b.sig=c.base_signature group by c.stage
 )
 select jsonb_build_object(
 'mode','observation','asof',clock_timestamp(),
 'planned',(select count(*) from plans),'trials_this_cohort',(select count(*) from weekly),'ready_this_cohort',(select count(*) from weekly where status='ready'),
 'period',(select jsonb_build_object('first_day',min(first_day),'last_day',max(last_day),'last_checked_at',max(checked_at)) from weekly),
 'memory',(select to_jsonb(m) from memory_stats m),
 'trial_history',(select coalesce(jsonb_agg(to_jsonb(t) order by t.checked_at desc),'[]'::jsonb) from trials_memory t),
 'comparisons',(select coalesce(jsonb_agg(to_jsonb(c) order by c.train_n desc),'[]'::jsonb) from comparisons c),
 'candidates',(select coalesce(jsonb_agg(to_jsonb(c) order by c.frozen_at desc),'[]'::jsonb) from registered c),
 'lifecycle',(select coalesce(jsonb_object_agg(stage,n),'{}'::jsonb) from lifecycle),
 'historical_registrations',(select count(*) from scanner.copilot_v2_candidates),
 'historical_transitions',(select count(*) from scanner.copilot_v2_stage_log),
 'health',(select coalesce(jsonb_agg(to_jsonb(h) order by h.modality,h.score desc nulls last,h.signals desc),'[]'::jsonb) from scanner.copilot_v2_health h)
 ) into out;return out;
end $$;
revoke all on scanner.copilot_v2_health from public,anon,authenticated;
revoke all on function public.sc_copilot_v2() from public,anon,authenticated;
grant execute on function public.sc_copilot_v2() to authenticated;
