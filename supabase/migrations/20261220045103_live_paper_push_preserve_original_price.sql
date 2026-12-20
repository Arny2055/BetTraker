CREATE OR REPLACE FUNCTION scanner.live_paper_push_payload(p scanner.live_paper_picks)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object('fid',p.fid,'lid',p.lid,'day',(p.kick at time zone 'America/Mexico_City')::date,
 'title','⚽ OMG '||p.period||' · Señal experimental',
 'body',p.home_name||' '||p.hg||'–'||p.ag||' '||p.away_name||' · '||p.minute||'′'||E'\nOver '||round(p.line,1)||' '||p.period||' · Cuota '||p.price::text||' · Prob. '||round((p.probability*100)::numeric,1)||'% · EV '||round((p.ev*100)::numeric,1)||'%'||E'\nSimulación · API-Football')
$function$
;
