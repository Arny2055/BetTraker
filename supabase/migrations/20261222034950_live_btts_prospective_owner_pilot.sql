
set local lock_timeout='5s';

-- Independent, private, prospective BTTS validation. No change to OMG rules or push.
create table scanner.live_btts_state (
 singleton boolean primary key default true check(singleton),
 started_at timestamptz not null default clock_timestamp(),
 last_tick timestamptz,
 last_error text
);
insert into scanner.live_btts_state(singleton) values(true);
create table scanner.live_btts_observations (
 feed_id bigint not null, fid integer not null, kick timestamptz not null,
 lid integer not null, home_id integer not null, away_id integer not null,
 captured_at timestamptz not null, minute integer not null check(minute between 70 and 80),
 hg integer not null check(hg>=0), ag integer not null check(ag>=0),
 lambda_h double precision,lambda_a double precision,
 p_home double precision check(p_home between 0 and 1),p_away double precision check(p_away between 0 and 1),
 p_dixon double precision check(p_dixon between 0 and 1),p_cox double precision check(p_cox between 0 and 1),
 p_consensus double precision check(p_consensus between 0 and 1),
 stats_feed bigint,stats_at timestamptz,stats_minute integer,
 model_context jsonb,
 price numeric check(price>1 and price<=100),provider_at timestamptz,
 quote jsonb,
 result_state text not null default 'pending' check(result_state in ('pending','won','lost','void')),
 result_h integer,result_a integer,settled_at timestamptz,
 primary key(feed_id,fid),
 check(not(hg>0 and ag>0)),
 check((price is null and provider_at is null) or (price is not null and provider_at is not null))
);
create index live_btts_observations_match on scanner.live_btts_observations(fid,kick,captured_at);
create index live_btts_obs_pending on scanner.live_btts_observations(fid,kick) where result_state='pending';
alter table scanner.live_btts_state enable row level security;
alter table scanner.live_btts_observations enable row level security;
revoke all on scanner.live_btts_state,scanner.live_btts_observations from public,anon,authenticated;

-- Integrate the exact existing Dixon-Robinson time/score coefficient vector
-- separately for each team. As in OMG, freeze scored-state effects at snapshot.
create function scanner.live_btts_intensities(lh double precision,la double precision,m integer,hg integer,ag integer,beta jsonb)
returns jsonb language sql immutable set search_path='' as $$
select case when lh>0 and la>0 and m between 1 and 89 and hg>=0 and ag>=0
 and jsonb_typeof(beta)='array' and jsonb_array_length(beta)=10 then
 (select jsonb_build_object(
 'home',sum(lh*exp(b+(beta->>8)::double precision*least(2,greatest(ag-hg,0))+(beta->>9)::double precision*least(2,greatest(hg-ag,0)))/90),
 'away',sum(la*exp(b+(beta->>8)::double precision*least(2,greatest(hg-ag,0))+(beta->>9)::double precision*least(2,greatest(ag-hg,0)))/90))
 from generate_series(m+1,90) i
 cross join lateral (select (beta->>(case when i=45 then 6 when i=90 then 7 else (i-1)/15 end))::double precision b) z) end
$$;

create function scanner.live_btts_probability(ph double precision,pa double precision,hg integer,ag integer)
returns double precision language sql immutable set search_path='' as $$
select case
 when hg is null or ag is null or hg<0 or ag<0 then null
 when hg>0 and ag>0 then 1::double precision
 when hg>0 and pa between 0 and 1 then pa
 when ag>0 and ph between 0 and 1 then ph
 when hg=0 and ag=0 and ph between 0 and 1 and pa between 0 and 1 then ph*pa
 end
$$;

