
-- BETAGS Live Intelligence: observational data only, frozen forecasts and exact quotes.
create table scanner.live_intelligence_samples (
 feed_id bigint not null references scanner.live_research_feed(id),
 kind text not null check(kind in ('stats','odds')),
 fid int not null, lid int not null, kick timestamptz not null,
 home_id int not null, away_id int not null, period text not null check(period in ('HT','FT')),
 checkpoint int not null, minute int not null, hg int not null check(hg>=0), ag int not null check(ag>=0),
 captured_at timestamptz not null, snapshot_at timestamptz not null,
 lambda_h double precision not null, lambda_a double precision not null,
 p_dynamic double precision, p_time_only double precision, model text not null,
 offer jsonb, stats jsonb, events jsonb, availability text not null,
 result_feed bigint references scanner.live_research_feed(id), result_state text not null default 'pending' check(result_state in ('pending','won','lost','void')),
 result_h int, result_a int, settled_at timestamptz,
 primary key(feed_id,fid),
 check(snapshot_at<kick and kick<=captured_at),
 check((period='HT' and minute between 1 and 44) or (period='FT' and minute between 46 and 89)),
 check(checkpoint<=minute and minute<=checkpoint+1),
 check((kind='stats' and offer is null) or (kind='odds' and stats is null and events is null))
);
create index live_intelligence_samples_match on scanner.live_intelligence_samples(fid,kick,period,kind,minute,captured_at);
create index live_intelligence_pending_results on scanner.live_intelligence_samples(fid,kick) where result_state='pending' and availability='ok';
alter table scanner.live_intelligence_samples enable row level security;
revoke all on scanner.live_intelligence_samples from public,anon,authenticated;
create table scanner.live_intelligence_ingestions (
 feed_id bigint primary key references scanner.live_research_feed(id),
 processed_at timestamptz not null default now(), attempts int not null default 1, error text
);
alter table scanner.live_intelligence_ingestions enable row level security;
revoke all on scanner.live_intelligence_ingestions from public,anon,authenticated;
alter table scanner.live_research_feed drop constraint live_research_feed_kind_check;
alter table scanner.live_research_feed add constraint live_research_feed_kind_check check (kind in ('catalog','odds','results','stats'));

create function scanner.live_intelligence_checkpoints(lo int, hi int, period text, kind text)
returns table(checkpoint int) language sql immutable set search_path='' as $$
 select distinct x from unnest(array[lo, (lo+hi)/2, hi, case when kind='stats' then greatest(case when period='HT' then 1 else 46 end,lo-10) else lo end,
 case when kind='stats' then greatest(case when period='HT' then 1 else 46 end,lo-5) else lo end]) x
 where x between case when period='HT' then 1 else 46 end and case when period='HT' then 44 else 89 end and lo<=hi
 order by x
$$;
create function scanner.live_intelligence_context(p_kind text)
returns jsonb language sql stable set search_path='' as $$
 with candidate as (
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
  and r.context @> jsonb_build_array(jsonb_build_object('fid',g.id,'checkpoint',p.checkpoint,'kick',g.kick))
  and (r.error is null or r.claimed_at>now()-interval '55 seconds'))
 order by p.checkpoint desc limit 1) cp
 where p_kind in ('stats','odds') and g.lid in (39,140,135,78,61,40,94,88)
 and g.kick between now()-interval '4 hours' and now() and g.hg>=0 and g.ag>=0
 and exists(select from scanner.log z where z.path='fixtures?date='||(g.kick at time zone 'UTC')::date and z.ts>now()-interval '2 minutes' and z.info='ok')
 order by g.elapsed-cp.checkpoint,g.id limit (case when p_kind='stats' then 20 else 200 end)
 ) select coalesce(jsonb_agg(jsonb_build_object('fid',id,'kick',kick,'lid',lid,'season',season,'h',h,'a',a,'status',status,'period',period,'checkpoint',checkpoint,'minute',elapsed,'hg',hg,'ag',ag,'snapshot_at',finished,'lambda_h',lh,'lambda_a',la,'model',version,'p_dynamic',pd,'p_time_only',pt) order by id),'[]'::jsonb) from candidate
