
alter table scanner.live_paper_bots add column minute_min integer,add column minute_max integer,add column price_min numeric not null default 1.01,add column price_max numeric not null default 100;
update scanner.live_paper_bots set minute_min=case period when 'HT' then 30 else 70 end,minute_max=case period when 'HT' then 40 else 80 end where minute_min is null or minute_max is null;
alter table scanner.live_paper_bots alter column minute_min set not null,alter column minute_max set not null,
 add constraint live_paper_bot_minute_range check(minute_min<=minute_max and ((period='HT' and minute_min>=1 and minute_max<=44) or (period='FT' and minute_min>=46 and minute_max<=89))),
 add constraint live_paper_bot_price_range check(price_min>=1.01 and price_max<=100 and price_min<=price_max);
alter table scanner.live_paper_picks add column minute_min_at integer,add column minute_max_at integer,add column price_min_at numeric,add column price_max_at numeric;
update scanner.live_paper_picks set minute_min_at=case period when 'HT' then 30 else 70 end,minute_max_at=case period when 'HT' then 40 else 80 end,price_min_at=1.00001,price_max_at=100 where minute_min_at is null;
alter table scanner.live_paper_picks alter column minute_min_at set not null,alter column minute_max_at set not null,alter column price_min_at set not null,alter column price_max_at set not null,
 drop constraint live_paper_picks_check1,
 add constraint live_paper_pick_period check((period='HT' and minute between 1 and 44 and market_id in(24,49)) or (period='FT' and minute between 46 and 89 and market_id in(25,36))),
 add constraint live_paper_pick_entry_rules check(minute between minute_min_at and minute_max_at and price between price_min_at and price_max_at and price_min_at>1 and price_max_at<=100 and ((period='HT' and minute_min_at>=1 and minute_max_at<=44) or (period='FT' and minute_min_at>=46 and minute_max_at<=89)));
