CREATE OR REPLACE FUNCTION betags_quant.v57_poisson(lh double precision,la double precision)
RETURNS TABLE(p_home double precision,p_draw double precision,p_away double precision,p_over25 double precision,p_under25 double precision,p_btts_yes double precision,p_btts_no double precision,retained_mass double precision)
LANGUAGE sql IMMUTABLE STRICT ROWS 1 SET search_path TO '' AS $p$
 SELECT * FROM public.betags_v1_poisson_markets(lh,la)
$p$;
REVOKE ALL ON FUNCTION betags_quant.v57_poisson(double precision,double precision) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION betags_quant.v57_retrospective_models(p_league bigint,p_from date,p_to date,p_market text)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' SET jit TO 'off' AS $fn$
DECLARE j jsonb;
BEGIN
 EXECUTE $q$
WITH raw AS MATERIALIZED (
 SELECT h.fixture_id,h.season,h.home_id,h.away_id,h.kickoff,h.hg::double precision hg,h.ag::double precision ag,count(*) over(partition by h.fixture_id) dup
 FROM betags_features.history h
 WHERE h.league_id=$1 AND h.kickoff >= ($2-550)::timestamp AT TIME ZONE 'America/Mexico_City' AND h.kickoff < ($3+1)::timestamp AT TIME ZONE 'America/Mexico_City'
 AND NOT h.invalid AND h.seen_at<=statement_timestamp() AND h.kickoff<h.seen_at
 AND h.hg>=0 AND h.ag>=0 AND h.home_id IS NOT NULL AND h.away_id IS NOT NULL AND h.home_id<>h.away_id
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts a WHERE a.fixture_id=h.fixture_id)
), hist AS MATERIALIZED(SELECT *,kickoff-interval '30 hours' cut,(kickoff AT TIME ZONE 'America/Mexico_City')::date d FROM raw WHERE dup=1),
-- All features are reconstructed only from matches earlier than the simulated cut.
weighted AS MATERIALIZED (
 SELECT h.*,exp(ln(2.0::double precision)*extract(epoch FROM (h.kickoff-($2::timestamp AT TIME ZONE 'America/Mexico_City')) )::double precision/10368000.0) w
 FROM hist h
), windows AS MATERIALIZED (
 SELECT h.*,
 count(*) OVER lg nl,max(kickoff) OVER lg latest,
 count(*) FILTER(WHERE hg=ag) OVER lg league_draws,
 count(*) OVER hs nh,count(*) OVER aws na,
 avg(hg) OVER hs hgf,avg(ag) OVER hs hgc,
 avg(ag) OVER aws agf,avg(hg) OVER aws agc,
 sum(w*hg) OVER lg/nullif(sum(w) OVER lg,0) league_h,sum(w*ag) OVER lg/nullif(sum(w) OVER lg,0) league_a,
 sum(w) OVER hwf hw,sum(w) OVER awf aw,
 sum(w*hg) OVER hwf hgf_w,sum(w*ag) OVER hwf hgc_w,
 sum(w*ag) OVER awf agf_w,sum(w*hg) OVER awf agc_w,
 array_agg(hg) OVER hwf hga,array_agg(ag) OVER hwf hca,
 array_agg(ag) OVER awf aga,array_agg(hg) OVER awf aca
 FROM weighted h
 WINDOW
 lg AS (ORDER BY kickoff RANGE BETWEEN interval '731 days 6 hours' PRECEDING AND interval '30 hours 1 microsecond' PRECEDING),
 hs AS (PARTITION BY season,home_id ORDER BY kickoff RANGE BETWEEN UNBOUNDED PRECEDING AND interval '30 hours 1 microsecond' PRECEDING),
 aws AS (PARTITION BY season,away_id ORDER BY kickoff RANGE BETWEEN UNBOUNDED PRECEDING AND interval '30 hours 1 microsecond' PRECEDING),
 hwf AS (PARTITION BY home_id ORDER BY kickoff RANGE BETWEEN interval '731 days 6 hours' PRECEDING AND interval '30 hours 1 microsecond' PRECEDING),
 awf AS (PARTITION BY away_id ORDER BY kickoff RANGE BETWEEN interval '731 days 6 hours' PRECEDING AND interval '30 hours 1 microsecond' PRECEDING)
), base AS MATERIALIZED (
 SELECT t.*,b.n nh10,b.gf hgf10,b.gc hgc10,c.n na10,c.gf agf10,c.gc agc10
 FROM windows t
 CROSS JOIN LATERAL (SELECT count(*) n,avg(x) gf,avg(y) gc FROM unnest(t.hga[greatest(1,cardinality(t.hga)-9):cardinality(t.hga)],t.hca[greatest(1,cardinality(t.hca)-9):cardinality(t.hca)]) u(x,y)) b
 CROSS JOIN LATERAL (SELECT count(*) n,avg(x) gf,avg(y) gc FROM unnest(t.aga[greatest(1,cardinality(t.aga)-9):cardinality(t.aga)],t.aca[greatest(1,cardinality(t.aca)-9):cardinality(t.aca)]) u(x,y)) c
), params AS MATERIALIZED (
 SELECT b.*,
 CASE WHEN nh>=5 AND na>=5 THEN sqrt(hgf*agc) END gh,
 CASE WHEN nh>=5 AND na>=5 THEN sqrt(agf*hgc) END ga,
 CASE WHEN nh10=10 AND na10=10 THEN sqrt(hgf10*agc10) END rh,
 CASE WHEN nh10=10 AND na10=10 THEN sqrt(agf10*hgc10) END ra,
 CASE WHEN nl>=60 AND league_h>0 AND league_a>0 AND hw>0 AND aw>0 THEN ((hgf_w+5*league_h)/(hw+5))*((agc_w+5*league_h)/(aw+5))/league_h END wh,
 CASE WHEN nl>=60 AND league_h>0 AND league_a>0 AND hw>0 AND aw>0 THEN ((agf_w+5*league_a)/(aw+5))*((hgc_w+5*league_a)/(hw+5))/league_a END wa
 FROM base b
), low_coeff AS MATERIALIZED (
 SELECT p.*,CASE WHEN gh BETWEEN 0 AND 12 AND ga BETWEEN 0 AND 12 THEN CASE WHEN hg=0 AND ag=0 THEN -gh*ga WHEN hg=0 AND ag=1 THEN gh WHEN hg=1 AND ag=0 THEN ga WHEN hg=1 AND ag=1 THEN -1 END END coeff,
 CASE WHEN gh BETWEEN 0 AND 12 AND ga BETWEEN 0 AND 12 THEN 1 END dc_good,
 CASE WHEN wh BETWEEN 0 AND 12 AND wa BETWEEN 0 AND 12 THEN hg-wh END resid_h,
 CASE WHEN wh BETWEEN 0 AND 12 AND wa BETWEEN 0 AND 12 THEN ag-wa END resid_a
 FROM params p
), fit_history AS MATERIALIZED (
 SELECT l.*,count(dc_good) OVER w dc_n,count(coeff) OVER w low_n,sum(coeff) OVER w score,sum(coeff*coeff) OVER w information,
 max(coeff) FILTER(WHERE coeff>0) OVER w max_positive,min(coeff) FILTER(WHERE coeff<0) OVER w min_negative,
 count(resid_h) OVER w biv_n,covar_samp(resid_h,resid_a) OVER w cov
 FROM low_coeff l
 WINDOW w AS(ORDER BY kickoff RANGE BETWEEN interval '731 days 6 hours' PRECEDING AND interval '30 hours 1 microsecond' PRECEDING)
), target AS MATERIALIZED (
 SELECT p.* FROM fit_history p WHERE d BETWEEN $2 AND $3 AND nl>=60 AND latest<cut AND gh BETWEEN 0 AND 12 AND ga BETWEEN 0 AND 12 AND rh BETWEEN 0 AND 12 AND ra BETWEEN 0 AND 12 AND wh BETWEEN 0 AND 12 AND wa BETWEEN 0 AND 12
), fitted AS MATERIALIZED (
 SELECT t.*,CASE WHEN t.dc_n>=80 AND t.low_n>=20 AND t.score IS NOT NULL AND t.information>0
 THEN greatest(greatest(-.18,-.99/nullif(t.max_positive,0),-.99/nullif(t.gh,0),-.99/nullif(t.ga,0)),
         least(least(.18,.99/nullif(-t.min_negative,0),.99/nullif(t.gh*t.ga,0)),t.score/(t.information+100.0)))::double precision ELSE 0.0 END rho,
 coalesce(t.dc_n>=80 AND t.low_n>=20 AND t.score IS NOT NULL AND t.information>0,false) dc_fitted,
 CASE WHEN t.biv_n>=80 AND t.cov IS NOT NULL THEN least(.9*least(t.wh,t.wa),greatest(0.0,t.cov*t.biv_n/(t.biv_n+100.0))) ELSE 0.0 END shared
 FROM target t
), elo_inputs AS MATERIALIZED (
 SELECT t.*,eh.rating home_elo,ea.rating away_elo,
 CASE WHEN eh.rating IS NOT NULL AND ea.rating IS NOT NULL THEN power(10.0::double precision,(eh.rating-ea.rating+60.0)/400.0) END strength,
 (t.league_draws+8.0)/(t.nl+22.0-t.league_draws) nu
 FROM fitted t
 LEFT JOIN LATERAL (
  SELECT (CASE WHEN e.home_id=t.home_id THEN e.home_post ELSE e.away_post END)::double precision rating
  FROM betags_features.elo_events e JOIN betags_features.history h ON h.fixture_id=e.fixture_id AND h.league_id=e.league_id AND h.kickoff=e.kickoff AND h.home_id=e.home_id AND h.away_id=e.away_id AND NOT h.invalid AND h.seen_at<=statement_timestamp()
  WHERE $4='1X2' AND e.league_id=$1 AND e.kickoff<t.cut AND (e.home_id=t.home_id OR e.away_id=t.home_id)
  ORDER BY e.kickoff DESC,e.fixture_id DESC LIMIT 1
 ) eh ON true
 LEFT JOIN LATERAL (
  SELECT (CASE WHEN e.home_id=t.away_id THEN e.home_post ELSE e.away_post END)::double precision rating
  FROM betags_features.elo_events e JOIN betags_features.history h ON h.fixture_id=e.fixture_id AND h.league_id=e.league_id AND h.kickoff=e.kickoff AND h.home_id=e.home_id AND h.away_id=e.away_id AND NOT h.invalid AND h.seen_at<=statement_timestamp()
  WHERE $4='1X2' AND e.league_id=$1 AND e.kickoff<t.cut AND (e.home_id=t.away_id OR e.away_id=t.away_id)
  ORDER BY e.kickoff DESC,e.fixture_id DESC LIMIT 1
 ) ea ON true
), probs AS MATERIALIZED (
 SELECT t.*,ARRAY[g.p_home,g.p_draw,g.p_away,g.p_over25,g.p_under25,g.p_btts_yes,g.p_btts_no] gp,
 ARRAY[r.p_home,r.p_draw,r.p_away,r.p_over25,r.p_under25,r.p_btts_yes,r.p_btts_no] rp,
 ARRAY[w.p_home,w.p_draw,w.p_away,w.p_over25,w.p_under25,w.p_btts_yes,w.p_btts_no] wp,
 ARRAY[g.p_home+k.delta/g.retained_mass,g.p_draw-2*k.delta/g.retained_mass,g.p_away+k.delta/g.retained_mass,g.p_over25,g.p_under25,g.p_btts_yes-k.delta,g.p_btts_no+k.delta] dp,
 ARRAY(SELECT v::double precision FROM jsonb_array_elements_text(public.betags_v26_bivariate_markets(t.wh,t.wa,t.shared)->'probabilidades') WITH ORDINALITY j(v,i) ORDER BY i) bp,
 CASE WHEN $4='1X2' AND t.strength>0 AND t.nu>=0 THEN ARRAY[t.strength/ed.den,2*t.nu*sqrt(t.strength)/ed.den,1/ed.den] END ep
 FROM elo_inputs t
 CROSS JOIN LATERAL (SELECT t.strength+1+2*t.nu*sqrt(t.strength) den) ed
 CROSS JOIN LATERAL betags_quant.v57_poisson(t.gh,t.ga) g
 CROSS JOIN LATERAL betags_quant.v57_poisson(t.rh,t.ra) r
 CROSS JOIN LATERAL betags_quant.v57_poisson(t.wh,t.wa) w
 CROSS JOIN LATERAL (SELECT exp(-t.gh-t.ga)*t.gh*t.ga*t.rho delta) k
), normalized AS MATERIALIZED (
 SELECT p.*,dense_rank() over(order by d) day_rank
 FROM probs p WHERE NOT EXISTS(SELECT 1 FROM unnest(p.gp||p.rp||p.wp||p.dp||p.bp) x WHERE x IS NULL OR NOT(x BETWEEN 0 AND 1))
 AND cardinality(gp)=7 AND cardinality(rp)=7 AND cardinality(wp)=7 AND cardinality(dp)=7 AND cardinality(bp)=7
 AND ($4<>'1X2' OR (cardinality(ep)=3 AND ep[1] BETWEEN 0 AND 1 AND ep[2] BETWEEN 0 AND 1 AND ep[3] BETWEEN 0 AND 1 AND abs(ep[1]+ep[2]+ep[3]-1)<1e-8))
 AND NOT EXISTS(SELECT 1 FROM (VALUES(gp),(rp),(wp),(dp),(bp)) q(x) WHERE abs(x[1]+x[2]+x[3]-1)>1e-8 OR abs(x[4]+x[5]-1)>1e-8 OR abs(x[6]+x[7]-1)>1e-8)
), blocks AS MATERIALIZED (
 SELECT n.*,CASE WHEN day_rank*1.0/max(day_rank) over()<=.5 THEN 'BASE' WHEN day_rank*1.0/max(day_rank) over()<=.7 THEN 'CALIBRATION' WHEN day_rank*1.0/max(day_rank) over()<=.85 THEN 'VALIDATION' ELSE 'TEST' END phase FROM normalized n
), samples AS MATERIALIZED (
 SELECT b.fixture_id,b.d,b.phase,m.model,
 CASE $4 WHEN '1X2' THEN m.p[1:3] WHEN 'OU25' THEN m.p[4:5] ELSE m.p[6:7] END p,
 CASE $4 WHEN '1X2' THEN ARRAY[(b.hg>b.ag)::int,(b.hg=b.ag)::int,(b.hg<b.ag)::int]
 WHEN 'OU25' THEN ARRAY[(b.hg+b.ag>=3)::int,(b.hg+b.ag<3)::int] ELSE ARRAY[(b.hg>0 AND b.ag>0)::int,(b.hg=0 OR b.ag=0)::int] END y
 FROM blocks b CROSS JOIN LATERAL(VALUES('GEO_SEASON',b.gp),('GEO10',b.rp),('CLASSIC_WEIGHTED',b.wp),('DC_DYNAMIC',b.dp),('BIVARIATE',b.bp),('ELO_DAVIDSON',b.ep)) m(model,p) WHERE m.model<>'ELO_DAVIDSON' OR $4='1X2'
), losses AS MATERIALIZED (
 SELECT *,CASE WHEN $4='1X2' THEN (p[1]-y[1])^2+(p[2]-y[2])^2+(p[3]-y[3])^2 ELSE (p[1]-y[1])^2 END brier,
 -ln(greatest(1e-12,CASE WHEN y[1]=1 THEN p[1] WHEN y[2]=1 THEN p[2] ELSE p[3] END)) logloss,
 CASE WHEN $4='1X2' THEN ((p[1]-y[1])^2+(p[1]+p[2]-y[1]-y[2])^2)/2 END rps FROM samples
), bins AS (SELECT phase,model,least(9,floor(p[i]*10)::int) bin,count(*) n,avg(p[i]) mp,avg(y[i]) my FROM samples CROSS JOIN LATERAL generate_subscripts(p,1) i WHERE $4='1X2' OR i=1 GROUP BY phase,model,bin),
 ece AS (SELECT phase,model,sum(n*abs(mp-my))/sum(n) ece FROM bins GROUP BY phase,model),
 metrics AS MATERIALIZED(SELECT l.phase,l.model,count(*) n,min(l.d) from_day,max(l.d) to_day,count(distinct l.d) days,avg(l.brier) brier,avg(l.logloss) logloss,avg(l.rps) rps,e.ece FROM losses l JOIN ece e USING(phase,model) GROUP BY l.phase,l.model,e.ece),
 summary AS (SELECT count(*) n,count(*) FILTER(WHERE phase='VALIDATION') nv,count(*) FILTER(WHERE phase='TEST') nt,count(*) FILTER(WHERE dc_fitted) dc_fit,count(*) FILTER(WHERE shared>0) biv_positive,avg(rho) mean_rho,avg(shared) mean_shared,min(latest) earliest_input,max(latest) latest_input FROM blocks),
 winner AS (SELECT model FROM metrics WHERE phase='VALIDATION' AND (model<>'BIVARIATE' OR EXISTS(SELECT 1 FROM blocks WHERE phase='VALIDATION' AND shared>1e-8)) AND (model<>'DC_DYNAMIC' OR ($4<>'OU25' AND EXISTS(SELECT 1 FROM blocks WHERE phase='VALIDATION' AND abs(rho)>1e-8))) ORDER BY round(logloss::numeric,10),round(brier::numeric,10),CASE model WHEN 'GEO_SEASON' THEN 1 WHEN 'GEO10' THEN 2 WHEN 'CLASSIC_WEIGHTED' THEN 3 WHEN 'DC_DYNAMIC' THEN 4 WHEN 'BIVARIATE' THEN 5 ELSE 6 END LIMIT 1),
 test_comparison AS (SELECT m.model,m.logloss-b.logloss delta_logloss,m.brier-b.brier delta_brier,m.rps-b.rps delta_rps,m.ece-b.ece delta_ece FROM metrics m JOIN metrics b ON b.phase='TEST' AND b.model='GEO_SEASON' JOIN winner w ON w.model=m.model WHERE m.phase='TEST')
 SELECT jsonb_build_object('estado','OK_RETRO_MODEL_COMPARISON','version','BETAGS_V57','models_count',CASE WHEN $4='1X2' THEN 6 ELSE 5 END,'mode','RECONSTRUCTED_WALK_FORWARD_30H','market',$4,'league_id',$1,'from',$2,'to',$3,'external_calls',0,'auto_promoted',false,
 'history',(SELECT count(*) FROM hist),'eligible_targets',(SELECT count(*) FROM hist WHERE d BETWEEN $2 AND $3),'paired',s.n,'validation_n',s.nv,'test_n',s.nt,
 'dc_fitted',s.dc_fit,'mean_rho',s.mean_rho,'bivariate_positive',s.biv_positive,'mean_shared',s.mean_shared,'winner_validation',w.model,
 'decision',CASE WHEN s.n<200 OR s.nv<40 OR s.nt<40 THEN 'MUESTRA_INSUFICIENTE' WHEN w.model IS NULL OR w.model='GEO_SEASON' THEN 'KEEP_BASE' WHEN c.delta_logloss<0 AND c.delta_brier<=0 AND ($4<>'1X2' OR c.delta_rps<=0) AND c.delta_ece<=0 THEN 'CANDIDATO_RETROSPECTIVO_NO_PROMOVIDO' ELSE 'KEEP_BASE' END,
 'test_comparison',to_jsonb(c),'rows',coalesce((SELECT jsonb_agg(to_jsonb(m) ORDER BY CASE phase WHEN 'BASE' THEN 1 WHEN 'CALIBRATION' THEN 2 WHEN 'VALIDATION' THEN 3 ELSE 4 END,model) FROM metrics m),'[]'::jsonb))
 FROM summary s LEFT JOIN winner w ON true LEFT JOIN test_comparison c ON true
