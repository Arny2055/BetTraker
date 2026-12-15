alter table public.betags_v22a_leagues drop constraint betags_v22a_leagues_plaza_check;
alter table public.betags_v22a_leagues add constraint betags_v22a_leagues_plaza_check check(plaza between 1 and 30);
CREATE OR REPLACE FUNCTION public.betags_v22a_prepare_league(p_league bigint, p_nombre text, p_formato text, p_actual integer, p_tercera boolean, p_motivo text, p_preparar boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '3s'
AS $function$
DECLARE v_slot smallint; v_state text; r public.betags_v22a_leagues%ROWTYPE;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'Solo administrador' USING ERRCODE='42501'; END IF;
 IF p_league IS NULL OR p_league<=0 OR p_nombre IS NULL OR char_length(btrim(p_nombre)) NOT BETWEEN 1 AND 120
 OR p_formato IS NULL OR p_formato NOT IN ('IDA_VUELTA','TORNEOS_CORTOS','POR_VERIFICAR')
 OR p_actual IS NULL OR p_actual NOT BETWEEN 1902 AND 2100 OR p_tercera IS NULL OR p_preparar IS NULL
 OR (p_tercera AND (p_motivo IS NULL OR char_length(btrim(p_motivo)) NOT BETWEEN 1 AND 240))
 OR (NOT p_tercera AND p_motivo IS NOT NULL) THEN RAISE EXCEPTION 'Parametros invalidos' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(260022,1);
 SELECT * INTO r FROM public.betags_v22a_leagues l WHERE l.league_id=p_league FOR UPDATE;
 IF FOUND AND r.estado='OPERATIVA_HEREDADA' THEN RAISE EXCEPTION 'Liga heredada: requiere migracion de produccion V22B+' USING ERRCODE='55000'; END IF;
 IF p_preparar THEN
  v_state:='EN_PREPARACION'; v_slot:=r.plaza;
  IF v_slot IS NULL THEN SELECT min(n)::smallint INTO v_slot FROM generate_series(1,30) n WHERE NOT EXISTS(SELECT 1 FROM public.betags_v22a_leagues l WHERE l.plaza=n); END IF;
  IF v_slot IS NULL THEN RAISE EXCEPTION 'Capacidad de 30 plazas agotada' USING ERRCODE='54000'; END IF;
 ELSE v_state:='PAUSADA'; v_slot:=NULL; END IF;
 INSERT INTO public.betags_v22a_leagues(league_id,nombre,formato,estado,plaza,temporada_actual,tercera,motivo_tercera,referencia_temporada)
 VALUES(p_league,btrim(p_nombre),p_formato,v_state,v_slot,p_actual,p_tercera,btrim(p_motivo),'DECLARADA_ADMIN')
 ON CONFLICT(league_id) DO UPDATE SET nombre=excluded.nombre,formato=excluded.formato,estado=excluded.estado,plaza=excluded.plaza,
 temporada_actual=excluded.temporada_actual,tercera=excluded.tercera,motivo_tercera=excluded.motivo_tercera,
 referencia_temporada=excluded.referencia_temporada,actualizado_at=clock_timestamp();
 RETURN jsonb_build_object('estado',v_state,'league_id',p_league,'plaza',v_slot,'temporadas',CASE WHEN p_tercera THEN 3 ELSE 2 END,'produccion_autorizada_nueva',false,'external_calls',0);
END;$function$;
CREATE OR REPLACE FUNCTION public.betags_v22a_catalog_core()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 WITH statuses AS MATERIALIZED (SELECT * FROM public.betags_v22a_season_status)
 SELECT jsonb_build_object('estado','OK_CATALOGO_V22A','version','BETAGS_V22A','evaluado_en',statement_timestamp(),
 'capacidad_objetivo',30,'plazas_ocupadas',count(*) FILTER(WHERE l.plaza IS NOT NULL),
 'plazas_libres',30-count(*) FILTER(WHERE l.plaza IS NOT NULL),'ligas_catalogadas',count(*),
 'operativas_heredadas',count(*) FILTER(WHERE l.estado='OPERATIVA_HEREDADA'),
 'en_preparacion',count(*) FILTER(WHERE l.estado='EN_PREPARACION'),
 'politica_temporadas',jsonb_build_object('default',2,'max',3,'tercera_requiere_motivo',true,'archivo_preservado',true),
 'ligas',coalesce(jsonb_agg(to_jsonb(l)||jsonb_build_object('temporadas',coalesce((SELECT jsonb_agg(to_jsonb(s)-'nombre'-'estado'-'plaza'-'formato'-'referencia_temporada' ORDER BY s.season DESC) FROM statuses s WHERE s.league_id=l.league_id),'[]'::jsonb)) ORDER BY l.plaza NULLS LAST,l.league_id),'[]'::jsonb),
 'produccion_dinamica_conectada',false,'external_calls',0)
 FROM public.betags_v22a_leagues l;
$function$;
CREATE OR REPLACE FUNCTION public.betags_v22f1_status_core()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 WITH p AS MATERIALIZED (SELECT * FROM public.betags_v22b_data_plan), q AS MATERIALIZED (SELECT * FROM public.betags_v1_season_queue_status)
 SELECT jsonb_build_object('estado','OK_ADMIN_TRANSPORTE_V22F1','version','BETAGS_V22F.1','administrador_configurado',EXISTS(SELECT 1 FROM public.betags_v22f1_admin a JOIN public.betags_v1_readers r USING(user_id)),
 'plazas_ocupadas',(SELECT count(*) FROM public.betags_v22a_leagues WHERE plaza IS NOT NULL),'plazas_libres',30-(SELECT count(*) FROM public.betags_v22a_leagues WHERE plaza IS NOT NULL),
 'catalogo',public.betags_v22a_catalog_core(),'datos',public.betags_v22b_status(),
 'plan_transporte',coalesce((SELECT jsonb_agg(to_jsonb(p)||jsonb_build_object('estado_cola',q.estado,'transporte',CASE WHEN p.accion='IMPORTAR_FALTANTE' AND q.league_id IS NULL AND l.estado='EN_PREPARACION' THEN 'IMPORTACION_INICIAL_ENCOLABLE_CON_CONFIRMACION' WHEN p.accion='IMPORTAR_FALTANTE' THEN 'REVISAR_COLA_O_LIGA_HEREDADA' WHEN p.accion='RENOVAR_ACTUAL' THEN 'REFRESCO_LEGACY_O_PENDIENTE_INTEGRACION' ELSE 'NO_ENCOLAR' END) ORDER BY p.league_id,p.season DESC) FROM p JOIN public.betags_v22a_leagues l USING(league_id) LEFT JOIN q USING(league_id,season)),'[]'::jsonb),
 'importacion_automatica',public.betags_v1_season_auto_plan(),'produccion_dinamica_conectada',false,'refresco_dinamico_conectado',false,'external_calls',0);
 $function$;
CREATE OR REPLACE FUNCTION public.betags_v23_read_active_league_scope()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=auth.uid()) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 RETURN jsonb_build_object('estado','OK','capacity',21,'leagues',coalesce((SELECT jsonb_agg(jsonb_build_object('id',l.league_id,'name',l.nombre,'season',l.temporada_actual,'slot',l.plaza,'active',l.estado='OPERATIVA_HEREDADA' OR public.betags_v22h4_dynamic_allowed(l.league_id,l.temporada_actual)) ORDER BY l.plaza) FROM public.betags_v22a_leagues l WHERE l.plaza BETWEEN 1 AND 21),'[]'::jsonb),'external_calls',0);
END $function$;
CREATE OR REPLACE FUNCTION public.betags_v28_read_active_league_scope()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=auth.uid()) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 RETURN jsonb_build_object('estado','OK','capacity',30,'leagues',coalesce((SELECT jsonb_agg(jsonb_build_object('id',l.league_id,'name',l.nombre,'season',l.temporada_actual,'slot',l.plaza,'active',l.estado='OPERATIVA_HEREDADA' OR public.betags_v22h4_dynamic_allowed(l.league_id,l.temporada_actual)) ORDER BY l.plaza) FROM public.betags_v22a_leagues l WHERE l.plaza IS NOT NULL),'[]'::jsonb),'external_calls',0);
END $function$;
CREATE OR REPLACE FUNCTION public.betags_v24_phase_profiles(p_league bigint, p_season integer)
 RETURNS TABLE(phase text, teams integer, rounds integer, home_min integer, home_max integer, expected_fixtures integer)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 select v.phase,v.teams,v.rounds,v.home_min,v.home_max,v.teams*v.rounds/2
 from (values
 (2,2024,'League Stage',36,8,4,4),(2,2025,'League Stage',36,8,4,4),(2,2026,'League Stage',36,8,4,4),
 (98,2025,'Regular Season',20,38,19,19),(98,2026,'Regular Season',20,18,9,9),(98,2027,'Regular Season',20,38,19,19),
 (128,2025,'1st Phase',30,16,7,9),(128,2025,'2nd Phase',30,16,7,9),
 (128,2026,'Apertura',30,16,7,9),(128,2026,'Clausura',30,16,7,9),
 (179,2025,'1st Phase',12,33,16,17),(179,2026,'Regular Season',12,33,16,17),
 (180,2025,'Regular Season',10,36,18,18),(180,2026,'Regular Season',10,36,18,18),
 (253,2025,'Regular Season',30,34,17,17),(253,2026,'Regular Season',30,34,17,17)
 ) v(league_id,season,phase,teams,rounds,home_min,home_max)
 where v.league_id=p_league and v.season=p_season;