-- Accept only the observed full-match BTTS market ID 69 and valid Yes price.
create function scanner.live_btts_offer(x jsonb,c jsonb,claim_at timestamptz,finish_at timestamptz)
returns jsonb language plpgsql stable set search_path='' as $$
declare ts timestamptz; q jsonb;
begin
 if x is null or c is null or claim_at is null or finish_at is null
 or finish_at<claim_at or finish_at>claim_at+interval '35 seconds' then return null; end if;
 if c->>'status' is distinct from '2H' or coalesce((c->>'minute')::int,0) not between 70 and 80
 or coalesce((c->>'hg')::int,-1)<0 or coalesce((c->>'ag')::int,-1)<0
 or ((c->>'hg')::int>0 and (c->>'ag')::int>0) then return null; end if;
 if x#>>'{fixture,id}' is distinct from c->>'fid' or x#>>'{league,id}' is distinct from c->>'lid'
 or x#>>'{league,season}' is distinct from c->>'season'
 or x#>>'{teams,home,id}' is distinct from c->>'h' or x#>>'{teams,away,id}' is distinct from c->>'a'
 or x#>>'{teams,home,goals}' is distinct from c->>'hg' or x#>>'{teams,away,goals}' is distinct from c->>'ag'
 or x#>>'{fixture,status,elapsed}' is distinct from c->>'minute'
 or lower(coalesce(x#>>'{fixture,status,long}','')) not in ('second half','2nd half')
 or x#>'{status,stopped}' is distinct from 'false'::jsonb
 or x#>'{status,blocked}' is distinct from 'false'::jsonb
 or x#>'{status,finished}' is distinct from 'false'::jsonb then return null;end if;
 if coalesce(x->>'update','') !~ '^\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$' then return null;end if;
 ts:=(x->>'update')::timestamptz;
 if ts<claim_at-interval '75 seconds' or ts>finish_at+interval '2 seconds' then return null;end if;
 select jsonb_build_object('market_id',69,'market_name','Both Teams to Score','selection','Yes',
 'price',(v->>'odd')::numeric,'provider_at',ts,'raw',v) into q
 from jsonb_array_elements(case when jsonb_typeof(x->'odds')='array' then x->'odds' else '[]'::jsonb end) m
 cross join lateral jsonb_array_elements(case when jsonb_typeof(m->'values')='array' then m->'values' else '[]'::jsonb end) v
 where m->>'id'='69' and lower(m->>'name')='both teams to score' and lower(v->>'value')='yes'
 and v->>'handicap' is null and v->'suspended'='false'::jsonb and coalesce(v->'main','null'::jsonb) in ('true'::jsonb,'null'::jsonb)
 and case when v->>'odd' ~ '^\d{1,3}(\.\d{1,5})?$' then (v->>'odd')::numeric>1 and (v->>'odd')::numeric<=100 else false end
 order by (v->>'odd')::numeric asc limit 1;
 return q;
exception when data_exception then return null;
end $$;

-- Separate worker on existing samples, bounded batches. No network request or Telegram.
create function scanner.live_btts_tick()
returns integer language plpgsql set search_path='' as $$
declare s scanner.live_intelligence_samples%rowtype; f scanner.live_research_feed%rowtype;
 c jsonb; x jsonb; h jsonb; stat record; beta jsonb; ch jsonb; ca jsonb; q jsonb;
 ph double precision; pa double precision; pd double precision; pc double precision; ps double precision;
 sh bigint; st timestamptz; sm int; detail jsonb; n int:=0; start_at timestamptz;
begin
 if not pg_try_advisory_xact_lock(712092) then return 0;end if;
 select started_at into start_at from scanner.live_btts_state where singleton;
 select fit#>'{dynamic,beta}' into beta from scanner.live_research_fits where version='dixon_robinson_minute_v1';
 for s in select a.* from scanner.live_intelligence_samples a
 where a.kind='odds' and a.period='FT' and a.minute between 70 and 80 and a.hg>=0 and a.ag>=0 and not(a.hg>0 and a.ag>0)
 and a.model='dixon_robinson_minute_v1' and a.captured_at>=start_at
 and not exists(select 1 from scanner.live_btts_observations b where b.feed_id=a.feed_id and b.fid=a.fid)
 order by a.captured_at,a.feed_id,a.fid limit 100
 loop
  begin
   select * into f from scanner.live_research_feed r where r.id=s.feed_id and r.kind='odds' and r.error is null;
   if not found then continue;end if;
   select value into c from jsonb_array_elements(case when jsonb_typeof(f.context)='array' then f.context else '[]'::jsonb end)
    where value->>'fid'=s.fid::text and value->>'minute'=s.minute::text and value->>'hg'=s.hg::text and value->>'ag'=s.ag::text limit 1;
   select value into x from jsonb_array_elements(case when jsonb_typeof(f.payload->'response')='array' then f.payload->'response' else '[]'::jsonb end)
    where value#>>'{fixture,id}'=s.fid::text limit 1;
   q:=scanner.live_btts_offer(x,c,f.claimed_at,f.finished_at);
   h:=scanner.live_btts_intensities(s.lambda_h,s.lambda_a,s.minute,s.hg,s.ag,beta);
   ph:=1-exp(-((h->>'home')::double precision));pa:=1-exp(-((h->>'away')::double precision));
   pd:=scanner.live_btts_probability(ph,pa,s.hg,s.ag);
   pc:=null;ps:=null;sh:=null;st:=null;sm:=null;detail:=h;
   select v.* into stat from scanner.live_intelligence_features v
   where v.fid=s.fid and v.kick=s.kick and v.period='FT' and v.hg=s.hg and v.ag=s.ag
     and v.captured_at<=f.claimed_at and v.captured_at>=f.claimed_at-interval '6 minutes'
     and v.minute between greatest(46,s.minute-6) and s.minute
     and v.xg_h between 0 and 15 and v.xg_a between 0 and 15
   order by v.captured_at desc,v.feed_id desc limit 1;
   if found and pd is not null then
    ch:=scanner.live_cox_prior_v1(ph,s.lambda_h,stat.minute,stat.xg_h,stat.delta_xg_h,stat.minute-stat.previous_minute,stat.sot_h,stat.delta_sot_h);
    ca:=scanner.live_cox_prior_v1(pa,s.lambda_a,stat.minute,stat.xg_a,stat.delta_xg_a,stat.minute-stat.previous_minute,stat.sot_a,stat.delta_sot_a);
    -- Require both team contexts so comparisons are on real comparable snapshots.
    if ch is not null and ca is not null then
     pc:=scanner.live_btts_probability((ch->>'cox_probability')::double precision,(ca->>'cox_probability')::double precision,s.hg,s.ag);
     ps:=(pd+pc)/2; sh:=stat.feed_id;st:=stat.captured_at;sm:=stat.minute;
     detail:=coalesce(h,'{}'::jsonb)||jsonb_build_object(
      'xg_h',stat.xg_h,'xg_a',stat.xg_a,'delta_xg_h',stat.delta_xg_h,'delta_xg_a',stat.delta_xg_a,
      'sot_h',stat.sot_h,'sot_a',stat.sot_a,'delta_sot_h',stat.delta_sot_h,'delta_sot_a',stat.delta_sot_a,
      'red_h',stat.red_h,'red_a',stat.red_a,'home_factor',ch->'intensity_multiplier','away_factor',ca->'intensity_multiplier',
      'cox_home',ch->'cox_probability','cox_away',ca->'cox_probability','calibrated',false);
    end if;
   end if;
   insert into scanner.live_btts_observations(feed_id,fid,kick,lid,home_id,away_id,captured_at,minute,hg,ag,lambda_h,lambda_a,
   p_home,p_away,p_dixon,p_cox,p_consensus,stats_feed,stats_at,stats_minute,model_context,price,provider_at,quote)
   values(s.feed_id,s.fid,s.kick,s.lid,s.home_id,s.away_id,s.captured_at,s.minute,s.hg,s.ag,s.lambda_h,s.lambda_a,
    ph,pa,pd,pc,ps,sh,st,sm,detail,(q->>'price')::numeric,(q->>'provider_at')::timestamptz,q)
   on conflict do nothing;
   n:=n+1;
  exception when data_exception then
   -- Malformed source sample must never create an invented prediction. Record a skipped row.
   insert into scanner.live_btts_observations(feed_id,fid,kick,lid,home_id,away_id,captured_at,minute,hg,ag,model_context)
   values(s.feed_id,s.fid,s.kick,s.lid,s.home_id,s.away_id,s.captured_at,s.minute,s.hg,s.ag,jsonb_build_object('unavailable','invalid_source'))
   on conflict do nothing;
  end;
 end loop;
 -- Reuse official regulation-time scores validated by the existing ingestion.
 -- A sample remains pending if no verified settlement was captured by the shared radar.
 update scanner.live_btts_observations b set result_state=
 case when a.result_state='void' or a.result_h<b.hg or a.result_a<b.ag then 'void'
 when a.result_h>0 and a.result_a>0 then 'won' else 'lost' end,
 result_h=a.result_h,result_a=a.result_a,settled_at=a.settled_at
 from scanner.live_intelligence_samples a
 where b.result_state='pending' and a.feed_id=b.feed_id and a.fid=b.fid and a.kick=b.kick
 and a.period='FT' and a.home_id=b.home_id and a.away_id=b.away_id and a.settled_at>=b.captured_at
 and (a.result_state='void' or (a.result_state in ('won','lost') and a.result_h>=0 and a.result_a>=0));
 -- Fallback: same verified FT result from a different shared capture of this exact fixture.
 with verified as (
 select distinct on (b.feed_id,b.fid) b.feed_id,b.fid,a.result_state,a.result_h,a.result_a,a.settled_at
 from scanner.live_btts_observations b join scanner.live_intelligence_samples a on a.fid=b.fid and a.kick=b.kick
 and a.home_id=b.home_id and a.away_id=b.away_id and a.lid=b.lid and a.period='FT'
 where b.result_state='pending' and a.settled_at>=b.captured_at
 and (a.result_state='void' or (a.result_state in ('won','lost') and a.result_h>=0 and a.result_a>=0))
 order by b.feed_id,b.fid,a.settled_at desc,a.feed_id desc
 )
 update scanner.live_btts_observations b set result_state=
 case when v.result_state='void' or v.result_h<b.hg or v.result_a<b.ag then 'void'
 when v.result_h>0 and v.result_a>0 then 'won' else 'lost' end,
 result_h=v.result_h,result_a=v.result_a,settled_at=v.settled_at
 from verified v where b.feed_id=v.feed_id and b.fid=v.fid and b.result_state='pending';
 update scanner.live_btts_state set last_tick=clock_timestamp(),last_error=null where singleton;
 return n;
exception when others then
 update scanner.live_btts_state set last_tick=clock_timestamp(),last_error=sqlstate where singleton;
 return -1;
end $$;

-- Never expose the private tables, worker, or helpers directly.
revoke all on function scanner.live_btts_intensities(double precision,double precision,integer,integer,integer,jsonb),
 scanner.live_btts_probability(double precision,double precision,integer,integer),
 scanner.live_btts_offer(jsonb,jsonb,timestamptz,timestamptz),scanner.live_btts_tick()
 from public,anon,authenticated;

-- Owner only. Compare models using the first common settled observation per fixture.
-- Paper candidates use a single first qualifying observation per model/fixture (fixed
-- rules inherited from the current FT OMG example: 55%, 3% EV, decimal price 1.50–100).
create function public.sc_live_btts_status()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare out jsonb;
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise insufficient_privilege;end if;
 with cohort as (
  select distinct on (fid,kick) * from scanner.live_btts_observations
  where result_state in ('won','lost') and price is not null and p_dixon is not null and p_cox is not null and p_consensus is not null
  order by fid,kick,captured_at,feed_id
 ), models as (
  select 'dixon' model,p_dixon p,price,fid,kick,captured_at,result_state from scanner.live_btts_observations where p_dixon is not null
  union all select 'cox',p_cox,price,fid,kick,captured_at,result_state from scanner.live_btts_observations where p_cox is not null
  union all select 'consensus',p_consensus,price,fid,kick,captured_at,result_state from scanner.live_btts_observations where p_consensus is not null
 ), first_pick as (
  select distinct on (model,fid,kick) * from models where price between 1.5 and 100 and p>=0.55 and p*price-1>=0.03
  order by model,fid,kick,captured_at
 ), card as (
  select model,count(*) n,count(*) filter(where result_state='won') won,count(*) filter(where result_state='lost') lost,
   count(*) filter(where result_state='pending') pending,count(*) filter(where result_state='void') void,
   coalesce(sum(case when result_state='won' then price-1 when result_state='lost' then -1 else 0 end),0) profit
  from first_pick group by model
 )
 select jsonb_build_object('started_at',s.started_at,'last_tick',s.last_tick,'last_error',s.last_error,'alerts_enabled',false,
 'window',jsonb_build_array(70,80),'min_probability',55,'min_ev',3,'min_price',1.5,
 'observations',(select count(*) from scanner.live_btts_observations),
 'matches',(select count(distinct (fid,kick)) from scanner.live_btts_observations),
 'quoted',(select count(*) from scanner.live_btts_observations where price is not null),
 'with_stats',(select count(*) from scanner.live_btts_observations where p_cox is not null),
 'settled',(select count(*) from scanner.live_btts_observations where result_state in ('won','lost')),
 'common_matches',(select count(*) from cohort),
 'brier',(select jsonb_build_object('dixon',avg(power(p_dixon-(result_state='won')::int,2)),
 'cox',avg(power(p_cox-(result_state='won')::int,2)),'consensus',avg(power(p_consensus-(result_state='won')::int,2))) from cohort),
 'paper',(select coalesce(jsonb_object_agg(model,to_jsonb(card)-'model'),'{}'::jsonb) from card),
 'recent',(select coalesce(jsonb_agg(to_jsonb(r) order by r.captured_at desc,r.feed_id desc),'[]'::jsonb) from (
 select b.feed_id,b.fid,b.captured_at,b.minute,b.hg,b.ag,b.price,b.provider_at,b.p_dixon,b.p_cox,b.p_consensus,b.stats_minute,
 b.model_context->'xg_h' xg_h,b.model_context->'xg_a' xg_a,b.result_state,b.result_h,b.result_a,g.home,g.away
 from scanner.live_btts_observations b left join public.sc_games g on g.id=b.fid
 order by b.captured_at desc,b.feed_id desc limit 20) r)
 ) into out from scanner.live_btts_state s where singleton;
 return out;
end $$;
revoke all on function public.sc_live_btts_status() from public,anon,authenticated;
grant execute on function public.sc_live_btts_status() to authenticated;

-- Install separate SQL-only schedule after the code compiles. No API calls.
select cron.schedule('scanner-live-btts-pilot','* * * * *','select scanner.live_btts_tick()');
