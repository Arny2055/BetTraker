
-- Low-priority historical challenger. Evaluates a single bot/model pair per scheduled run.
-- Uses the same historical quote, freshness, probability, price, EV, timing and frequency rules
-- as sc_backtest_prices. No user impersonation, no API-Football calls, no edits to bots.
create table scanner.copilot_lab_runs (
 bot uuid not null references public.sc_bots(id) on delete cascade,
 model text not null, base_signature text not null,
 first_day date not null,last_day date not null,checked_at timestamptz not null,
 status text not null check(status in ('ready','archive_required','failed')),
 groups jsonb not null default '[]',primary key(bot,model)
);
alter table scanner.copilot_lab_runs enable row level security;
revoke all on scanner.copilot_lab_runs from public,anon,authenticated;

create function scanner.copilot_lab_backtest(b public.sc_bots, candidate_model text, first_day date,last_day date)
returns jsonb language plpgsql stable set search_path='' as $$
declare house text:=b.bookmaker; start_at timestamptz:=first_day::timestamp at time zone 'America/Mexico_City';
 end_at timestamptz:=(last_day+1)::timestamp at time zone 'America/Mexico_City'; cutoff timestamptz; output jsonb;
begin
 if b.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid or b.deleted_at is not null then raise insufficient_privilege;end if;
 if first_day is null or last_day is null or last_day<first_day or last_day-first_day>7 then raise exception 'Invalid lab window';end if;
 if candidate_model<>b.model and (b.model in ('frequency_pure_v1','frequency_bayes_v1') or candidate_model not in ('geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1')) then raise exception 'Invalid challenger';end if;
 b.model:=candidate_model;
 cutoff:=start_at+(end_at-start_at)*0.7;
 perform scanner.r2_require_market(start_at,end_at);
 with games as not materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.history_all h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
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
 select r.fid,g.lid,r.market,r.kick,t.known_at,
 case when (case r.market when '1' then g.hg>g.ag when 'X' then g.hg=g.ag when '2' then g.hg<g.ag when 'O' then g.hg+g.ag>=3 when 'U' then g.hg+g.ag<=2 when 'Y' then least(g.hg,g.ag)>0 when 'N' then least(g.hg,g.ag)=0 else false end) then r.price-1 else -1 end profit
 from chosen r join games g on g.id=r.fid
 join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>g.kick and t.known_at<=now()
 where r.kick>=cutoff or t.known_at<cutoff
 ), scores as (
 select s.lid,s.market selection,count(*) filter(where kick<cutoff) train_n,count(*) filter(where kick>=cutoff) test_n,
 100*avg(profit) filter(where kick<cutoff) train_yield,100*avg(profit) filter(where kick>=cutoff) test_yield,
 100*(avg(profit) filter(where kick<cutoff)-1.96*stddev_samp(profit) filter(where kick<cutoff)/sqrt(nullif(count(*) filter(where kick<cutoff),0)::numeric)) train_lower,
 100*(avg(profit) filter(where kick>=cutoff)-1.96*stddev_samp(profit) filter(where kick>=cutoff)/sqrt(nullif(count(*) filter(where kick>=cutoff),0)::numeric)) test_lower
 from settled s group by s.lid,s.market
 )
 select coalesce(jsonb_agg(to_jsonb(s) order by s.lid,s.selection),'[]'::jsonb) into output from scores s;
 return output;
end $$;