$function$;
CREATE OR REPLACE FUNCTION public.betags_v24_phase_rows(p jsonb, p_league bigint, p_season integer, p_fetched timestamp with time zone)
 RETURNS TABLE(fixture_id bigint, home_id bigint, away_id bigint, home_team text, away_team text, kickoff timestamp with time zone, round_label text, fixture_status text, hg integer, ag integer, disposition text)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 WITH raw AS (
 SELECT CASE WHEN x#>>'{fixture,id}' ~ '^[1-9][0-9]{0,17}$' THEN (x#>>'{fixture,id}')::bigint END AS fid,
 CASE WHEN x#>>'{teams,home,id}' ~ '^[1-9][0-9]{0,17}$' THEN (x#>>'{teams,home,id}')::bigint END AS hid,
 CASE WHEN x#>>'{teams,away,id}' ~ '^[1-9][0-9]{0,17}$' THEN (x#>>'{teams,away,id}')::bigint END AS aid,
 x#>>'{teams,home,name}' AS hn,x#>>'{teams,away,name}' AS an,
 public.betags_v22b_timestamp(x#>>'{fixture,date}') AS ko,
 x#>>'{league,round}' AS rd,x#>>'{fixture,status,short}' AS st,
 CASE WHEN x#>>'{score,fulltime,home}' ~ '^[0-9]{1,3}$' THEN (x#>>'{score,fulltime,home}')::integer END AS h,
 CASE WHEN x#>>'{score,fulltime,away}' ~ '^[0-9]{1,3}$' THEN (x#>>'{score,fulltime,away}')::integer END AS a,
 x#>>'{league,id}' AS lid,x#>>'{league,season}' AS yr,(x#>'{score,fulltime,home}'='null'::jsonb AND x#>'{score,fulltime,away}'='null'::jsonb AND x#>'{goals,home}'='null'::jsonb AND x#>'{goals,away}'='null'::jsonb) AS no_scores
 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p->'response')='array' THEN p->'response' ELSE '[]'::jsonb END) x
 ), classified AS (SELECT raw.*,public.betags_v24_phase_kind(p_league,p_season,rd) AS phase FROM raw), marked AS (
 SELECT classified.*,count(*) OVER(PARTITION BY fid) AS identities,
 count(*) FILTER(WHERE phase IS NOT NULL AND phase<>'SPECIAL') OVER(PARTITION BY hid,aid,phase,CASE WHEN p_league IN (179,180) THEN rd ELSE '' END) AS directed_pairs FROM classified
 )
 SELECT fid,hid,aid,hn,an,ko,rd,st,h,a,
 CASE WHEN fid IS NULL OR hid IS NULL OR aid IS NULL OR hid=aid OR identities<>1 OR ko IS NULL
 OR nullif(btrim(hn),'') IS NULL OR nullif(btrim(an),'') IS NULL
 OR lid IS DISTINCT FROM p_league::text OR yr IS DISTINCT FROM p_season::text THEN 'IDENTIDAD_INVALIDA'
 WHEN phase='SPECIAL' THEN 'FASE_ESPECIAL_EXCLUIDA'
 WHEN phase IS NULL THEN 'FASE_NO_AUTORIZADA'
 WHEN directed_pairs<>1 THEN 'PAR_DUPLICADO'
 WHEN (st='FT' OR (p_league=98 AND p_season=2026 AND st='PEN' AND h=a)) AND h IS NOT NULL AND a IS NOT NULL AND ko<p_fetched THEN 'FT_VALIDO'
 WHEN st='FT' THEN 'FT_INVALIDO'
 WHEN st='NS' AND ko>=p_fetched AND h IS NULL AND a IS NULL THEN 'NS_VALIDO'
 WHEN st IN ('1H','HT','2H') AND ko<=p_fetched AND p_fetched<=ko+interval '3 hours' AND h IS NULL AND a IS NULL THEN 'EN_CURSO_SIN_RESULTADO'
 WHEN st='PST' AND no_scores IS TRUE THEN 'PST_SIN_RESULTADO'
 WHEN st='PST' THEN 'PST_REVISAR'
 WHEN st='ABD' THEN 'ABD_CUARENTENA'
 WHEN st='AWD' THEN 'AWD_REVISAR'
 ELSE 'ESTADO_NO_ADMITIDO' END
 FROM marked;