$$;
create or replace function scanner.live_research_context() returns jsonb language sql stable set search_path='' as $$
 select scanner.live_intelligence_context('odds')
$$;

create function scanner.live_intelligence_budget(p_kind text) returns boolean language sql stable set search_path='' as $$
 select (select count(*) from scanner.log where ts>now()-interval '24 hours')<5100
 and (select count(*) from scanner.log where ts>now()-interval '1 minute')<45
 and (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')+
 (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')<250
 and (p_kind not in ('odds','catalog') or (select count(*) from scanner.live_research_feed where kind in ('odds','catalog') and claimed_at>now()-interval '24 hours')<110)
 and (p_kind<>'stats' or (select count(*) from scanner.live_research_feed where kind='stats' and claimed_at>now()-interval '24 hours')<120)
 and not exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 and not exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 and not exists(select 1 from scanner.log where path='research:fixtures' and ts>now()-interval '60 minutes' and info in ('rate_limited','low_remaining'))
 and not exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null)
$$;
create or replace function public.sc_live_research_feed_claim(p_token text,p_kind text)
returns bigint language plpgsql security definer set search_path='' as $$
declare cid bigint;ctx jsonb;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 if p_kind not in ('catalog','odds') then raise exception 'Bad kind';end if;
 perform pg_advisory_xact_lock(712091);
 if not scanner.live_intelligence_budget(p_kind) then return null;end if;
 if p_kind='catalog' and exists(select 1 from scanner.live_research_feed where kind='catalog' and claimed_at>now()-interval '7 days') then return null;end if;
 if p_kind='odds' then
  if exists(select 1 from scanner.live_research_feed where kind in ('odds','results') and claimed_at>now()-interval '55 seconds') then return null;end if;
  ctx:=scanner.live_research_context();if jsonb_array_length(ctx)=0 then return null;end if;
 end if;
 insert into scanner.log(path) values('research:live:'||p_kind) returning id into cid;
 insert into scanner.live_research_feed(id,kind,context) values(cid,p_kind,ctx);return cid;
end $$;
create function public.sc_live_intelligence_stats_claim(p_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cid bigint;ctx jsonb;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 perform pg_advisory_xact_lock(712091);
 if not scanner.live_intelligence_budget('stats') or exists(select 1 from scanner.live_research_feed where kind='stats' and claimed_at>now()-interval '55 seconds') then return null;end if;
 ctx:=scanner.live_intelligence_context('stats');if jsonb_array_length(ctx)=0 then return null;end if;
 insert into scanner.log(path) values('research:live:stats') returning id into cid;
 insert into scanner.live_research_feed(id,kind,context) values(cid,'stats',ctx);
 return jsonb_build_object('claim',cid,'items',ctx);
end $$;

create or replace function scanner.live_paper_due()
returns jsonb language sql stable set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(i)-'priority' order by i.priority,i.fid),'[]'::jsonb) from (
 select p.fid,p.kick,p.home_id,p.away_id,p.lid,min(p.priority) priority from (
 select p.fid,p.kick,p.home_id,p.away_id,p.lid,0 priority from scanner.live_paper_picks p where p.result_state='pending'
 union all
 select s.fid,s.kick,s.home_id,s.away_id,s.lid,1 from scanner.live_intelligence_samples s where s.result_state='pending' and s.availability='ok'
 ) p join public.sc_games g on g.id=p.fid
 where g.status in ('FT','AET','PEN','CANC','ABD','PST','AWD','WO')
 and not exists(select from scanner.live_research_feed f where f.kind='results' and f.claimed_at>now()-interval '15 minutes' and f.context @> jsonb_build_array(jsonb_build_object('fid',p.fid)))
 group by p.fid,p.kick,p.home_id,p.away_id,p.lid
 order by min(p.priority),p.fid limit 20 ) i