$q$ INTO j USING p_league,p_from,p_to,p_market;
 RETURN j;
END $fn$;
REVOKE ALL ON FUNCTION betags_quant.v57_retrospective_models(bigint,date,date,text) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.betags_v57_read_model_comparison(p_league bigint,p_from date,p_to date,p_market text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '30s' SET jit TO 'off' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 IF p_league IS NULL OR p_league<=0 OR p_market IS NULL OR p_market NOT IN ('1X2','OU25','BTTS') OR p_from IS NULL OR p_to IS NULL OR p_from>p_to OR p_to-p_from>366 OR p_to>(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date THEN RAISE EXCEPTION 'Filtros inválidos, máximo 367 días por liga' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.betags_v22a_leagues l WHERE l.league_id=p_league AND l.formato='IDA_VUELTA') THEN RAISE EXCEPTION 'Esta auditoría inicial requiere liga regular ida/vuelta' USING ERRCODE='22023';END IF;
 RETURN betags_quant.v57_retrospective_models(p_league,p_from,p_to,p_market);
END $fn$;
REVOKE ALL ON FUNCTION public.betags_v57_read_model_comparison(bigint,date,date,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v57_read_model_comparison(bigint,date,date,text) TO authenticated;

DO $test$
DECLARE j jsonb; z record; mkt text; d date:=(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date; u uuid;
BEGIN
 SELECT r.user_id INTO u FROM public.betags_v1_readers r WHERE NOT EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=r.user_id AND m.state='SUSPENDED') LIMIT 1;
 PERFORM set_config('request.jwt.claim.sub',u::text,true);
 j:=public.betags_v57_read_model_comparison(39,d-365,d,'1X2');
 IF j->>'estado'<>'OK_RETRO_MODEL_COMPARISON' OR j->>'mode'<>'RECONSTRUCTED_WALK_FORWARD_30H' OR j->>'auto_promoted'<>'false' OR j->>'external_calls'<>'0' OR (j->>'paired')::int<20 THEN RAISE EXCEPTION 'No verified fixture sample: %',j-'rows';END IF;
 IF (j->>'bivariate_positive')::int=0 AND j->>'winner_validation'='BIVARIATE' THEN RAISE EXCEPTION 'Degenerate bivariate cannot win';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(j->'rows') e GROUP BY e->>'phase' HAVING count(*)<>6 OR min((e->>'n')::int)<>max((e->>'n')::int)) THEN RAISE EXCEPTION 'Unpaired samples';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(j->'rows') e WHERE NOT((e->>'brier')::double precision BETWEEN 0 AND 2) OR (e->>'logloss')::double precision<0 OR NOT((e->>'rps')::double precision BETWEEN 0 AND 1) OR NOT((e->>'ece')::double precision BETWEEN 0 AND 1)) THEN RAISE EXCEPTION 'Invalid metric';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(j->'rows') e JOIN jsonb_array_elements(j->'rows') f ON e->>'phase'<>f->>'phase' WHERE (e->>'from_day')::date<=(f->>'to_day')::date AND (f->>'from_day')::date<=(e->>'to_day')::date) THEN RAISE EXCEPTION 'Chronological overlap';END IF;
 FOREACH mkt IN ARRAY ARRAY['OU25','BTTS'] LOOP
 j:=public.betags_v57_read_model_comparison(39,d-365,d,mkt);
 IF (mkt='OU25' AND j->>'winner_validation'='DC_DYNAMIC') OR j->>'estado'<>'OK_RETRO_MODEL_COMPARISON' OR (j->>'paired')::int<20 OR (j->>'models_count')::int<>5 OR EXISTS(SELECT 1 FROM jsonb_array_elements(j->'rows') e GROUP BY e->>'phase' HAVING count(*)<>5 OR min((e->>'n')::int)<>max((e->>'n')::int)) OR EXISTS(SELECT 1 FROM jsonb_array_elements(j->'rows') e WHERE e->>'rps' IS NOT NULL OR (e->>'brier')::double precision<0 OR (e->>'brier')::double precision>1 OR (e->>'logloss')::double precision<0 OR NOT((e->>'ece')::double precision BETWEEN 0 AND 1)) THEN RAISE EXCEPTION 'Binary market failure %',mkt;END IF;
 END LOOP;
 IF has_function_privilege('anon','public.betags_v57_read_model_comparison(bigint,date,date,text)','EXECUTE') OR has_function_privilege('authenticated','betags_quant.v57_retrospective_models(bigint,date,date,text)','EXECUTE') THEN RAISE EXCEPTION 'ACL';END IF;
 BEGIN PERFORM public.betags_v57_read_model_comparison(39,d-365,d,'NO');RAISE EXCEPTION 'Invalid input accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 BEGIN PERFORM public.betags_v57_read_model_comparison(39,d-365,d,'1X2');RAISE EXCEPTION 'Unauthorized call accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
END $test$;