$function$;
CREATE OR REPLACE FUNCTION public.betags_v24_phase_audit(p jsonb, p_league bigint, p_season integer, p_fetched timestamp with time zone)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
with profile as materialized (select * from public.betags_v24_phase_profiles(p_league,p_season)),
r as materialized (select x.*,public.betags_v24_phase_kind(p_league,p_season,x.round_label) phase from public.betags_v24_phase_rows(p,p_league,p_season,p_fetched) x),
regular as materialized (select * from r where phase is not null and phase<>'SPECIAL'),
appearances as materialized (select phase,round_label,kickoff,home_id team,1 home from regular union all select phase,round_label,kickoff,away_id,0 from regular),
team_counts as (select phase,team,count(*) n,sum(home) home from appearances group by 1,2),
stats as (select v.phase,v.teams,v.rounds,v.expected_fixtures,
 (select count(*) from regular a where a.phase=v.phase) n,
 (select count(distinct round_label) from regular a where a.phase=v.phase) rounds_found,
 (select count(*) from team_counts t where t.phase=v.phase) teams_found,
 (select count(*) from team_counts t where t.phase=v.phase and (t.n<>v.rounds or t.home not between v.home_min and v.home_max)) team_errors,
 (select count(*) from (select least(home_id,away_id),greatest(home_id,away_id) from regular a where a.phase=v.phase group by 1,2 having count(*)<>3 or count(distinct home_id)<>2)z) triple_errors,
 (select count(*) from (select team,round_label from appearances a where a.phase=v.phase group by 1,2 having count(*)<>1)z) round_errors,
 (select count(*) from (select team,kickoff from appearances a where a.phase=v.phase group by 1,2 having count(*)<>1)z) time_errors
 from profile v),
