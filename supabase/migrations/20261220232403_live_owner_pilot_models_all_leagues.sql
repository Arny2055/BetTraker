set local lock_timeout='8s';
lock table scanner.live_paper_bots,scanner.live_paper_picks,scanner.live_paper_push in access exclusive mode;

-- All existing rows and settings are preserved. Only pilot configurations are added.
create temp table live_paper_before on commit drop as select 'picks' k, count(*) n, md5(coalesce(string_agg(to_jsonb(p)::text,'|' order by period,fid),'') ) h from scanner.live_paper_picks p
union all select 'bots',count(*),md5(coalesce(string_agg(to_jsonb(b)::text,'|' order by period),'')) from scanner.live_paper_bots b;
alter table scanner.live_paper_bots add column model text not null default 'dixon_robinson_minute_v1', add column min_probability numeric not null default 0;
alter table scanner.live_paper_bots add constraint live_paper_model_check check(model in ('dixon_robinson_minute_v1','cox_live_pilot_v1','consensus_live_pilot_v1')), add constraint live_paper_min_probability_check check(min_probability between 0 and 100);
alter table scanner.live_paper_picks add column min_probability_at numeric not null default 0, add column model_context jsonb;
alter table scanner.live_paper_push add column model text not null default 'dixon_robinson_minute_v1';
alter table scanner.live_paper_push drop constraint live_paper_push_period_fid_fkey, drop constraint live_paper_push_device_period_fid_key;
alter table scanner.live_paper_picks drop constraint live_paper_picks_period_fkey, drop constraint live_paper_picks_pkey;
alter table scanner.live_paper_bots drop constraint live_paper_bots_pkey;
alter table scanner.live_paper_bots add primary key(period,model);
alter table scanner.live_paper_picks add primary key(period,fid,model), add foreign key(period,model) references scanner.live_paper_bots(period,model), add constraint live_paper_probability_entry check(min_probability_at between 0 and 100 and probability*100+1e-9>=min_probability_at);
alter table scanner.live_paper_push add foreign key(period,fid,model) references scanner.live_paper_picks(period,fid,model), add unique(device,period,fid,model);
insert into scanner.live_paper_bots(period,active,min_ev,minute_min,minute_max,price_min,price_max,model,min_probability)
select b.period,false,b.min_ev,b.minute_min,b.minute_max,b.price_min,b.price_max,m.model,b.min_probability from scanner.live_paper_bots b cross join (values ('cox_live_pilot_v1'),('consensus_live_pilot_v1')) m(model) where b.model='dixon_robinson_minute_v1';
-- Experimental prior, not a fitted Cox proportional-hazards coefficient or validated probability.
create function scanner.live_cox_prior_v1(p_base double precision,p_lambda double precision,p_minute int,p_xg numeric,p_delta_xg numeric,p_delta_minutes int,p_sot numeric,p_delta_sot numeric)
returns jsonb language plpgsql immutable set search_path='' as $body$
declare full_factor double precision; recent_factor double precision; shot_factor double precision:=1; factor double precision; adjusted double precision;
begin
 if p_base is null or not (p_base between 0.000001 and 0.999999) or p_lambda is null or not (p_lambda between 0.05 and 20) or p_minute is null or p_minute not between 1 and 89 or p_xg is null or not (p_xg between 0 and 25) then return null;end if;
 -- Cumulative scoring-intensity ratio with a 30-minute pregame prior.
 full_factor:=greatest(0.5,least(2.0,(p_xg+30*p_lambda/90)/((p_minute+30)*p_lambda/90)));
 factor:=full_factor;
 -- Optional five-minute xG acceleration; shrink towards full-game pace.
 if p_delta_xg between 0 and 25 and p_delta_minutes between 4 and 6 then
  recent_factor:=greatest(0.5,least(2.0,(p_delta_xg+15*p_lambda*full_factor/90)/((p_delta_minutes+15)*p_lambda/90)));
  factor:=sqrt(full_factor*recent_factor);
  -- Optional recent shot-on-target pace relative to the earlier cumulative pace.
  if p_sot between 0 and 100 and p_delta_sot between 0 and p_sot and p_minute>p_delta_minutes then
   shot_factor:=greatest(0.75,least(1.25,((p_delta_sot+2.0)/(p_delta_minutes+10.0))/((p_sot-p_delta_sot+2.0)/(p_minute-p_delta_minutes+10.0))));
   factor:=factor*power(shot_factor,0.25);
  end if;
 end if;
 factor:=greatest(0.5,least(2.0,factor));
 adjusted:=1-exp(ln(1-p_base)*factor);
 if adjusted not between 0.000001 and 0.999999 then return null;end if;
 return jsonb_build_object('cox_probability',adjusted,'consensus_probability',(p_base+adjusted)/2,'base_probability',p_base,'intensity_multiplier',factor,'cumulative_multiplier',full_factor,'recent_multiplier',recent_factor,'shot_multiplier',shot_factor,'prior_minutes',30,'recent_prior_minutes',15,'consensus_dixon_weight',0.5,'calibrated',false);
