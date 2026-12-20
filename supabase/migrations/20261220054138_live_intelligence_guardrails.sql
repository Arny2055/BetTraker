CREATE OR REPLACE FUNCTION scanner.live_paper_push_payload(p scanner.live_paper_picks)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object('fid',p.fid,'lid',p.lid,'day',(p.kick at time zone 'America/Mexico_City')::date,
 'title','⚽ OMG '||p.period||' · Señal experimental',
 'body',p.home_name||' '||p.hg||'–'||p.ag||' '||p.away_name||' · '||p.minute||'′'||E'\nOver '||round(p.line,1)||' '||p.period||' · Cuota '||p.price::text||' · Prob. '||round((p.probability*100)::numeric,1)||'% · EV '||round((p.ev*100)::numeric,1)||'%'||E'\nSimulación · Cuota capturada '||coalesce(to_char(p.provider_at at time zone 'America/Mexico_City','HH24:MI:SS'),'—')||' · Vence '||coalesce(to_char(least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds') at time zone 'America/Mexico_City','HH24:MI:SS'),'—'))
$function$
;
CREATE OR REPLACE FUNCTION scanner.live_intelligence_budget(p_kind text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select (select count(*) from scanner.log where ts>now()-interval '24 hours')<5100
 and (select count(*) from scanner.log where ts>now()-interval '1 minute')<45
 and (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')+
 (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')<250
 and (p_kind='results' or (select count(*) from scanner.live_research_feed where kind<>'results' and claimed_at>now()-interval '24 hours')+
 (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')<230)
 and (p_kind not in ('odds','catalog') or (select count(*) from scanner.live_research_feed where kind in ('odds','catalog') and claimed_at>now()-interval '24 hours')<110)
 and (p_kind<>'stats' or (select count(*) from scanner.live_research_feed where kind='stats' and claimed_at>now()-interval '24 hours')<120)
 and not exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 and not exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 and not exists(select 1 from scanner.log where path='research:fixtures' and ts>now()-interval '60 minutes' and info in ('rate_limited','low_remaining'))
 and not exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null)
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
 if not scanner.live_intelligence_budget('historical') or (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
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
CREATE OR REPLACE FUNCTION scanner.live_intelligence_stats_valid(x jsonb, c jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
begin
 return (select coalesce(x#>>'{fixture,id}'=c->>'fid' and x#>>'{fixture,status,short}'=c->>'status'
 and x#>>'{fixture,status,elapsed}'=c->>'minute' and x#>>'{fixture,date}' is not null
 and (x#>>'{fixture,date}')::timestamptz=(c->>'kick')::timestamptz
 and x#>>'{league,id}'=c->>'lid' and x#>>'{league,season}'=c->>'season'
 and x#>>'{teams,home,id}'=c->>'h' and x#>>'{teams,away,id}'=c->>'a'
 and x#>>'{goals,home}'=c->>'hg' and x#>>'{goals,away}'=c->>'ag'
 and jsonb_typeof(x->'statistics')='array'
 and (select count(distinct v#>>'{team,id}') from jsonb_array_elements(case when jsonb_typeof(x->'statistics')='array' then x->'statistics' else '[]'::jsonb end) v
 where v#>>'{team,id}' in (c->>'h',c->>'a') and jsonb_typeof(v->'statistics')='array'
 and v->'statistics'<>'[]'::jsonb)=2,false));
exception when data_exception then return false;
end;
$function$
;