$$;
CREATE OR REPLACE FUNCTION public.sc_live_paper_results_claim(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare ctx jsonb; cid bigint;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 perform pg_advisory_xact_lock(712091);
 if not scanner.live_intelligence_budget('results')
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '55 seconds' and kind in('odds','results')) then return null;end if;
 ctx:=scanner.live_paper_due();if jsonb_array_length(ctx)=0 then return null;end if;
 insert into scanner.log(path) values('research:live:results') returning id into cid;
 insert into scanner.live_research_feed(id,kind,context) values(cid,'results',ctx);
 return jsonb_build_object('claim',cid,'items',ctx);
end $function$
;

create function scanner.live_intelligence_stats_valid(x jsonb,c jsonb)
returns boolean language sql stable set search_path='' as $$
 select coalesce(x#>>'{fixture,id}'=c->>'fid' and x#>>'{fixture,status,short}'=c->>'status'
 and x#>>'{fixture,status,elapsed}'=c->>'minute' and x#>>'{fixture,date}' is not null
 and (x#>>'{fixture,date}')::timestamptz=(c->>'kick')::timestamptz
 and x#>>'{league,id}'=c->>'lid' and x#>>'{league,season}'=c->>'season'
 and x#>>'{teams,home,id}'=c->>'h' and x#>>'{teams,away,id}'=c->>'a'
 and x#>>'{goals,home}'=c->>'hg' and x#>>'{goals,away}'=c->>'ag'
 and jsonb_typeof(x->'statistics')='array'
 and (select count(distinct v#>>'{team,id}') from jsonb_array_elements(case when jsonb_typeof(x->'statistics')='array' then x->'statistics' else '[]'::jsonb end) v
 where v#>>'{team,id}' in (c->>'h',c->>'a') and jsonb_typeof(v->'statistics')='array'
 and v->'statistics'<>'[]'::jsonb)=2,false)
$$;

create function scanner.live_intelligence_ingest(p_feed bigint)
returns integer language plpgsql set search_path='' as $$
declare f scanner.live_research_feed%rowtype; c jsonb; x jsonb; o jsonb; s jsonb; e jsonb; a text; r jsonb; item scanner.live_intelligence_samples%rowtype; n int:=0; u int;
begin
 select * into f from scanner.live_research_feed where id=p_feed and error is null and finished_at is not null and kind in ('stats','odds','results');
 if not found or jsonb_typeof(f.context) is distinct from 'array' or jsonb_typeof(f.payload->'response') is distinct from 'array' then return 0;end if;
 if f.kind='results' then
  for item in select p.* from scanner.live_intelligence_samples p where p.result_state='pending' and p.availability='ok' and p.captured_at<f.claimed_at
  and f.context @> jsonb_build_array(jsonb_build_object('fid',p.fid)) for update loop
   select value into x from jsonb_array_elements(f.payload->'response') where value#>>'{fixture,id}'=item.fid::text limit 1;
   r:=scanner.live_paper_result(x,item.period,item.kick,item.home_id,item.away_id,item.lid,item.hg,item.ag,item.hg+item.ag+0.5);
   if r is null then continue;end if;
   update scanner.live_intelligence_samples set result_state=r->>'state',result_feed=f.id,result_h=(r->>'h')::int,result_a=(r->>'a')::int,settled_at=f.finished_at
   where feed_id=item.feed_id and fid=item.fid and result_state='pending';
   get diagnostics u=row_count;n:=n+u;
  end loop;return n;
 end if;
 if f.finished_at>f.claimed_at+interval '35 seconds' or f.finished_at<f.claimed_at then return 0;end if;
 for c in select value from jsonb_array_elements(f.context) loop
  if c->>'checkpoint' is null then continue;end if; -- Never reconstruct older observations.
  select value into x from jsonb_array_elements(f.payload->'response') where value#>>'{fixture,id}'=c->>'fid' limit 1;
  o:=null;s:=null;e:=null;a:='no_comparable_data';
  if f.kind='odds' then
   o:=scanner.live_paper_offer(x,c,f.claimed_at,f.finished_at); if o is not null then a:='ok';end if;
  elsif f.kind='stats' then
   if scanner.live_intelligence_stats_valid(x,c) then
    s:=x->'statistics'; e:=case when jsonb_typeof(x->'events')='array' then x->'events' end; a:='ok';
   end if;
  end if;
  insert into scanner.live_intelligence_samples(feed_id,kind,fid,lid,kick,home_id,away_id,period,checkpoint,minute,hg,ag,captured_at,snapshot_at,lambda_h,lambda_a,p_dynamic,p_time_only,model,offer,stats,events,availability)
  values(f.id,f.kind,(c->>'fid')::int,(c->>'lid')::int,(c->>'kick')::timestamptz,(c->>'h')::int,(c->>'a')::int,c->>'period',(c->>'checkpoint')::int,(c->>'minute')::int,(c->>'hg')::int,(c->>'ag')::int,f.finished_at,(c->>'snapshot_at')::timestamptz,(c->>'lambda_h')::double precision,(c->>'lambda_a')::double precision,(c->>'p_dynamic')::double precision,(c->>'p_time_only')::double precision,c->>'model',o,s,e,a)
  on conflict do nothing;
  get diagnostics u=row_count;n:=n+u;
 end loop;
 return n;
end $$;
create function scanner.live_intelligence_ingest_pending() returns void language plpgsql set search_path='' as $$
declare f record;
begin
 if not pg_try_advisory_xact_lock(712092) then return;end if;
 for f in select r.id from scanner.live_research_feed r left join scanner.live_intelligence_ingestions i on i.feed_id=r.id
 where r.kind in ('stats','odds','results') and r.finished_at is not null and r.error is null and
 (i.feed_id is null or (i.error is not null and i.attempts<3 and i.processed_at<now()-interval '5 minutes'))
 order by r.id limit 20 loop
  begin
   perform scanner.live_intelligence_ingest(f.id);
   insert into scanner.live_intelligence_ingestions(feed_id) values(f.id)
   on conflict(feed_id) do update set error=null,processed_at=now(),attempts=scanner.live_intelligence_ingestions.attempts+1;
  exception when others then
   insert into scanner.live_intelligence_ingestions(feed_id,error) values(f.id,sqlstate)
   on conflict(feed_id) do update set error=excluded.error,processed_at=now(),attempts=scanner.live_intelligence_ingestions.attempts+1;
  end;
 end loop;
end $$;

-- Raw cumulative values only; missing values are NULL (never zero or terminal backfill).
create function scanner.live_intelligence_measure(s jsonb,team int,metric text)
returns numeric language sql immutable set search_path='' as $$
 select case when v->>'value' ~ '^[0-9]{1,5}(\.[0-9]{1,6})?%?$' then replace(v->>'value','%','')::numeric end
 from jsonb_array_elements(case when jsonb_typeof(s)='array' then s else '[]'::jsonb end) j
 cross join lateral jsonb_array_elements(case when jsonb_typeof(j->'statistics')='array' then j->'statistics' else '[]'::jsonb end) v
 where j#>>'{team,id}'=team::text and v->>'type'=metric limit 1
$$;
create view scanner.live_intelligence_features with (security_invoker=true) as
 select p.feed_id,p.fid,p.kick,p.lid,p.period,p.minute,p.captured_at,p.hg,p.ag,p.lambda_h,p.lambda_a,p.p_dynamic,p.p_time_only,p.model,p.result_state,p.settled_at,
 scanner.live_intelligence_measure(p.stats,p.home_id,'expected_goals') xg_h,
 scanner.live_intelligence_measure(p.stats,p.away_id,'expected_goals') xg_a,
 scanner.live_intelligence_measure(p.stats,p.home_id,'Total Shots') shots_h,
 scanner.live_intelligence_measure(p.stats,p.away_id,'Total Shots') shots_a,
 scanner.live_intelligence_measure(p.stats,p.home_id,'Shots on Goal') sot_h,
 scanner.live_intelligence_measure(p.stats,p.away_id,'Shots on Goal') sot_a,
 scanner.live_intelligence_measure(p.stats,p.home_id,'Red Cards') red_h,
 scanner.live_intelligence_measure(p.stats,p.away_id,'Red Cards') red_a,
 scanner.live_intelligence_measure(p.stats,p.home_id,'Corner Kicks') corners_h,
 scanner.live_intelligence_measure(p.stats,p.away_id,'Corner Kicks') corners_a,
 scanner.live_intelligence_measure(p.stats,p.home_id,'Ball Possession') possession_h,
 scanner.live_intelligence_measure(p.stats,p.away_id,'Ball Possession') possession_a,
 prev.minute previous_minute, prev.captured_at previous_captured_at,
 case when scanner.live_intelligence_measure(p.stats,p.home_id,'expected_goals')>=scanner.live_intelligence_measure(prev.stats,p.home_id,'expected_goals') then scanner.live_intelligence_measure(p.stats,p.home_id,'expected_goals')-scanner.live_intelligence_measure(prev.stats,p.home_id,'expected_goals') end delta_xg_h,
 case when scanner.live_intelligence_measure(p.stats,p.away_id,'expected_goals')>=scanner.live_intelligence_measure(prev.stats,p.away_id,'expected_goals') then scanner.live_intelligence_measure(p.stats,p.away_id,'expected_goals')-scanner.live_intelligence_measure(prev.stats,p.away_id,'expected_goals') end delta_xg_a,
 case when scanner.live_intelligence_measure(p.stats,p.home_id,'Shots on Goal')>=scanner.live_intelligence_measure(prev.stats,p.home_id,'Shots on Goal') then scanner.live_intelligence_measure(p.stats,p.home_id,'Shots on Goal')-scanner.live_intelligence_measure(prev.stats,p.home_id,'Shots on Goal') end delta_sot_h,
 case when scanner.live_intelligence_measure(p.stats,p.away_id,'Shots on Goal')>=scanner.live_intelligence_measure(prev.stats,p.away_id,'Shots on Goal') then scanner.live_intelligence_measure(p.stats,p.away_id,'Shots on Goal')-scanner.live_intelligence_measure(prev.stats,p.away_id,'Shots on Goal') end delta_sot_a
 from scanner.live_intelligence_samples p
 left join lateral(select q.minute,q.captured_at,q.stats from scanner.live_intelligence_samples q
 where q.fid=p.fid and q.kick=p.kick and q.period=p.period and q.kind='stats' and q.availability='ok' and q.captured_at<p.captured_at and p.minute-q.minute between 4 and 6
 order by abs(p.minute-q.minute-5),q.captured_at desc limit 1) prev on true
 where p.kind='stats' and p.availability='ok';
revoke all on scanner.live_intelligence_features from public,anon,authenticated;

-- Existing worker is called once per tick. Paper odds are handled before statistics.
create or replace function scanner.live_research_wake() returns void language plpgsql security definer set search_path='' as $$
declare has_results boolean;has_odds boolean;has_stats boolean;
begin
 perform scanner.live_intelligence_ingest_pending();
 if not scanner.live_intelligence_budget('results') then return;end if;
 has_results:=jsonb_array_length(scanner.live_paper_due())>0;
 has_odds:=scanner.live_intelligence_budget('odds') and jsonb_array_length(scanner.live_research_context())>0;
 has_stats:=scanner.live_intelligence_budget('stats') and jsonb_array_length(scanner.live_intelligence_context('stats'))>0;
 if not (has_results or has_odds or has_stats) then return;end if;
 perform net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-live-research',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:=jsonb_build_object('kind','cycle','results',has_results,'odds',has_odds,'stats',has_stats),timeout_milliseconds:=60000);
end $$;

create view scanner.live_intelligence_deltas with (security_invoker=true) as
 select p.feed_id,p.fid,p.kick,p.period,p.minute,p.captured_at,w.window_minutes,prev.minute prior_minute,prev.captured_at prior_at,
 case when scanner.live_intelligence_measure(p.stats,p.home_id,'expected_goals')>=scanner.live_intelligence_measure(prev.stats,p.home_id,'expected_goals') then scanner.live_intelligence_measure(p.stats,p.home_id,'expected_goals')-scanner.live_intelligence_measure(prev.stats,p.home_id,'expected_goals') end delta_xg_h,
 case when scanner.live_intelligence_measure(p.stats,p.away_id,'expected_goals')>=scanner.live_intelligence_measure(prev.stats,p.away_id,'expected_goals') then scanner.live_intelligence_measure(p.stats,p.away_id,'expected_goals')-scanner.live_intelligence_measure(prev.stats,p.away_id,'expected_goals') end delta_xg_a,
 case when scanner.live_intelligence_measure(p.stats,p.home_id,'Total Shots')>=scanner.live_intelligence_measure(prev.stats,p.home_id,'Total Shots') then scanner.live_intelligence_measure(p.stats,p.home_id,'Total Shots')-scanner.live_intelligence_measure(prev.stats,p.home_id,'Total Shots') end delta_shots_h,
 case when scanner.live_intelligence_measure(p.stats,p.away_id,'Total Shots')>=scanner.live_intelligence_measure(prev.stats,p.away_id,'Total Shots') then scanner.live_intelligence_measure(p.stats,p.away_id,'Total Shots')-scanner.live_intelligence_measure(prev.stats,p.away_id,'Total Shots') end delta_shots_a
 from scanner.live_intelligence_samples p cross join (values(5),(10),(15)) w(window_minutes)
 cross join lateral(select q.minute,q.captured_at,q.stats from scanner.live_intelligence_samples q
 where q.fid=p.fid and q.kick=p.kick and q.period=p.period and q.kind='stats' and q.availability='ok' and q.captured_at<p.captured_at
 and p.minute-q.minute between w.window_minutes-1 and w.window_minutes+1
 order by abs(p.minute-q.minute-w.window_minutes),q.captured_at desc limit 1) prev
 where p.kind='stats' and p.availability='ok';
create view scanner.live_intelligence_quote_features with (security_invoker=true) as
 select o.feed_id odds_feed,o.fid,o.kick,o.period,o.minute,o.captured_at,(o.offer->>'provider_at')::timestamptz provider_at,
 (o.offer->>'price')::numeric price,o.p_dynamic,o.p_time_only,o.result_state,o.settled_at,
 p.feed_id stats_feed,p.minute stats_minute,p.captured_at stats_at,
 extract(epoch from o.captured_at-p.captured_at) stats_lag_seconds
 from scanner.live_intelligence_samples o
 join lateral (select f.* from scanner.live_intelligence_features f
 where f.fid=o.fid and f.kick=o.kick and f.period=o.period and f.hg=o.hg and f.ag=o.ag
 and f.minute between o.minute-6 and o.minute and f.captured_at<=(o.offer->>'provider_at')::timestamptz
 and f.captured_at>=o.captured_at-interval '8 minutes'
 order by f.captured_at desc limit 1) p on true
 where o.kind='odds' and o.availability='ok';
revoke all on scanner.live_intelligence_deltas,scanner.live_intelligence_quote_features from public,anon,authenticated;

create or replace function public.sc_live_research_status()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return jsonb_build_object('status','research','live_ready',false,'sample',(select count(*) from scanner.live_research_games where state='ready'),'invalid',(select count(*) from scanner.live_research_games where state='invalid'),'leagues',8,
 'fit',(select fit-'dynamic'-'time_only' from scanner.live_research_fits where version='dixon_robinson_minute_v1'),'validation',(select validation from scanner.live_research_fits where version='dixon_robinson_minute_v1'),
 'live_captures',(select count(*) from scanner.live_research_feed where kind='odds' and finished_at is not null and error is null),
 'recent_calls',(select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')+(select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours'),'limit',250,
 'catalog',(select coalesce(jsonb_agg(x),'[]'::jsonb) from scanner.live_research_feed d cross join lateral jsonb_array_elements(d.payload->'response') x where d.kind='catalog' and x->>'id' in ('24','25','49','69')),
 'intelligence',jsonb_build_object(
 'mode','shadow','odds_limit',110,'stats_limit',120,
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
end $$;
revoke all on function scanner.live_intelligence_checkpoints(int,int,text,text),scanner.live_intelligence_context(text),scanner.live_intelligence_budget(text),scanner.live_intelligence_stats_valid(jsonb,jsonb),scanner.live_intelligence_ingest(bigint),scanner.live_intelligence_ingest_pending(),scanner.live_intelligence_measure(jsonb,int,text) from public,anon,authenticated;
revoke all on function public.sc_live_intelligence_stats_claim(text) from public,anon,authenticated;
grant execute on function public.sc_live_intelligence_stats_claim(text) to service_role;
CREATE OR REPLACE FUNCTION scanner.live_paper_push_payload(p scanner.live_paper_picks)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object('fid',p.fid,'lid',p.lid,'day',(p.kick at time zone 'America/Mexico_City')::date,
 'title','⚽ OMG '||p.period||' · Señal experimental',
 'body',p.home_name||' '||p.hg||'–'||p.ag||' '||p.away_name||' · '||p.minute||'′'||E'\nOver '||round(p.line,1)||' '||p.period||' · Cuota '||p.price::text||' · Prob. '||round((p.probability*100)::numeric,1)||'% · EV '||round((p.ev*100)::numeric,1)||'%'||E'\nSimulación · Cuota capturada '||to_char(p.provider_at at time zone 'America/Mexico_City','HH24:MI:SS')||' · Caduca pronto')
$function$
;
CREATE OR REPLACE FUNCTION public.sc_live_research_claim(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare ids integer[]; claim_id bigint;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied'; end if;
 perform pg_advisory_xact_lock(712091);
 if not scanner.live_intelligence_budget('results') or (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=45
 or (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')>=40
 or exists(select 1 from scanner.log where path='research:fixtures' and ts>now()-interval '60 minutes' and info in ('rate_limited','low_remaining'))
 or exists(select 1 from scanner.live_research_games where state='claimed') then return null; end if;
 select array_agg(fid order by fid) into ids from (select fid from scanner.live_research_games where state='pending' order by kick,fid limit 20 for update skip locked) s;
 if ids is null then return null; end if;
 insert into scanner.log(path) values('research:fixtures') returning id into claim_id;
 update scanner.live_research_games set claim=claim_id,state='claimed' where fid=any(ids);
 return jsonb_build_object('claim',claim_id,'items',(select jsonb_agg(jsonb_build_object('fid',fid,'h',h,'a',a,'hg',hg,'ag',ag)) from scanner.live_research_games where claim=claim_id));
end $function$
;

-- Fail the migration if checkpoint or authorization contracts are broken.
do $$
begin
 if (select array_agg(checkpoint order by checkpoint) from scanner.live_intelligence_checkpoints(30,40,'HT','stats')) is distinct from array[20,25,30,35,40] then raise exception 'HT checkpoints';end if;
 if (select array_agg(checkpoint order by checkpoint) from scanner.live_intelligence_checkpoints(70,80,'FT','odds')) is distinct from array[70,75,80] then raise exception 'FT checkpoints';end if;
 if (select array_agg(checkpoint order by checkpoint) from scanner.live_intelligence_checkpoints(78,78,'FT','odds')) is distinct from array[78] then raise exception 'Exact minute';end if;
 if has_function_privilege('authenticated','public.sc_live_intelligence_stats_claim(text)','EXECUTE') or has_function_privilege('anon','public.sc_live_intelligence_stats_claim(text)','EXECUTE') or has_table_privilege('authenticated','scanner.live_intelligence_samples','SELECT') then raise exception 'Private collector exposed';end if;
 if jsonb_typeof(scanner.live_intelligence_context('odds')) is distinct from 'array' or jsonb_typeof(scanner.live_intelligence_context('stats')) is distinct from 'array' or jsonb_typeof(scanner.live_paper_due()) is distinct from 'array' then raise exception 'Context contract';end if;
end $$;