end $body$;
revoke all on function scanner.live_cox_prior_v1(double precision,double precision,int,numeric,numeric,int,numeric,numeric) from public,anon,authenticated;


CREATE OR REPLACE FUNCTION scanner.live_intelligence_context(p_kind text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 with raw_candidate as (
 select g.*,b.period,b.minute_min,b.minute_max,cp.checkpoint,s.finished,s.lh,s.la,f.version,
 scanner.live_research_p_goal(s.lh,s.la,g.elapsed,g.hg,g.ag,b.period,f.fit#>'{dynamic,beta}') pd,
 scanner.live_research_p_goal(s.lh,s.la,g.elapsed,g.hg,g.ag,b.period,f.fit#>'{time_only,beta}') pt
 from public.sc_games g
 join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
 join scanner.live_paper_bots b on b.active and ((b.period='HT' and g.status='1H') or (b.period='FT' and g.status='2H'))
 join scanner.live_research_fits f on f.version='dixon_robinson_minute_v1'
 cross join lateral (
 select c.finished,(c.model_snapshot->>'home_lambda')::double precision lh,(c.model_snapshot->>'away_lambda')::double precision la
 from scanner.odds_checks c where c.fid=g.id and c.kickoff=g.kick and c.finished<g.kick and c.error is null
 and (c.model_snapshot->>'home_n')::int>=4 and (c.model_snapshot->>'away_n')::int>=4
 and (c.model_snapshot->>'home_lambda')::double precision>0 and (c.model_snapshot->>'away_lambda')::double precision>0
 order by c.finished desc limit 1) s
 cross join lateral (
 select p.checkpoint from scanner.live_intelligence_checkpoints(b.minute_min,b.minute_max,b.period,p_kind) p
 where g.elapsed between p.checkpoint and least(p.checkpoint+1,b.minute_max)
 and not exists(select 1 from scanner.live_research_feed r where r.kind=p_kind and r.claimed_at>now()-interval '4 hours'
  and (r.context @> jsonb_build_array(jsonb_build_object('fid',g.id,'checkpoint',p.checkpoint,'kick',g.kick)) or r.context @> jsonb_build_array(jsonb_build_object('fid',g.id,'minute',g.elapsed,'kick',g.kick)))
  and (r.error is null or r.claimed_at>now()-interval '55 seconds'))
 order by p.checkpoint desc limit 1) cp
 where p_kind in ('stats','odds') 
 and g.kick between now()-interval '4 hours' and now() and g.hg>=0 and g.ag>=0
 and exists(select from scanner.log z where z.path='fixtures?date='||(g.kick at time zone 'UTC')::date and z.ts>now()-interval '2 minutes' and z.info='ok')
 ), candidate as (
 select * from (select distinct on (id) * from raw_candidate order by id,elapsed-checkpoint,checkpoint desc) d order by elapsed-checkpoint,id limit (case when p_kind='stats' then 20 else 200 end)
 ) select coalesce(jsonb_agg(jsonb_build_object('fid',id,'kick',kick,'lid',lid,'season',season,'h',h,'a',a,'status',status,'period',period,'checkpoint',checkpoint,'minute',elapsed,'hg',hg,'ag',ag,'snapshot_at',finished,'lambda_h',lh,'lambda_a',la,'model',version,'p_dynamic',pd,'p_time_only',pt) order by id),'[]'::jsonb) from candidate
$function$
;

CREATE OR REPLACE FUNCTION public.sc_live_paper_config(p_period text, p_active boolean, p_min_ev numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 if p_period not in ('HT','FT') or p_active is null or p_min_ev is null or p_min_ev not between 0 and 100 then raise exception 'Invalid config';end if;
 update scanner.live_paper_bots set active=p_active,min_ev=p_min_ev,updated_at=now() where period=p_period and model='dixon_robinson_minute_v1';
 return jsonb_build_object('ok',true);
end $function$
;

CREATE OR REPLACE FUNCTION public.sc_live_paper_config_v2(p_period text, p_active boolean, p_min_ev numeric, p_minute_min integer, p_minute_max integer, p_price_min numeric, p_price_max numeric, p_updated_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t timestamptz;
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 if p_period is null or p_period not in ('HT','FT') or p_active is null or p_min_ev is null or p_min_ev not between 0 and 100
 or p_minute_min is null or p_minute_max is null or p_minute_min>p_minute_max
 or not ((p_period='HT' and p_minute_min>=1 and p_minute_max<=44) or (p_period='FT' and p_minute_min>=46 and p_minute_max<=89))
 or p_price_min is null or p_price_max is null or p_price_min<1.01 or p_price_max>100 or p_price_min>p_price_max
 or p_updated_at is null then raise exception 'Reglas inválidas';end if;
 update scanner.live_paper_bots set active=p_active,min_ev=p_min_ev,minute_min=p_minute_min,minute_max=p_minute_max,price_min=p_price_min,price_max=p_price_max,updated_at=clock_timestamp()
 where period=p_period and model='dixon_robinson_minute_v1' and updated_at=p_updated_at returning updated_at into t;
 if not found then raise exception 'Las reglas cambiaron. Actualiza y vuelve a guardar';end if;
 return jsonb_build_object('ok',true,'updated_at',t);
end $function$
;

CREATE OR REPLACE FUNCTION public.sc_live_paper_config_v3(p_model text, p_min_probability numeric, p_period text, p_active boolean, p_min_ev numeric, p_minute_min integer, p_minute_max integer, p_price_min numeric, p_price_max numeric, p_updated_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t timestamptz;
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 if p_model is null or p_model not in ('dixon_robinson_minute_v1','cox_live_pilot_v1','consensus_live_pilot_v1') or p_min_probability is null or p_min_probability not between 0 and 100 or p_period is null or p_period not in ('HT','FT') or p_active is null or p_min_ev is null or p_min_ev not between 0 and 100
 or p_minute_min is null or p_minute_max is null or p_minute_min>p_minute_max
 or not ((p_period='HT' and p_minute_min>=1 and p_minute_max<=44) or (p_period='FT' and p_minute_min>=46 and p_minute_max<=89))
 or p_price_min is null or p_price_max is null or p_price_min<1.01 or p_price_max>100 or p_price_min>p_price_max
 or p_updated_at is null then raise exception 'Reglas inválidas';end if;
 update scanner.live_paper_bots set active=p_active,min_probability=p_min_probability,min_ev=p_min_ev,minute_min=p_minute_min,minute_max=p_minute_max,price_min=p_price_min,price_max=p_price_max,updated_at=clock_timestamp()
 where period=p_period and model=p_model and updated_at=p_updated_at returning updated_at into t;
 if not found then raise exception 'Las reglas cambiaron. Actualiza y vuelve a guardar';end if;
 return jsonb_build_object('ok',true,'updated_at',t);
end $function$
;
revoke all on function public.sc_live_paper_config_v3(text,numeric,text,boolean,numeric,integer,integer,numeric,numeric,timestamptz) from public,anon,authenticated;
grant execute on function public.sc_live_paper_config_v3(text,numeric,text,boolean,numeric,integer,integer,numeric,numeric,timestamptz) to authenticated;

CREATE OR REPLACE FUNCTION public.sc_live_paper_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return coalesce((select jsonb_agg(to_jsonb(b)||jsonb_build_object('summary',
  (select jsonb_build_object('pending',count(*) filter(where result_state='pending'),'won',count(*) filter(where result_state='won'),'lost',count(*) filter(where result_state='lost'),'void',count(*) filter(where result_state='void'),'profit',coalesce(sum(profit),0),'roi',case when count(*) filter(where result_state in('won','lost'))>0 then sum(profit)*100/count(*) filter(where result_state in('won','lost')) end) from scanner.live_paper_picks a where a.period=b.period and a.model=b.model),
  'picks',(select coalesce(jsonb_agg(to_jsonb(i) order by i.captured_at desc),'[]'::jsonb) from (select p.fid,p.home_name,p.away_name,l.name league,p.captured_at,p.provider_at,p.minute,p.hg,p.ag,p.line,p.price,p.probability,p.p_time_only,p.ev,p.min_ev,p.result_state,p.result_h,p.result_a,p.result_note,p.profit,p.settled_at,p.model,p.minute_min_at,p.minute_max_at,p.price_min_at,p.price_max_at,p.min_probability_at,p.model_context from scanner.live_paper_picks p left join public.sc_leagues l on l.id=p.lid where p.period=b.period and p.model=b.model order by p.captured_at desc limit 100)i)
 ) order by b.period desc) from scanner.live_paper_bots b where b.model='dixon_robinson_minute_v1'),'[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.sc_live_paper_status_v3()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return coalesce((select jsonb_agg(to_jsonb(b)||jsonb_build_object('summary',
  (select jsonb_build_object('pending',count(*) filter(where result_state='pending'),'won',count(*) filter(where result_state='won'),'lost',count(*) filter(where result_state='lost'),'void',count(*) filter(where result_state='void'),'profit',coalesce(sum(profit),0),'roi',case when count(*) filter(where result_state in('won','lost'))>0 then sum(profit)*100/count(*) filter(where result_state in('won','lost')) end) from scanner.live_paper_picks a where a.period=b.period and a.model=b.model),
  'picks',(select coalesce(jsonb_agg(to_jsonb(i) order by i.captured_at desc),'[]'::jsonb) from (select p.fid,p.home_name,p.away_name,l.name league,p.captured_at,p.provider_at,p.minute,p.hg,p.ag,p.line,p.price,p.probability,p.p_time_only,p.ev,p.min_ev,p.result_state,p.result_h,p.result_a,p.result_note,p.profit,p.settled_at,p.model,p.minute_min_at,p.minute_max_at,p.price_min_at,p.price_max_at,p.min_probability_at,p.model_context from scanner.live_paper_picks p left join public.sc_leagues l on l.id=p.lid where p.period=b.period and p.model=b.model order by p.captured_at desc limit 100)i)
 ) order by case b.model when 'dixon_robinson_minute_v1' then 0 when 'cox_live_pilot_v1' then 1 else 2 end,b.period desc) from scanner.live_paper_bots b),'[]'::jsonb);
end $function$
;
revoke all on function public.sc_live_paper_status_v3() from public,anon,authenticated;
grant execute on function public.sc_live_paper_status_v3() to authenticated;

CREATE OR REPLACE FUNCTION public.sc_live_paper_record(p_token text, p_claim bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f scanner.live_research_feed%rowtype; c jsonb; x jsonb; offer jsonb; g public.sc_games%rowtype; b scanner.live_paper_bots%rowtype; p text; n int:=0; inserted int; probability double precision; ctx jsonb; stats record;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 select * into f from scanner.live_research_feed where id=p_claim and kind='odds' and error is null and finished_at between now()-interval '20 seconds' and now();
 if not found or jsonb_typeof(f.context)<>'array' or jsonb_typeof(f.payload->'response')<>'array' then return 0;end if;
 for c in select value from jsonb_array_elements(f.context) loop
  p:=case c->>'status' when '1H' then 'HT' when '2H' then 'FT' end;
  select * into g from public.sc_games where id=(c->>'fid')::int and kick=(c->>'kick')::timestamptz and lid=(c->>'lid')::int and status=c->>'status' and elapsed=(c->>'minute')::int and hg=(c->>'hg')::int and ag=(c->>'ag')::int;
  if not found then continue;end if;
  select value into x from jsonb_array_elements(f.payload->'response') where value#>>'{fixture,id}'=g.id::text limit 1;
  if not found then continue;end if;
  for b in select * from scanner.live_paper_bots where period=p and active and updated_at<=f.claimed_at and g.elapsed between minute_min and minute_max
  and exists(select from scanner.live_intelligence_checkpoints(minute_min,minute_max,p,'odds') cp where g.elapsed between cp.checkpoint and least(cp.checkpoint+1,minute_max)) for share loop
  if exists(select from scanner.live_paper_picks a where a.period=p and a.fid=g.id and a.model=b.model) then continue;end if;
  if c->>'p_dynamic' is null or c->>'p_time_only' is null or c->>'model' is distinct from 'dixon_robinson_minute_v1' then continue;end if;
  probability:=(c->>'p_dynamic')::double precision;ctx:=null;
  if b.model<>'dixon_robinson_minute_v1' then
   select v.* into stats from scanner.live_intelligence_features v
   where v.fid=g.id and v.kick=g.kick and v.period=p and v.hg=g.hg and v.ag=g.ag
   and v.captured_at<=f.claimed_at and v.captured_at>=f.claimed_at-interval '6 minutes'
   and v.minute between greatest(case when p='HT' then 1 else 46 end,g.elapsed-6) and g.elapsed
   and v.xg_h is not null and v.xg_a is not null
   and v.xg_h between 0 and 15 and v.xg_a between 0 and 15
   order by v.captured_at desc limit 1;
   if not found then continue;end if;
   ctx:=scanner.live_cox_prior_v1(probability,(c->>'lambda_h')::double precision+(c->>'lambda_a')::double precision,stats.minute,
    stats.xg_h+stats.xg_a,stats.delta_xg_h+stats.delta_xg_a,stats.minute-stats.previous_minute,
    stats.sot_h+stats.sot_a,stats.delta_sot_h+stats.delta_sot_a);
   if ctx is null then continue;end if;
   probability:=(ctx->>case when b.model='cox_live_pilot_v1' then 'cox_probability' else 'consensus_probability' end)::double precision;
   ctx:=ctx||jsonb_build_object('stats_feed',stats.feed_id,'stats_at',stats.captured_at,'stats_minute',stats.minute,'stats_lag_s',extract(epoch from f.claimed_at-stats.captured_at),'xg_h',stats.xg_h,'xg_a',stats.xg_a,'delta_xg_h',stats.delta_xg_h,'delta_xg_a',stats.delta_xg_a,'sot_h',stats.sot_h,'sot_a',stats.sot_a,'delta_sot_h',stats.delta_sot_h,'delta_sot_a',stats.delta_sot_a,'previous_minute',stats.previous_minute,'previous_captured_at',stats.previous_captured_at);
  end if;
  if probability is null or probability*100+1e-9<b.min_probability then continue;end if;
  offer:=scanner.live_paper_offer(x,c||jsonb_build_object('h',g.h,'a',g.a,'season',g.season,'price_min',b.price_min,'price_max',b.price_max),f.claimed_at,f.finished_at);
  if offer is null or (offer->>'price')::numeric not between b.price_min and b.price_max or c->>'p_dynamic' is null or c->>'p_time_only' is null or probability not between 0.000001 and 0.999999 or (c->>'p_time_only')::double precision not between 0.000001 and 0.999999 or (probability*(offer->>'price')::double precision-1)*100+1e-9<b.min_ev then continue;end if;
  insert into scanner.live_paper_picks(period,fid,lid,kick,home_id,away_id,home_name,away_name,feed_id,captured_at,provider_at,minute,hg,ag,market_id,line,price,probability,p_time_only,model,min_ev,quote,minute_min_at,minute_max_at,price_min_at,price_max_at,min_probability_at,model_context)
  values(p,g.id,g.lid,g.kick,g.h,g.a,g.home,g.away,f.id,f.finished_at,(offer->>'provider_at')::timestamptz,g.elapsed,g.hg,g.ag,(offer->>'market_id')::int,(offer->>'line')::numeric,(offer->>'price')::numeric,probability,(c->>'p_time_only')::double precision,b.model,b.min_ev,offer,b.minute_min,b.minute_max,b.price_min,b.price_max,b.min_probability,ctx)
  on conflict do nothing;
  get diagnostics inserted=row_count;n:=n+inserted;
  end loop;
 end loop;return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.sc_live_paper_settle(p_token text, p_claim bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f scanner.live_research_feed%rowtype; p scanner.live_paper_picks%rowtype; x jsonb; r jsonb; n int:=0; u int;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 select * into f from scanner.live_research_feed where id=p_claim and kind='results' and error is null and finished_at is not null;
 if not found or jsonb_typeof(f.payload->'response')<>'array' then return 0;end if;
 for p in select a.* from scanner.live_paper_picks a where a.result_state='pending' and a.captured_at<f.claimed_at and f.context @> jsonb_build_array(jsonb_build_object('fid',a.fid)) for update loop
  select value into x from jsonb_array_elements(f.payload->'response') where value#>>'{fixture,id}'=p.fid::text limit 1;
  if not found then continue;end if;
  r:=scanner.live_paper_result(x,p.period,p.kick,p.home_id,p.away_id,p.lid,p.hg,p.ag,p.line);
  if r is null then continue;end if;
  update scanner.live_paper_picks set result_state=r->>'state',result_feed=f.id,settled_at=f.finished_at,result_h=(r->>'h')::int,result_a=(r->>'a')::int,result_note=r->>'note' where period=p.period and fid=p.fid and model=p.model and result_state='pending';
  get diagnostics u=row_count;n:=n+u;
 end loop;return n;
end $function$
;

CREATE OR REPLACE FUNCTION scanner.enqueue_live_paper_push()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n int;
begin
 insert into scanner.live_paper_push(uid,device,period,fid,model,payload,expires_at)
 select s.uid,d.id,p.period,p.fid,p.model,scanner.live_paper_push_payload(p),least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds')
 from scanner.live_paper_picks p join scanner.live_paper_bots b on b.period=p.period and b.model=p.model and b.active
 join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.status=case p.period when 'HT' then '1H' else '2H' end and g.hg=p.hg and g.ag=p.ag and g.elapsed between p.minute and p.minute+1
 cross join scanner.live_paper_push_settings s join scanner.push_devices d on d.uid=s.uid
 where s.enabled and s.uid='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and s.updated_at<=p.captured_at and d.updated_at<=p.recorded_at
 and p.result_state='pending' and p.recorded_at>now()-interval '30 seconds' and p.captured_at>now()-interval '40 seconds'
 and least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds')>now()
 on conflict(device,period,fid,model) do nothing;
 get diagnostics n=row_count;return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.sc_live_paper_push_batch(passcode text, results jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare pub text;priv text;batch jsonb;item jsonb; code int; did uuid;
begin
 if passcode is null or not exists(select from vault.decrypted_secrets where name='betags_push_worker' and decrypted_secret=passcode) then raise insufficient_privilege;end if;
 if results is not null then
  for item in select value from jsonb_array_elements(results) loop
   code:=(item->>'status')::int;
   did:=null;
   update scanner.live_paper_push set result=code,completed_at=clock_timestamp(),due=case when code in(0,408,429,500,502,503,504) and attempts<2 and expires_at>now()+interval '10 seconds' then now()+interval '10 seconds' end
   where id=(item->>'id')::uuid and claimed_at is not null returning device into did;
   if code in(404,410) and did is not null then delete from scanner.push_devices where id=did;end if;
  end loop;
  return '{}'::jsonb;
 end if;
 perform pg_advisory_xact_lock(61372844);
 select decrypted_secret into pub from vault.decrypted_secrets where name='betags_push_public';
 select decrypted_secret into priv from vault.decrypted_secrets where name='betags_push_private';
 if pub is null or priv is null then raise exception 'Push not initialized';end if;
 with candidates as (
  select q.id from scanner.live_paper_push q
  join scanner.live_paper_push_settings s on s.uid=q.uid and s.enabled
  join scanner.live_paper_picks p on (p.period,p.fid,p.model)=(q.period,q.fid,q.model) and p.result_state='pending'
  join scanner.live_paper_bots b on b.period=p.period and b.model=p.model and b.active
  join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.status=case p.period when 'HT' then '1H' else '2H' end and g.hg=p.hg and g.ag=p.ag and g.elapsed between p.minute and p.minute+1
  where q.uid='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and q.due<=now() and q.attempts<2 and q.expires_at>now()+interval '2 seconds'
  order by q.created limit 12 for update of q skip locked
 ), leased as (
  update scanner.live_paper_push q set due=now()+interval '35 seconds',attempts=attempts+1,claimed_at=clock_timestamp(),completed_at=null from candidates c where q.id=c.id returning q.*
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',l.id,'payload',l.payload,'expires_at',l.expires_at,'subscription',jsonb_build_object('endpoint',d.endpoint,'keys',d.keys)) order by l.created),'[]'::jsonb) into batch
 from leased l join scanner.push_devices d on d.id=l.device and d.uid=l.uid;
 return jsonb_build_object('publicKey',pub,'privateKey',priv,'batch',batch);
end $function$
;

CREATE OR REPLACE FUNCTION scanner.live_paper_push_payload(p scanner.live_paper_picks)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object('fid',p.fid,'lid',p.lid,'day',(p.kick at time zone 'America/Mexico_City')::date,
 'title','⚽ OMG '||p.period||' · '||case p.model when 'cox_live_pilot_v1' then 'Cox (piloto)' when 'consensus_live_pilot_v1' then 'Consensus Live (piloto)' else 'Dixon–Robinson' end||' · Simulación',
 'body',p.home_name||' '||p.hg||'–'||p.ag||' '||p.away_name||' · '||p.minute||'′'||E'\nOver '||round(p.line,1)||' '||p.period||' · Cuota '||p.price::text||' · Prob. '||round((p.probability*100)::numeric,1)||'% · EV '||round((p.ev*100)::numeric,1)||'%'||E'\nSimulación · Cuota capturada '||coalesce(to_char(p.provider_at at time zone 'America/Mexico_City','HH24:MI:SS'),'—')||' · Vence '||coalesce(to_char(least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds') at time zone 'America/Mexico_City','HH24:MI:SS'),'—'))
$function$
;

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
 'recent_calls',(select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')+(select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours'),'limit',250,
 'catalog',(select coalesce(jsonb_agg(x),'[]'::jsonb) from scanner.live_research_feed d cross join lateral jsonb_array_elements(d.payload->'response') x where d.kind='catalog' and x->>'id' in ('24','25','49','69')),
 'intelligence',jsonb_build_object(
 'mode','owner_paper_pilots','active_leagues',(select count(*) from public.sc_leagues where active),'odds_limit',110,'stats_limit',120,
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
end $function$
;


do $test$
declare r jsonb; before_row record; h text; n bigint;
begin
 select * into before_row from live_paper_before where k='picks';
 select count(*),md5(coalesce(string_agg((to_jsonb(p)-'min_probability_at'-'model_context')::text,'|' order by period,fid),'')) into n,h from scanner.live_paper_picks p;
 if n<>before_row.n or h<>before_row.h then raise exception 'Original picks changed';end if;
 select * into before_row from live_paper_before where k='bots';
 select count(*),md5(coalesce(string_agg((to_jsonb(b)-'model'-'min_probability')::text,'|' order by period),'')) into n,h from scanner.live_paper_bots b where model='dixon_robinson_minute_v1';
 if n<>before_row.n or h<>before_row.h then raise exception 'Original rules changed';end if;
 if (select count(*) from scanner.live_paper_bots where model<>'dixon_robinson_minute_v1' and not active)<>4 then raise exception 'Incorrect pilot defaults';end if;
 r:=scanner.live_cox_prior_v1(0.4,2.4,30,0.8,null,null,null,null);
 if abs((r->>'cox_probability')::numeric-0.4)>0.00001 or abs((r->>'consensus_probability')::numeric-0.4)>0.00001 then raise exception 'Neutral intensity test';end if;
 r:=scanner.live_cox_prior_v1(0.4,2.4,30,2.0,0.8,5,8,3);
 if (r->>'cox_probability')::numeric<=0.4 or (r->>'consensus_probability')::numeric<=0.4 or (r->>'consensus_probability')::numeric>=(r->>'cox_probability')::numeric then raise exception 'Increased intensity test';end if;
 r:=scanner.live_cox_prior_v1(0.4,2.4,30,0.0,null,null,null,null);
 if (r->>'cox_probability')::numeric>=0.4 then raise exception 'Lower intensity test';end if;
 if scanner.live_cox_prior_v1(0.4,2.4,30,null,null,null,null,null) is not null then raise exception 'Missing xG test';end if;
 if has_function_privilege('anon','public.sc_live_paper_config_v3(text,numeric,text,boolean,numeric,integer,integer,numeric,numeric,timestamptz)','EXECUTE') or has_function_privilege('anon','public.sc_live_paper_status_v3()','EXECUTE') or has_table_privilege('authenticated','scanner.live_paper_bots','UPDATE') or has_table_privilege('authenticated','scanner.live_paper_picks','INSERT') then raise exception 'Unexpected access';end if;
 perform scanner.live_intelligence_context('stats');perform scanner.live_intelligence_context('odds');
end $test$;
