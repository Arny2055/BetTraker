
-- Isolated owner-only simulated in-play bots. No writes to sc_bots/sc_picks or Telegram.
create table scanner.live_paper_bots(
 period text primary key check(period in ('HT','FT')),
 active boolean not null default false,
 min_ev numeric not null default 3 check(min_ev between 0 and 100),
 updated_at timestamptz not null default now()
);
insert into scanner.live_paper_bots(period) values('HT'),('FT');
create table scanner.live_paper_picks(
 period text not null references scanner.live_paper_bots(period),
 fid integer not null references public.sc_games(id),lid integer not null, kick timestamptz not null,
 home_id integer not null,away_id integer not null,
 home_name text not null,away_name text not null,
 feed_id bigint not null references scanner.live_research_feed(id),
 captured_at timestamptz not null, provider_at timestamptz not null, recorded_at timestamptz not null default now(),
 minute integer not null, hg integer not null check(hg>=0),ag integer not null check(ag>=0),
 market_id integer not null, selection text not null default 'Over', line numeric not null check(line=hg+ag+0.5),
 price numeric not null check(price>1 and price<=100),
 probability double precision not null check(probability>0 and probability<1),
 p_time_only double precision not null check(p_time_only>0 and p_time_only<1),
 model text not null, min_ev numeric not null, ev double precision generated always as (probability*price::double precision-1) stored,
 stake numeric not null default 1 check(stake=1), quote jsonb not null,
 result_state text not null default 'pending' check(result_state in ('pending','won','lost','void')),
 result_feed bigint references scanner.live_research_feed(id), settled_at timestamptz, result_h integer,result_a integer, result_note text,
 profit numeric generated always as (case result_state when 'won' then stake*(price-1) when 'lost' then -stake when 'void' then 0 else null end) stored,
 primary key(period,fid),
 check((period='HT' and minute between 30 and 40 and market_id in(24,49)) or (period='FT' and minute between 70 and 80 and market_id in(25,36)))
);
create index live_paper_pending on scanner.live_paper_picks(fid) where result_state='pending';
alter table scanner.live_paper_bots enable row level security;
alter table scanner.live_paper_picks enable row level security;
revoke all on scanner.live_paper_bots,scanner.live_paper_picks from public,anon,authenticated;
alter table scanner.live_research_feed drop constraint live_research_feed_kind_check;
alter table scanner.live_research_feed add constraint live_research_feed_kind_check check(kind in ('catalog','odds','results'));
-- Pure parser. Never assumes a house, imprecise line, suspended quote or mismatched game state.
create function scanner.live_paper_offer(x jsonb,c jsonb,claim_at timestamptz,finish_at timestamptz)
returns jsonb language plpgsql stable set search_path='' as $$
declare ts timestamptz; p text; target numeric; q jsonb;
begin
 if x is null or c is null or claim_at is null or finish_at is null or finish_at<claim_at or finish_at>claim_at+interval '35 seconds' then return null;end if;
 if x#>>'{fixture,id}' is distinct from c->>'fid' or x#>>'{league,id}' is distinct from c->>'lid' or x#>>'{league,season}' is distinct from c->>'season'
 or x#>>'{teams,home,id}' is distinct from c->>'h' or x#>>'{teams,away,id}' is distinct from c->>'a'
 or x#>>'{teams,home,goals}' is distinct from c->>'hg' or x#>>'{teams,away,goals}' is distinct from c->>'ag' 
 or x#>>'{fixture,status,elapsed}' is distinct from c->>'minute'
 or x#>'{status,stopped}' is distinct from 'false'::jsonb or x#>'{status,blocked}' is distinct from 'false'::jsonb or x#>'{status,finished}' is distinct from 'false'::jsonb then return null;end if;
 if c->>'status'='1H' and (c->>'minute')::int between 30 and 40 and lower(x#>>'{fixture,status,long}') in ('first half','1st half') then p:='HT';
 elsif c->>'status'='2H' and (c->>'minute')::int between 70 and 80 and lower(x#>>'{fixture,status,long}') in ('second half','2nd half') then p:='FT';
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
 and case when v->>'odd' ~ '^\d{1,3}(\.\d{1,5})?$' then (v->>'odd')::numeric>1 and (v->>'odd')::numeric<=100 else false end
 order by case when m->>'id' in ('25','49') then 0 else 1 end, (v->>'odd')::numeric asc limit 1;
 return q;
exception when data_exception then return null;
end $$;
create function public.sc_live_paper_record(p_token text,p_claim bigint)
returns integer language plpgsql security definer set search_path='' as $$
declare f scanner.live_research_feed%rowtype; c jsonb; x jsonb; offer jsonb; g public.sc_games%rowtype; b scanner.live_paper_bots%rowtype; p text; n int:=0; inserted int;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 select * into f from scanner.live_research_feed where id=p_claim and kind='odds' and error is null and finished_at between now()-interval '20 seconds' and now();
 if not found or jsonb_typeof(f.context)<>'array' or jsonb_typeof(f.payload->'response')<>'array' then return 0;end if;
 for c in select value from jsonb_array_elements(f.context) loop
  p:=case c->>'status' when '1H' then 'HT' when '2H' then 'FT' end;
  select * into b from scanner.live_paper_bots where period=p and active and updated_at<=f.claimed_at for share;
  if not found then continue;end if;
  select * into g from public.sc_games where id=(c->>'fid')::int and kick=(c->>'kick')::timestamptz and lid=(c->>'lid')::int and status=c->>'status' and elapsed=(c->>'minute')::int and hg=(c->>'hg')::int and ag=(c->>'ag')::int;
  if not found then continue;end if;
  if exists(select from scanner.live_paper_picks a where a.period=p and a.fid=g.id) then continue;end if;
  select value into x from jsonb_array_elements(f.payload->'response') where value#>>'{fixture,id}'=g.id::text limit 1;
  if not found then continue;end if;
  offer:=scanner.live_paper_offer(x,c||jsonb_build_object('h',g.h,'a',g.a,'season',g.season),f.claimed_at,f.finished_at);
  if offer is null or c->>'p_dynamic' is null or c->>'p_time_only' is null or (c->>'p_dynamic')::double precision not between 0.000001 and 0.999999 or (c->>'p_time_only')::double precision not between 0.000001 and 0.999999 or ((c->>'p_dynamic')::double precision*(offer->>'price')::double precision-1)*100+1e-9<b.min_ev then continue;end if;
  insert into scanner.live_paper_picks(period,fid,lid,kick,home_id,away_id,home_name,away_name,feed_id,captured_at,provider_at,minute,hg,ag,market_id,line,price,probability,p_time_only,model,min_ev,quote)
  values(p,g.id,g.lid,g.kick,g.h,g.a,g.home,g.away,f.id,f.finished_at,(offer->>'provider_at')::timestamptz,g.elapsed,g.hg,g.ag,(offer->>'market_id')::int,(offer->>'line')::numeric,(offer->>'price')::numeric,(c->>'p_dynamic')::double precision,(c->>'p_time_only')::double precision,c->>'model',b.min_ev,offer)
  on conflict do nothing;
  get diagnostics inserted=row_count;n:=n+inserted;
 end loop;return n;
end $$;
create function scanner.live_paper_due() returns jsonb language sql stable set search_path='' as $$
select coalesce(jsonb_agg(to_jsonb(i)),'[]'::jsonb)
from (select distinct p.fid,p.kick,p.home_id,p.away_id,p.lid
 from scanner.live_paper_picks p join public.sc_games g on g.id=p.fid
 where p.result_state='pending'
 and g.status in ('FT','AET','PEN','CANC','ABD','PST','AWD','WO')
 and not exists(select from scanner.live_research_feed f where f.kind='results' and f.claimed_at>now()-interval '15 minutes' and f.context @> jsonb_build_array(jsonb_build_object('fid',p.fid)))
 order by p.fid limit 20)i
$$;
create function public.sc_live_paper_results_claim(p_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb; cid bigint;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 perform pg_advisory_xact_lock(712091);
 if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=45
 or (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')>=60
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 or exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null)
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '55 seconds' and kind in('odds','results')) then return null;end if;
 ctx:=scanner.live_paper_due();if jsonb_array_length(ctx)=0 then return null;end if;
 insert into scanner.log(path) values('research:live:results') returning id into cid;
 insert into scanner.live_research_feed(id,kind,context) values(cid,'results',ctx);
 return jsonb_build_object('claim',cid,'items',ctx);
end $$;
create function scanner.live_paper_result(x jsonb,p text,k timestamptz,h integer,a integer,l integer,eh integer,ea integer,line numeric)
returns jsonb language plpgsql stable set search_path='' as $$
declare s text; rh int;ra int;
begin
 if x is null or x#>>'{teams,home,id}' is distinct from h::text or x#>>'{teams,away,id}' is distinct from a::text or x#>>'{league,id}' is distinct from l::text then return null;end if;
 s:=x#>>'{fixture,status,short}';
 if s in ('CANC','ABD','PST','AWD','WO') then return jsonb_build_object('state','void','note',s);end if;
 if (x#>>'{fixture,date}')::timestamptz is distinct from k or s is null or s not in ('FT','AET','PEN') then return null;end if;
 if p='HT' then rh:=(x#>>'{score,halftime,home}')::int;ra:=(x#>>'{score,halftime,away}')::int;
 elsif p='FT' then rh:=(x#>>'{score,fulltime,home}')::int;ra:=(x#>>'{score,fulltime,away}')::int;else return null;end if;
 if rh is null or ra is null or rh<0 or ra<0 then return null;end if;
 if rh<eh or ra<ea then return jsonb_build_object('state','void','h',rh,'a',ra,'note','Marcador de entrada corregido');end if;
 return jsonb_build_object('state',case when rh+ra>line then 'won' else 'lost' end,'h',rh,'a',ra,'note','Resultado oficial');
exception when data_exception then return null;
end $$;
create function public.sc_live_paper_settle(p_token text,p_claim bigint)
returns integer language plpgsql security definer set search_path='' as $$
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
  update scanner.live_paper_picks set result_state=r->>'state',result_feed=f.id,settled_at=f.finished_at,result_h=(r->>'h')::int,result_a=(r->>'a')::int,result_note=r->>'note' where period=p.period and fid=p.fid and result_state='pending';
  get diagnostics u=row_count;n:=n+u;
 end loop;return n;
end $$;
-- Results have priority; reserve 8 of the 60 rolling calls for confirmed settlements.
create or replace function scanner.live_research_wake() returns void language plpgsql security definer set search_path='' as $$
declare kind text; used int;
begin
 select count(*) into used from scanner.live_research_feed where claimed_at>now()-interval '24 hours';
 if used>=60 or (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or exists(select from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 or exists(select from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited')) then return;end if;
 if jsonb_array_length(scanner.live_paper_due())>0 then kind:='results';
 elsif used<52 and jsonb_array_length(scanner.live_research_context())>0 then kind:='odds';
 else return;end if;
 perform net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-live-research',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:=jsonb_build_object('kind',kind),timeout_milliseconds:=35000);
end $$;
create function public.sc_live_paper_config(p_period text,p_active boolean,p_min_ev numeric)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 if p_period not in ('HT','FT') or p_active is null or p_min_ev is null or p_min_ev not between 0 and 100 then raise exception 'Invalid config';end if;
 update scanner.live_paper_bots set active=p_active,min_ev=p_min_ev,updated_at=now() where period=p_period;
 return jsonb_build_object('ok',true);
end $$;
create function public.sc_live_paper_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return coalesce((select jsonb_agg(to_jsonb(b)||jsonb_build_object('summary',
  (select jsonb_build_object('pending',count(*) filter(where result_state='pending'),'won',count(*) filter(where result_state='won'),'lost',count(*) filter(where result_state='lost'),'void',count(*) filter(where result_state='void'),'profit',coalesce(sum(profit),0),'roi',case when count(*) filter(where result_state in('won','lost'))>0 then sum(profit)*100/count(*) filter(where result_state in('won','lost')) end) from scanner.live_paper_picks a where a.period=b.period),
  'picks',(select coalesce(jsonb_agg(to_jsonb(i) order by i.captured_at desc),'[]'::jsonb) from (select p.fid,p.home_name,p.away_name,l.name league,p.captured_at,p.provider_at,p.minute,p.hg,p.ag,p.line,p.price,p.probability,p.p_time_only,p.ev,p.min_ev,p.result_state,p.result_h,p.result_a,p.result_note,p.profit,p.settled_at,p.model from scanner.live_paper_picks p left join public.sc_leagues l on l.id=p.lid where p.period=b.period order by p.captured_at desc limit 100)i)
 ) order by b.period desc) from scanner.live_paper_bots b),'[]'::jsonb);
end $$;
revoke all on function scanner.live_paper_offer(jsonb,jsonb,timestamptz,timestamptz),scanner.live_paper_due(),scanner.live_paper_result(jsonb,text,timestamptz,integer,integer,integer,integer,integer,numeric) from public,anon,authenticated;
revoke all on function public.sc_live_paper_record(text,bigint),public.sc_live_paper_results_claim(text),public.sc_live_paper_settle(text,bigint) from public,anon,authenticated;
grant execute on function public.sc_live_paper_record(text,bigint),public.sc_live_paper_results_claim(text),public.sc_live_paper_settle(text,bigint) to service_role;
revoke all on function public.sc_live_paper_config(text,boolean,numeric),public.sc_live_paper_status() from public,anon;
grant execute on function public.sc_live_paper_config(text,boolean,numeric),public.sc_live_paper_status() to authenticated;
notify pgrst,'reload schema';

CREATE OR REPLACE FUNCTION public.sc_live_research_feed_claim(p_token text, p_kind text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare cid bigint; ctx jsonb;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 if p_kind not in ('catalog','odds') then raise exception 'Bad kind';end if;
 perform pg_advisory_xact_lock(712091);
 if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=45
 or (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')>=60
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 or exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null) then return null;end if;
 if p_kind='catalog' and exists(select 1 from scanner.live_research_feed where kind='catalog' and claimed_at>now()-interval '7 days') then return null;end if;
 if p_kind='odds' then
  if (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')>=52 then return null;end if;
  if exists(select from scanner.live_research_feed where kind in ('odds','results') and claimed_at>now()-interval '55 seconds') then return null;end if;
  ctx:=scanner.live_research_context();if jsonb_array_length(ctx)=0 then return null;end if;
 end if;
 insert into scanner.log(path) values('research:live:'||p_kind) returning id into cid;
 insert into scanner.live_research_feed(id,kind,context) values(cid,p_kind,ctx);return cid;
end $function$
;