verdict as (select coalesce((select count(*) from profile)>0 and public.betags_v22b_payload_ok(p,p_league,p_season)
 and p_fetched<=statement_timestamp() and (select count(*)=count(distinct fixture_id) from r)
 and not exists(select 1 from r where disposition not in ('FT_VALIDO','NS_VALIDO','PST_SIN_RESULTADO','EN_CURSO_SIN_RESULTADO','FASE_ESPECIAL_EXCLUIDA'))
 and (p_league<>2 or not exists(select 1 from regular group by least(home_id,away_id),greatest(home_id,away_id) having count(*)<>1))
 and (p_league<>180 or not exists(select 1 from regular group by home_id,away_id having count(*)<>2))
 and not exists(select 1 from stats where n<>expected_fixtures or rounds_found<>rounds or teams_found<>teams or team_errors<>0 or time_errors<>0 or (p_league<>253 and round_errors<>0) or (p_league=179 and triple_errors<>0)),false) ok)
select jsonb_build_object('structure_ok',v.ok,'expected',(select sum(expected_fixtures) from profile),'regular',(select count(*) from regular),'ft90',(select count(*) from r where disposition='FT_VALIDO'),'ns',(select count(*) from r where disposition='NS_VALIDO'),'postponed',(select count(*) from r where disposition='PST_SIN_RESULTADO'),'special',(select count(*) from r where disposition='FASE_ESPECIAL_EXCLUIDA'),'penalties_90',(select count(*) from r where disposition='FT_VALIDO' and fixture_status='PEN'),'anomalies',(select count(*) from r where disposition not in ('FT_VALIDO','NS_VALIDO','PST_SIN_RESULTADO','EN_CURSO_SIN_RESULTADO','FASE_ESPECIAL_EXCLUIDA')),'phases',(select coalesce(jsonb_agg(to_jsonb(s) order by phase),'[]'::jsonb) from stats s)) from verdict v;
$function$;
revoke all on function public.betags_v28_read_active_league_scope() from public,anon,authenticated,service_role;
grant execute on function public.betags_v28_read_active_league_scope() to authenticated;
do $$ declare r record; j jsonb; sl smallint; begin
 if not pg_try_advisory_xact_lock(260032,1) or not pg_try_advisory_xact_lock(260022,1) then raise exception 'Catalogo ocupado';end if;
 for r in select * from (values
 (307::bigint,'Saudi Pro League',18,18,'SPL 2026/27 y 2025/26: 18 clubes; fase regular'),
 (62,'Ligue 2',18,18,'LFP: 18 clubes, fase regular'),
 (89,'Eerste Divisie',20,20,'KNVB: 20 clubes, fase regular'),
 (95,'Liga Portugal 2',18,18,'Liga Portugal: 18 clubes, 34 jornadas'),
 (145,'Challenger Pro League',15,17,'Pro League: 15 clubes 2026/27 y 17 en 2025/26'),
 (204,'TFF 1. Lig',20,20,'TFF: 20 clubes, fase regular')
 )v(id,nombre,n_actual,n_anterior,ref) loop
 if not exists(select 1 from public.betags_v22a_leagues where league_id=r.id) then
 j:=public.betags_v22f1_prepare_core(r.id,r.nombre,2026,r.n_actual,r.n_anterior,r.ref);
 end if;
 end loop;
 if not exists(select 1 from public.betags_v22a_leagues where league_id=180) then
 select min(n)::smallint into sl from generate_series(1,30)n where not exists(select 1 from public.betags_v22a_leagues where plaza=n);
 if sl is null then raise exception 'Sin plaza';end if;
 insert into public.betags_v22a_leagues(league_id,nombre,formato,estado,plaza,temporada_actual,tercera,motivo_tercera,referencia_temporada) values(180,'Scottish Championship','FASES_REGULARES','EN_PREPARACION',sl,2026,false,null,'DECLARADA_ADMIN');
 insert into public.betags_v22b_rules(league_id,season,expected_teams,referencia) values(180,2025,10,'SPFL: 10 clubes, 36 jornadas, 2 partidos en casa por rival'),(180,2026,10,'SPFL: 10 clubes, 36 jornadas, 2 partidos en casa por rival');
 end if;
end $$;