create function scanner.run_copilot_lab()
returns void language plpgsql set search_path='' as $$
declare b public.sc_bots%rowtype; v_bot uuid; v_model text; v_signature text; v_day date:=(now() at time zone 'America/Mexico_City')::date-1; result jsonb; state text:='ready';
begin
 if not pg_try_advisory_xact_lock(714097) then return;end if;
 select x.id,x.candidate,x.sig into v_bot,v_model,v_signature from (
  select b0.id,b0.model base_model,b0.name,scanner.copilot_strategy_signature(to_jsonb(b0)) sig,c.candidate
  from public.sc_bots b0 cross join lateral (
   select b0.model candidate union select unnest(array['geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1'])
    where b0.model not in ('frequency_pure_v1','frequency_bayes_v1')
  ) c
  where b0.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b0.deleted_at is null
 ) x left join scanner.copilot_lab_runs r on r.bot=x.id and r.model=x.candidate
  and r.base_signature=x.sig
 order by r.checked_at nulls first,(x.candidate=x.base_model) desc,x.name,x.candidate limit 1;
 if v_bot is null then return;end if;
 select * into b from public.sc_bots where id=v_bot and deleted_at is null;
 if not found or scanner.copilot_strategy_signature(to_jsonb(b))<>v_signature then return;end if;
 begin
  result:=scanner.copilot_lab_backtest(b,v_model,v_day-6,v_day);
 exception when others then
  if sqlerrm like 'Histórico en Cloudflare pendiente%' then state:='archive_required';else state:='failed';raise warning 'Copilot lab skipped: %',sqlstate;end if;
  result:='[]'::jsonb;
 end;
 insert into scanner.copilot_lab_runs(bot,model,base_signature,first_day,last_day,checked_at,status,groups)
 values(v_bot,v_model,v_signature,v_day-6,v_day,clock_timestamp(),state,result)
 on conflict(bot,model) do update set base_signature=excluded.base_signature,first_day=excluded.first_day,last_day=excluded.last_day,checked_at=excluded.checked_at,status=excluded.status,groups=excluded.groups;
end $$;

create function scanner.copilot_lab_report()
returns jsonb language sql stable set search_path='' as $$
with current_runs as (
 select r.*,b.name,b.model base_model from scanner.copilot_lab_runs r join public.sc_bots b on b.id=r.bot
 where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b.deleted_at is null
 and r.base_signature=scanner.copilot_strategy_signature(to_jsonb(b))
), expanded as (
 select r.bot,r.name,r.model,r.base_model,r.first_day,r.last_day,r.checked_at,g.*
 from current_runs r cross join lateral jsonb_to_recordset(r.groups) g(lid integer,selection text,train_n bigint,test_n bigint,train_yield numeric,test_yield numeric,train_lower numeric,test_lower numeric)
 where r.status='ready'
), freshest as (
 select *,dense_rank() over(partition by bot order by last_day desc) epoch from expanded
), pool as (
 select *,count(*) over(partition by bot,lid,selection,first_day,last_day) tested_models from freshest where epoch=1
), ranked as (
 select *,row_number() over(partition by bot,lid,selection,first_day,last_day order by train_lower desc,model) rank
 from pool where train_n>=30 and train_yield>=3 and train_lower>0
), findings as (
 select r.*,coalesce(l.name,r.lid::text) league,
 case when tested_models<2 then 'one_model' when test_n<30 then 'insufficient' when test_yield>=3 and test_lower>0 then 'paper_candidate' else 'not_confirmed' end verdict
 from ranked r left join public.sc_leagues l on l.id=r.lid where r.rank=1
 order by r.train_lower desc limit 100
)
select jsonb_build_object('runs',(select count(*) from current_runs),'ready',(select count(*) from current_runs where status='ready'),
 'archive_required',(select count(*) from current_runs where status='archive_required'),'failed',(select count(*) from current_runs where status='failed'),
 'group_count',(select count(*) from expanded),
 'latest_at',(select max(checked_at) from current_runs),
 'latest_runs',(select coalesce(jsonb_agg(to_jsonb(x) order by x.checked_at desc),'[]'::jsonb) from
 (select name,model,base_model,status,checked_at,first_day,last_day,jsonb_array_length(groups) groups from current_runs order by checked_at desc limit 12) x),
 'findings',(select coalesce(jsonb_agg(to_jsonb(f) order by f.train_lower desc),'[]'::jsonb) from findings f))
$$;
revoke all on function scanner.copilot_lab_backtest(public.sc_bots,text,date,date),scanner.run_copilot_lab(),scanner.copilot_lab_report() from public,anon,authenticated;
create or replace function public.sc_copilot_supervisor()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if scanner.verified_account() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege;end if;
 return (select jsonb_build_object('checked_at',checked_at,'historical_lab',scanner.copilot_lab_report())||payload from scanner.copilot_supervisor_snapshot where singleton);
end $$;
select cron.schedule('betags-copilot-lab','26 * * * *','set statement_timeout = ''40s''; select scanner.run_copilot_lab()');