CREATE OR REPLACE FUNCTION scanner.live_paper_offer(x jsonb, c jsonb, claim_at timestamp with time zone, finish_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare ts timestamptz; p text; target numeric; q jsonb;
begin
 if x is null or c is null or claim_at is null or finish_at is null or finish_at<claim_at or finish_at>claim_at+interval '35 seconds' then return null;end if;
 if x#>>'{fixture,id}' is distinct from c->>'fid' or x#>>'{league,id}' is distinct from c->>'lid' or x#>>'{league,season}' is distinct from c->>'season'
 or x#>>'{teams,home,id}' is distinct from c->>'h' or x#>>'{teams,away,id}' is distinct from c->>'a'
 or x#>>'{teams,home,goals}' is distinct from c->>'hg' or x#>>'{teams,away,goals}' is distinct from c->>'ag' 
 or x#>>'{fixture,status,elapsed}' is distinct from c->>'minute'
 or x#>'{status,stopped}' is distinct from 'false'::jsonb or x#>'{status,blocked}' is distinct from 'false'::jsonb or x#>'{status,finished}' is distinct from 'false'::jsonb then return null;end if;
 if c->>'status'='1H' and (c->>'minute')::int between 1 and 44 and lower(x#>>'{fixture,status,long}') in ('first half','1st half') then p:='HT';
 elsif c->>'status'='2H' and (c->>'minute')::int between 46 and 89 and lower(x#>>'{fixture,status,long}') in ('second half','2nd half') then p:='FT';
 else return null;end if;
 if coalesce(x->>'update','') !~ '^\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$' then return null;end if;
 ts:=(x->>'update')::timestamptz;
 if ts<claim_at-interval '75 seconds' or ts>finish_at+interval '2 seconds' then return null;end if;
 target:=(c->>'hg')::int+(c->>'ag')::int+0.5;
 select jsonb_build_object('market_id',m->>'id','market_name',m->>'name','line',target,'price',v->>'odd','provider_at',ts,'raw',v)
 into q from jsonb_array_elements(case when jsonb_typeof(x->'odds')='array' then x->'odds' else '[]'::jsonb end) m
 cross join lateral jsonb_array_elements(case when jsonb_typeof(m->'values')='array' then m->'values' else '[]'::jsonb end) v
 where ((p='HT' and ((m->>'id'='49' and m->>'name'='Over/Under (1st Half)') or (m->>'id'='24' and m->>'name'='Over/Under Line (1st Half)')))
 or (p='FT' and ((m->>'id'='25' and m->>'name'='Match Goals') or (m->>'id'='36' and m->>'name'='Over/Under Line'))))
 and v->'suspended'='false'::jsonb and coalesce(v->'main','null'::jsonb) in ('true'::jsonb,'null'::jsonb)
 and (
  (lower(v->>'value')='over' and case when v->>'handicap' ~ '^\d{1,2}(\.\d{1,2})?$' then (v->>'handicap')::numeric=target else false end)
  or (lower(v->>'value') ~ '^over [0-9]{1,2}\.5$' and substring(lower(v->>'value') from 6)::numeric=target and (v->>'handicap' is null or case when v->>'handicap' ~ '^\d{1,2}(\.\d{1,2})?$' then (v->>'handicap')::numeric=target else false end))
 )
 and case when v->>'odd' ~ '^\d{1,3}(\.\d{1,5})?$' then (v->>'odd')::numeric>1 and (v->>'odd')::numeric<=100 and (v->>'odd')::numeric between coalesce((c->>'price_min')::numeric,1.00001) and coalesce((c->>'price_max')::numeric,100) else false end
 order by case when m->>'id' in ('25','49') then 0 else 1 end, (v->>'odd')::numeric asc limit 1;
 return q;
exception when data_exception then return null;
end $function$
;
CREATE OR REPLACE FUNCTION scanner.live_research_context()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select coalesce(jsonb_agg(jsonb_build_object('fid',g.id,'kick',g.kick,'lid',g.lid,'status',g.status,'minute',g.elapsed,'hg',g.hg,'ag',g.ag,'snapshot_at',s.finished,'lambda_h',s.lh,'lambda_a',s.la,'model',f.version,'p_dynamic',scanner.live_research_p_goal(s.lh,s.la,g.elapsed,g.hg,g.ag,case when g.status='1H' then 'HT' else 'FT' end,f.fit#>'{dynamic,beta}'),'p_time_only',scanner.live_research_p_goal(s.lh,s.la,g.elapsed,g.hg,g.ag,case when g.status='1H' then 'HT' else 'FT' end,f.fit#>'{time_only,beta}')) order by g.id),'[]'::jsonb)
 from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
 join scanner.live_research_fits f on f.version='dixon_robinson_minute_v1'
 join scanner.live_paper_bots b on b.active and ((b.period='HT' and g.status='1H') or (b.period='FT' and g.status='2H')) and g.elapsed between b.minute_min and b.minute_max
 cross join lateral (
  select c.finished,(c.model_snapshot->>'home_lambda')::double precision lh,(c.model_snapshot->>'away_lambda')::double precision la from scanner.odds_checks c
  where c.fid=g.id and c.kickoff=g.kick and c.finished<g.kick and c.error is null and (c.model_snapshot->>'home_n')::int>=4 and (c.model_snapshot->>'away_n')::int>=4 and (c.model_snapshot->>'home_lambda')::double precision>0 and (c.model_snapshot->>'away_lambda')::double precision>0
  order by c.finished desc limit 1
 ) s
 where not exists(select from scanner.live_paper_picks p where p.period=b.period and p.fid=g.id) and g.lid in (39,140,135,78,61,40,94,88)
 and g.kick between now()-interval '4 hours' and now() and g.hg>=0 and g.ag>=0
 and exists(select from scanner.log z where z.path='fixtures?date='||(g.kick at time zone 'UTC')::date and z.ts>now()-interval '2 minutes' and z.info='ok')
$function$
;
CREATE OR REPLACE FUNCTION public.sc_live_paper_record(p_token text, p_claim bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f scanner.live_research_feed%rowtype; c jsonb; x jsonb; offer jsonb; g public.sc_games%rowtype; b scanner.live_paper_bots%rowtype; p text; n int:=0; inserted int;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 select * into f from scanner.live_research_feed where id=p_claim and kind='odds' and error is null and finished_at between now()-interval '20 seconds' and now();
 if not found or jsonb_typeof(f.context)<>'array' or jsonb_typeof(f.payload->'response')<>'array' then return 0;end if;
 for c in select value from jsonb_array_elements(f.context) loop
  p:=case c->>'status' when '1H' then 'HT' when '2H' then 'FT' end;
  select * into b from scanner.live_paper_bots where period=p and active and updated_at<=f.claimed_at for share;
  if not found or (c->>'minute')::int not between b.minute_min and b.minute_max then continue;end if;
  select * into g from public.sc_games where id=(c->>'fid')::int and kick=(c->>'kick')::timestamptz and lid=(c->>'lid')::int and status=c->>'status' and elapsed=(c->>'minute')::int and hg=(c->>'hg')::int and ag=(c->>'ag')::int;
  if not found then continue;end if;
  if exists(select from scanner.live_paper_picks a where a.period=p and a.fid=g.id) then continue;end if;
  select value into x from jsonb_array_elements(f.payload->'response') where value#>>'{fixture,id}'=g.id::text limit 1;
  if not found then continue;end if;
  offer:=scanner.live_paper_offer(x,c||jsonb_build_object('h',g.h,'a',g.a,'season',g.season,'price_min',b.price_min,'price_max',b.price_max),f.claimed_at,f.finished_at);
  if offer is null or (offer->>'price')::numeric not between b.price_min and b.price_max or c->>'p_dynamic' is null or c->>'p_time_only' is null or (c->>'p_dynamic')::double precision not between 0.000001 and 0.999999 or (c->>'p_time_only')::double precision not between 0.000001 and 0.999999 or ((c->>'p_dynamic')::double precision*(offer->>'price')::double precision-1)*100+1e-9<b.min_ev then continue;end if;
  insert into scanner.live_paper_picks(period,fid,lid,kick,home_id,away_id,home_name,away_name,feed_id,captured_at,provider_at,minute,hg,ag,market_id,line,price,probability,p_time_only,model,min_ev,quote,minute_min_at,minute_max_at,price_min_at,price_max_at)
  values(p,g.id,g.lid,g.kick,g.h,g.a,g.home,g.away,f.id,f.finished_at,(offer->>'provider_at')::timestamptz,g.elapsed,g.hg,g.ag,(offer->>'market_id')::int,(offer->>'line')::numeric,(offer->>'price')::numeric,(c->>'p_dynamic')::double precision,(c->>'p_time_only')::double precision,c->>'model',b.min_ev,offer,b.minute_min,b.minute_max,b.price_min,b.price_max)
  on conflict do nothing;
  get diagnostics inserted=row_count;n:=n+inserted;
 end loop;return n;
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_live_paper_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return coalesce((select jsonb_agg(to_jsonb(b)||jsonb_build_object('summary',
  (select jsonb_build_object('pending',count(*) filter(where result_state='pending'),'won',count(*) filter(where result_state='won'),'lost',count(*) filter(where result_state='lost'),'void',count(*) filter(where result_state='void'),'profit',coalesce(sum(profit),0),'roi',case when count(*) filter(where result_state in('won','lost'))>0 then sum(profit)*100/count(*) filter(where result_state in('won','lost')) end) from scanner.live_paper_picks a where a.period=b.period),
  'picks',(select coalesce(jsonb_agg(to_jsonb(i) order by i.captured_at desc),'[]'::jsonb) from (select p.fid,p.home_name,p.away_name,l.name league,p.captured_at,p.provider_at,p.minute,p.hg,p.ag,p.line,p.price,p.probability,p.p_time_only,p.ev,p.min_ev,p.result_state,p.result_h,p.result_a,p.result_note,p.profit,p.settled_at,p.model,p.minute_min_at,p.minute_max_at,p.price_min_at,p.price_max_at from scanner.live_paper_picks p left join public.sc_leagues l on l.id=p.lid where p.period=b.period order by p.captured_at desc limit 100)i)
 ) order by b.period desc) from scanner.live_paper_bots b),'[]'::jsonb);
end $function$
;
create function public.sc_live_paper_config_v2(p_period text,p_active boolean,p_min_ev numeric,p_minute_min integer,p_minute_max integer,p_price_min numeric,p_price_max numeric,p_updated_at timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t timestamptz;
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 if p_period is null or p_period not in ('HT','FT') or p_active is null or p_min_ev is null or p_min_ev not between 0 and 100
 or p_minute_min is null or p_minute_max is null or p_minute_min>p_minute_max
 or not ((p_period='HT' and p_minute_min>=1 and p_minute_max<=44) or (p_period='FT' and p_minute_min>=46 and p_minute_max<=89))
 or p_price_min is null or p_price_max is null or p_price_min<1.01 or p_price_max>100 or p_price_min>p_price_max
 or p_updated_at is null then raise exception 'Reglas inválidas';end if;
 update scanner.live_paper_bots set active=p_active,min_ev=p_min_ev,minute_min=p_minute_min,minute_max=p_minute_max,price_min=p_price_min,price_max=p_price_max,updated_at=clock_timestamp()
 where period=p_period and updated_at=p_updated_at returning updated_at into t;
 if not found then raise exception 'Las reglas cambiaron. Actualiza y vuelve a guardar';end if;
 return jsonb_build_object('ok',true,'updated_at',t);
end $$;
revoke all on function public.sc_live_paper_config_v2(text,boolean,numeric,integer,integer,numeric,numeric,timestamptz) from public,anon;
grant execute on function public.sc_live_paper_config_v2(text,boolean,numeric,integer,integer,numeric,numeric,timestamptz) to authenticated;
notify pgrst,'reload schema';
