
-- V51: isolated full-time score distribution, normalized goal quotes, settlement and audit report.
CREATE SCHEMA IF NOT EXISTS betags_quant;
REVOKE ALL ON SCHEMA betags_quant FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION betags_quant.settle(m text,s text,l numeric,h integer,a integer)
RETURNS numeric LANGUAGE plpgsql IMMUTABLE STRICT SET search_path TO '' AS $fn$
DECLARE d numeric; x numeric; lo numeric; hi numeric; v1 numeric; v2 numeric; r text; b text;
BEGIN
 IF h<0 OR a<0 OR l NOT BETWEEN -20 AND 20 OR mod(l*4,1)<>0 THEN RETURN NULL; END IF;
 d:=h-a;r:=CASE WHEN h>a THEN 'HOME' WHEN h=a THEN 'DRAW' ELSE 'AWAY' END;b:=CASE WHEN h>0 AND a>0 THEN 'YES' ELSE 'NO' END;
 CASE m
 WHEN '1X2' THEN IF s NOT IN('HOME','DRAW','AWAY') OR l<>0 THEN RETURN NULL;END IF;RETURN CASE WHEN r=s THEN 1 ELSE -1 END;
 WHEN 'DC' THEN IF s NOT IN('HOME/DRAW','HOME/AWAY','DRAW/AWAY') OR l<>0 THEN RETURN NULL;END IF;RETURN CASE WHEN r=ANY(string_to_array(s,'/')) THEN 1 ELSE -1 END;
 WHEN 'DNB' THEN IF s NOT IN('HOME','AWAY') OR l<>0 THEN RETURN NULL;END IF;RETURN CASE WHEN r='DRAW' THEN 0 WHEN r=s THEN 1 ELSE -1 END;
 WHEN 'BTTS' THEN IF s NOT IN('YES','NO') OR l<>0 THEN RETURN NULL;END IF;RETURN CASE WHEN b=s THEN 1 ELSE -1 END;
 WHEN 'OU','GOAL_LINE','HOME_TOTAL','AWAY_TOTAL' THEN
  IF s NOT IN('OVER','UNDER') OR l<0 THEN RETURN NULL;END IF;
  x:=CASE m WHEN 'HOME_TOTAL' THEN h WHEN 'AWAY_TOTAL' THEN a ELSE h+a END;
  lo:=floor(l*2)/2;hi:=ceil(l*2)/2;
  v1:=sign(x-lo);v2:=sign(x-hi);RETURN (CASE WHEN s='OVER' THEN 1 ELSE -1 END)*(v1+v2)/2;
 WHEN 'AH' THEN
  -- l is the adjustment to the HOME score. Away selection uses the opposite side of that same adjusted result.
  IF s NOT IN('HOME','AWAY') THEN RETURN NULL;END IF;
  lo:=floor(l*2)/2;hi:=ceil(l*2)/2;v1:=sign(d+lo);v2:=sign(d+hi);
  RETURN (CASE WHEN s='HOME' THEN 1 ELSE -1 END)*(v1+v2)/2;
 WHEN 'EH' THEN
  IF s NOT IN('HOME','DRAW','AWAY') OR mod(l,1)<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN (CASE WHEN d+l>0 THEN 'HOME' WHEN d+l=0 THEN 'DRAW' ELSE 'AWAY' END)=s THEN 1 ELSE -1 END;
 WHEN 'EXACT' THEN
  IF s !~ '^[0-9]{1,2}:[0-9]{1,2}$' OR l<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN h=split_part(s,':',1)::integer AND a=split_part(s,':',2)::integer THEN 1 ELSE -1 END;
 WHEN 'RESULT_BTTS' THEN
  IF s !~ '^(HOME|DRAW|AWAY)/(YES|NO)$' OR l<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN r||'/'||b=s THEN 1 ELSE -1 END;
 WHEN 'RESULT_OU' THEN
  IF s !~ '^(HOME|DRAW|AWAY)/(OVER|UNDER)$' OR l<0 OR mod(l,1)<>0.5 THEN RETURN NULL;END IF;
  RETURN CASE WHEN r=split_part(s,'/',1) AND ((split_part(s,'/',2)='OVER' AND h+a>l) OR (split_part(s,'/',2)='UNDER' AND h+a<l)) THEN 1 ELSE -1 END;
 WHEN 'BTTS_OU' THEN
  IF s !~ '^(OVER|UNDER)/(YES|NO)$' OR l<0 OR mod(l,1)<>0.5 THEN RETURN NULL;END IF;
  RETURN CASE WHEN b=split_part(s,'/',2) AND ((split_part(s,'/',1)='OVER' AND h+a>l) OR (split_part(s,'/',1)='UNDER' AND h+a<l)) THEN 1 ELSE -1 END;
 WHEN 'WIN_NIL' THEN
  IF s NOT IN('HOME','AWAY') OR l<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN (s='HOME' AND h>0 AND a=0) OR (s='AWAY' AND a>0 AND h=0) THEN 1 ELSE -1 END;
 WHEN 'HOME_SCORE','AWAY_SCORE' THEN
  IF s NOT IN('YES','NO') OR l<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN ((CASE WHEN m='HOME_SCORE' THEN h ELSE a END)>0)=(s='YES') THEN 1 ELSE -1 END;
 WHEN 'ODD_EVEN' THEN
  IF s NOT IN('ODD','EVEN') OR l<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN (mod(h+a,2)=1)=(s='ODD') THEN 1 ELSE -1 END;
 WHEN 'TOTAL_EXACT','HOME_EXACT','AWAY_EXACT' THEN
  IF s<>'EXACT' OR l<0 OR mod(l,1)<>0 THEN RETURN NULL;END IF;
  RETURN CASE WHEN (CASE m WHEN 'HOME_EXACT' THEN h WHEN 'AWAY_EXACT' THEN a ELSE h+a END)=l THEN 1 ELSE -1 END;
 WHEN 'MARGIN' THEN
  IF s NOT IN('HOME','AWAY','HOME_PLUS','AWAY_PLUS','DRAW') OR l<0 OR mod(l,1)<>0 OR (s='DRAW' AND l<>0) OR (s<>'DRAW' AND l=0) THEN RETURN NULL;END IF;
  RETURN CASE WHEN (s='DRAW' AND l=0 AND d=0) OR (s='HOME' AND l>0 AND d=l) OR (s='AWAY' AND l>0 AND -d=l) OR (s='HOME_PLUS' AND l>0 AND d>=l) OR (s='AWAY_PLUS' AND l>0 AND -d>=l) THEN 1 ELSE -1 END;
 ELSE RETURN NULL;
 END CASE;
END $fn$;

CREATE OR REPLACE FUNCTION betags_quant.score_grid(lh double precision,la double precision)
RETURNS TABLE(h integer,a integer,p double precision) LANGUAGE sql IMMUTABLE STRICT SET search_path TO '' AS $fn$
 WITH RECURSIVE hs(k,q,c) AS (
 SELECT 0,exp(-lh),exp(-lh) WHERE lh BETWEEN 0 AND 20 AND la BETWEEN 0 AND 20
 UNION ALL SELECT k+1,q*lh/(k+1),c+q*lh/(k+1) FROM hs WHERE k<120 AND (k<15 OR c<1-1e-13)
 ), aws(k,q,c) AS (
 SELECT 0,exp(-la),exp(-la) WHERE lh BETWEEN 0 AND 20 AND la BETWEEN 0 AND 20
 UNION ALL SELECT k+1,q*la/(k+1),c+q*la/(k+1) FROM aws WHERE k<120 AND (k<15 OR c<1-1e-13)
 ), mass AS (SELECT (SELECT sum(q) FROM hs)*(SELECT sum(q) FROM aws) z)
 SELECT hs.k,aws.k,hs.q*aws.q/mass.z FROM hs CROSS JOIN aws CROSS JOIN mass WHERE mass.z BETWEEN 1-1e-10 AND 1+1e-10
$fn$;

-- Map only unambiguous provider identifiers and exact names. Handicap quote sign conventions and
-- unsupported/ambiguous labels remain catalog-only until verified; canonical AH/EH math is available.
CREATE OR REPLACE FUNCTION betags_quant.normal_quote(mid text,mname text,label text)
RETURNS TABLE(market text,selection text,line numeric) LANGUAGE plpgsql IMMUTABLE STRICT SET search_path TO '' AS $fn$
DECLARE v text:=upper(trim(label));nm text:=lower(trim(mname));q text[];
BEGIN
 line:=0;
 IF (mid,nm)=('1','match winner') AND v IN('HOME','DRAW','AWAY') THEN market:='1X2';selection:=v;
 ELSIF (mid,nm)=('12','double chance') AND v IN('HOME/DRAW','HOME/AWAY','DRAW/AWAY') THEN market:='DC';selection:=v;
 ELSIF (mid,nm)=('8','both teams score') AND v IN('YES','NO') THEN market:='BTTS';selection:=v;
 ELSIF (mid,nm) IN (('5','goals over/under'),('50','goal line'),('16','total - home'),('17','total - away')) THEN
  q:=regexp_match(v,'^(OVER|UNDER) ([0-9]{1,2}([.][0-9]{1,2})?)$');IF q IS NULL THEN RETURN;END IF;
  market:=CASE mid WHEN '5' THEN 'OU' WHEN '50' THEN 'GOAL_LINE' WHEN '16' THEN 'HOME_TOTAL' ELSE 'AWAY_TOTAL' END;selection:=q[1];line:=q[2]::numeric;
  IF line>15 OR mod(line*4,1)<>0 THEN RETURN;END IF;
 ELSIF (mid,nm)=('10','exact score') AND v~'^[0-9]{1,2}:[0-9]{1,2}$' THEN market:='EXACT';selection:=v;
  IF split_part(v,':',1)::int>15 OR split_part(v,':',2)::int>15 THEN RETURN;END IF;
  selection:=split_part(v,':',1)::int||':'||split_part(v,':',2)::int;
 ELSIF (mid,nm)=('24','results/both teams score') AND v~'^(HOME|DRAW|AWAY)/(YES|NO)$' THEN market:='RESULT_BTTS';selection:=v;
 ELSIF (mid,nm)=('25','result/total goals') THEN
  q:=regexp_match(v,'^((HOME|DRAW|AWAY)/(OVER|UNDER)) ([0-9]{1,2}[.]5)$');IF q IS NULL THEN RETURN;END IF;market:='RESULT_OU';selection:=q[1];line:=q[4]::numeric;IF line>15 THEN RETURN;END IF;
 ELSIF (mid,nm)=('49','total goals/both teams to score') THEN
  q:=regexp_match(v,'^(O|U)/(YES|NO) ([0-9]{1,2}[.]5)$');IF q IS NULL THEN RETURN;END IF;market:='BTTS_OU';selection:=(CASE q[1] WHEN 'O' THEN 'OVER' ELSE 'UNDER' END)||'/'||q[2];line:=q[3]::numeric;IF line>15 THEN RETURN;END IF;
 ELSIF (mid,nm)=('36','win to nil') AND v IN('HOME','AWAY') THEN market:='WIN_NIL';selection:=v;
 ELSIF (mid,nm) IN (('43','home team score a goal'),('44','away team score a goal')) AND v IN('YES','NO') THEN market:=CASE mid WHEN '43' THEN 'HOME_SCORE' ELSE 'AWAY_SCORE' END;selection:=v;
 ELSIF (mid,nm)=('21','odd/even') AND v IN('ODD','EVEN') THEN market:='ODD_EVEN';selection:=v;
 ELSIF (mid,nm) IN (('38','exact goals number'),('40','home team exact goals number'),('41','away team exact goals number')) AND v~'^[0-9]{1,2}$' THEN
  market:=CASE mid WHEN '38' THEN 'TOTAL_EXACT' WHEN '40' THEN 'HOME_EXACT' ELSE 'AWAY_EXACT' END;selection:='EXACT';line:=v::numeric;IF line>15 THEN RETURN;END IF;
 ELSE RETURN;END IF;
 RETURN NEXT;
END $fn$;

CREATE OR REPLACE FUNCTION betags_quant.raw_quotes(payload jsonb,fid bigint)
RETURNS TABLE(mid text,mname text,label text,bid bigint,bname text,price numeric) LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT m->>'id',m->>'name',v->>'value',
 CASE WHEN b->>'id' ~ '^[0-9]{1,12}$' THEN (b->>'id')::bigint END,
 b->>'name',CASE WHEN v->>'odd' ~ '^[0-9]{1,5}([.][0-9]{1,8})?$' THEN (v->>'odd')::numeric END
 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(payload->'response')='array' THEN payload->'response' ELSE '[]'::jsonb END) f
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(f->'bookmakers')='array' THEN f->'bookmakers' ELSE '[]'::jsonb END) b
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(b->'bets')='array' THEN b->'bets' ELSE '[]'::jsonb END) m
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(m->'values')='array' THEN m->'values' ELSE '[]'::jsonb END) v
 WHERE f#>>'{fixture,id}'=fid::text
$fn$;

CREATE OR REPLACE FUNCTION betags_quant.baseline_keys()
RETURNS TABLE(market text,selection text,line numeric) LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT * FROM (VALUES ('1X2','HOME',0::numeric),('1X2','DRAW',0),('1X2','AWAY',0),('DC','HOME/DRAW',0),('DC','HOME/AWAY',0),('DC','DRAW/AWAY',0),('DNB','HOME',0),('DNB','AWAY',0),('BTTS','YES',0),('BTTS','NO',0),('WIN_NIL','HOME',0),('WIN_NIL','AWAY',0),('HOME_SCORE','YES',0),('HOME_SCORE','NO',0),('AWAY_SCORE','YES',0),('AWAY_SCORE','NO',0),('ODD_EVEN','ODD',0),('ODD_EVEN','EVEN',0),('MARGIN','DRAW',0),('MARGIN','HOME_PLUS',4),('MARGIN','AWAY_PLUS',4)) x(m,s,l)
 UNION ALL SELECT m,s,k/4.0 FROM unnest(ARRAY['OU','HOME_TOTAL','AWAY_TOTAL','GOAL_LINE']) m CROSS JOIN unnest(ARRAY['OVER','UNDER']) s CROSS JOIN generate_series(2,22,2) k
 UNION ALL SELECT 'AH',s,k/4.0 FROM unnest(ARRAY['HOME','AWAY']) s CROSS JOIN generate_series(-8,8) k
 UNION ALL SELECT 'EH',s,k::numeric FROM unnest(ARRAY['HOME','DRAW','AWAY']) s CROSS JOIN generate_series(-3,3) k
 UNION ALL SELECT 'EXACT',h||':'||a,0 FROM generate_series(0,5) h CROSS JOIN generate_series(0,5) a
 UNION ALL SELECT 'RESULT_BTTS',s||'/'||b,0 FROM unnest(ARRAY['HOME','DRAW','AWAY']) s CROSS JOIN unnest(ARRAY['YES','NO']) b
 UNION ALL SELECT 'RESULT_OU',s||'/'||b,k/2.0 FROM unnest(ARRAY['HOME','DRAW','AWAY']) s CROSS JOIN unnest(ARRAY['OVER','UNDER']) b CROSS JOIN generate_series(3,7,2) k
 UNION ALL SELECT 'BTTS_OU',s||'/'||b,k/2.0 FROM unnest(ARRAY['OVER','UNDER']) s CROSS JOIN unnest(ARRAY['YES','NO']) b CROSS JOIN generate_series(3,7,2) k
 UNION ALL SELECT m,'EXACT',k FROM unnest(ARRAY['TOTAL_EXACT','HOME_EXACT','AWAY_EXACT']) m CROSS JOIN generate_series(0,5) k
 UNION ALL SELECT 'MARGIN',s,k FROM unnest(ARRAY['HOME','AWAY']) s CROSS JOIN generate_series(1,3) k
$fn$;

CREATE OR REPLACE FUNCTION betags_quant.market_report(fid bigint,ko timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' SET statement_timeout TO '25s' AS $fn$
DECLARE card jsonb; snap public.betags_v1_odds_snapshots%ROWTYPE; lh double precision; la double precision; model_status text:='SIN_MODELO'; pred_at timestamptz; raw jsonb; result jsonb; cat jsonb;
BEGIN
 IF fid IS NULL OR fid<=0 OR ko IS NULL THEN RAISE EXCEPTION 'Identidad invalida' USING ERRCODE='22023';END IF;
 card:=public.betags_v18c_fixture_card_core(fid,ko);
 IF card->>'estado'<>'OK_TARJETA' THEN RETURN jsonb_build_object('estado',card->>'estado','fixture_id',fid,'external_calls',0);END IF;
 IF card#>>'{prediction,modelos,0,estado}'='REGISTRADO' AND (card#>>'{prediction,generated_at}')::timestamptz<ko THEN
  lh:=(card#>>'{prediction,lambda_home}')::double precision;la:=(card#>>'{prediction,lambda_away}')::double precision;
  pred_at:=(card#>>'{prediction,generated_at}')::timestamptz;model_status:='GEO_REGISTRADO';
 ELSIF card#>>'{geo_preview,estado}'='PREVIA_NO_REGISTRADA' THEN
  lh:=(card#>>'{geo_preview,lambda_home}')::double precision;la:=(card#>>'{geo_preview,lambda_away}')::double precision;
  pred_at:=(card#>>'{geo_preview,evaluado_en}')::timestamptz;model_status:='GEO_PREVIA';
 END IF;
 IF lh IS NULL OR la IS NULL OR NOT(lh BETWEEN 0 AND 20 AND la BETWEEN 0 AND 20) THEN lh:=NULL;la:=NULL;model_status:='SIN_MODELO';END IF;
 -- Use only the newest captured, exact-identity provider snapshot passing existing provenance checks.
 SELECT s.* INTO snap FROM public.betags_v1_odds_snapshots s
 WHERE s.fixture_id=fid AND s.kickoff=ko AND s.captured_at<ko-interval '5 minutes'
 AND s.captured_at<=statement_timestamp() AND s.provider_updated_at<=s.captured_at
 AND CASE WHEN public.betags_v1_odds_payload_status(fid,ko,s.captured_at,s.payload) IN('CAPTURA_VIGENTE','CAPTURA_ANTIGUA','SIN_MERCADOS')
 THEN s.provider_updated_at=(s.payload#>>'{response,0,update}')::timestamptz ELSE false END
 ORDER BY s.captured_at DESC,s.id DESC LIMIT 1;
 raw:=snap.payload;
 WITH rawq AS MATERIALIZED(SELECT * FROM betags_quant.raw_quotes(raw,fid) WHERE price>1 AND price<=1000 AND bid>0 AND bname IS NOT NULL),
 mapped AS MATERIALIZED(SELECT r.*,n.market,n.selection,n.line FROM rawq r CROSS JOIN LATERAL betags_quant.normal_quote(r.mid,r.mname,r.label) n),
 -- Duplicate or conflicting rows from a single book cannot be selected.
 uniqueq AS MATERIALIZED(SELECT market,selection,line,bid,min(bname) bname,min(price) price FROM mapped GROUP BY market,selection,line,bid HAVING count(*)=1),
 fullgroups AS MATERIALIZED(
 SELECT market,line,bid,sum(1/price) denom FROM uniqueq
 WHERE market IN('1X2','BTTS','HOME_SCORE','AWAY_SCORE','ODD_EVEN') OR (market IN('OU','GOAL_LINE','HOME_TOTAL','AWAY_TOTAL') AND mod(line,1)=0.5)
 GROUP BY market,line,bid HAVING count(*)=CASE WHEN market='1X2' THEN 3 ELSE 2 END
 ),
 best AS MATERIALIZED(SELECT DISTINCT ON(q.market,q.selection,q.line) q.*,CASE WHEN g.denom>0 THEN (1/q.price)/g.denom END no_vig FROM uniqueq q LEFT JOIN fullgroups g USING(market,line,bid) ORDER BY q.market,q.selection,q.line,q.price DESC,q.bid),
 keys AS MATERIALIZED(SELECT * FROM betags_quant.baseline_keys() UNION SELECT market,selection,line FROM best),
 grid AS MATERIALIZED(SELECT * FROM betags_quant.score_grid(lh,la)),
 outcomes AS MATERIALIZED(SELECT k.market,k.selection,k.line,g.p,betags_quant.settle(k.market,k.selection,k.line,g.h,g.a) o FROM keys k CROSS JOIN grid g),
 probs AS MATERIALIZED(SELECT market,selection,line,sum(p) mass,
 coalesce(sum(p) FILTER(WHERE o=1),0) win,coalesce(sum(p) FILTER(WHERE o=.5),0) half_win,coalesce(sum(p) FILTER(WHERE o=0),0) push,
 coalesce(sum(p) FILTER(WHERE o=-.5),0) half_loss,coalesce(sum(p) FILTER(WHERE o=-1),0) loss
 FROM outcomes WHERE o IS NOT NULL GROUP BY market,selection,line HAVING sum(p) BETWEEN 1-1e-9 AND 1+1e-9),
 estimates AS (SELECT k.*,p.win,p.half_win,p.push,p.half_loss,p.loss,p.win+p.half_win/2 w,p.loss+p.half_loss/2 loss_weight,b.price,b.bid,b.bname,b.no_vig FROM keys k LEFT JOIN probs p USING(market,selection,line) LEFT JOIN best b USING(market,selection,line))
 SELECT coalesce(jsonb_agg(jsonb_build_object('market',market,'selection',selection,'line',line,'p_win',win,'p_half_win',half_win,'p_push',push,'p_half_loss',half_loss,'p_loss',loss,
 'fair_odds',CASE WHEN w>0 THEN 1+loss_weight/w END,'odds',price,'bookmaker_id',bid,'bookmaker_name',bname,'implied_probability',CASE WHEN price>1 THEN 1/price END,'no_vig_probability',no_vig,
 'ev',CASE WHEN price>1 AND w IS NOT NULL THEN (price-1)*w-loss_weight END,'eligible_bot',false) ORDER BY market,line,selection),'[]'::jsonb) INTO result FROM estimates;
 WITH rq AS MATERIALIZED(SELECT * FROM betags_quant.raw_quotes(raw,fid) WHERE price>1 AND price<=1000 AND bid>0),
 c AS (SELECT mid,mname,count(DISTINCT bid) books,count(DISTINCT label) selections,count(*) quotes,count(*) FILTER(WHERE EXISTS(SELECT 1 FROM betags_quant.normal_quote(rq.mid,rq.mname,rq.label))) mapped FROM rq GROUP BY mid,mname)
 SELECT coalesce(jsonb_agg(jsonb_build_object('provider_market_id',mid,'name',mname,'bookmakers',books,'selections',selections,'quotes',quotes,'mapped_quotes',mapped) ORDER BY mname,mid),'[]'::jsonb) INTO cat FROM c;
 RETURN jsonb_build_object('estado','OK_MARKETS','version','BETAGS_V51_GEO_FT','fixture_id',fid,'kickoff',ko,'model_status',model_status,'model_at',pred_at,'lambda_home',lh,'lambda_away',la,'confidence',NULL,'external_calls',0,'markets',result,'catalog',cat,
 'snapshot_id',snap.id,'captured_at',snap.captured_at,'provider_updated_at',snap.provider_updated_at,'odds_status',CASE WHEN snap.id IS NULL THEN 'SIN_CAPTURA' WHEN ko<=statement_timestamp() THEN 'HISTORICA' WHEN snap.provider_updated_at<statement_timestamp()-interval '60 minutes' THEN 'ANTIGUA' ELSE 'CAPTURADA' END,'eligible_bot',false);
END $fn$;

CREATE OR REPLACE FUNCTION public.betags_v51_read_goal_markets(p_fixture_id bigint,p_kickoff timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '25s' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 RETURN betags_quant.market_report(p_fixture_id,p_kickoff);
END $fn$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA betags_quant FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.betags_v51_read_goal_markets(bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v51_read_goal_markets(bigint,timestamptz) TO authenticated;

-- Chronological audit of a single fixed expanded market/selection. No bot or alert writes.
CREATE OR REPLACE FUNCTION betags_quant.validate_market(m text,s text,l numeric,dfrom date,dto date,league bigint,hours_before integer,max_age integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' SET statement_timeout TO '30s' AS $fn$
DECLARE j jsonb; universe bigint;b timestamptz;e timestamptz;
BEGIN
 IF m IS NULL OR s IS NULL OR l IS NULL OR betags_quant.settle(m,s,l,0,0) IS NULL OR dfrom IS NULL OR dto IS NULL OR dto<dfrom OR dto-dfrom>92 OR dto>(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date OR hours_before IS NULL OR hours_before NOT BETWEEN 3 AND 48 OR max_age IS NULL OR max_age NOT BETWEEN 30 AND 360 OR (league IS NOT NULL AND league<=0) THEN RAISE EXCEPTION 'Parametros de validacion invalidos' USING ERRCODE='22023';END IF;
 b:=dfrom::timestamp AT TIME ZONE 'America/Mexico_City';e:=(dto+1)::timestamp AT TIME ZONE 'America/Mexico_City';
 SELECT count(*) INTO universe FROM public.betags_v1_fixtures f WHERE f.kickoff>=b AND f.kickoff<e AND f.status='FT' AND f.home_goals_90>=0 AND f.away_goals_90>=0 AND (league IS NULL OR f.league_id=league);
 WITH chosen AS MATERIALIZED(
  SELECT DISTINCT ON(g.fixture_id,g.kickoff) g.*,g.kickoff-make_interval(hours=>hours_before) decision_at
  FROM public.betags_v1_prediction_log g
  WHERE g.kickoff>=b AND g.kickoff<e AND (league IS NULL OR g.league_id=league)
  AND g.model_version='GEO_V1_PROSPECTIVO' AND g.source_kind='API_FOOTBALL'
  AND g.generated_at<=g.kickoff-make_interval(hours=>hours_before)
  AND g.cutoff<=g.generated_at AND g.latest_input_kickoff<g.cutoff AND g.calendar_fetched_at<=g.generated_at AND g.season_fetched_at<=g.generated_at
  AND g.lambda_home BETWEEN 0 AND 20 AND g.lambda_away BETWEEN 0 AND 20
  ORDER BY g.fixture_id,g.kickoff,g.generated_at DESC,g.id DESC
 ),verified AS MATERIALIZED(
  SELECT g.*,r.hg,r.ag,r.settled_at,betags_quant.settle(m,s,l,r.hg,r.ag) outcome
  FROM chosen g JOIN public.betags_v1_prediction_results r ON r.prediction_id=g.id
  JOIN public.betags_v1_fixtures f ON f.fixture_id=g.fixture_id AND f.kickoff=g.kickoff AND f.league_id=g.league_id AND f.season=g.season AND f.home_id=g.home_id AND f.away_id=g.away_id
  WHERE f.status='FT' AND r.hg=f.home_goals_90 AND r.ag=f.away_goals_90 AND r.hg>=0 AND r.ag>=0
  AND r.result_fetched_at>g.kickoff AND r.result_fetched_at<=r.settled_at AND r.settled_at<=statement_timestamp()
  AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts a WHERE a.fixture_id=g.fixture_id)
 ),probs AS MATERIALIZED(
 SELECT v.*,p.win,p.hw,p.push,p.hl,p.loss FROM verified v
 CROSS JOIN LATERAL (
  SELECT coalesce(sum(g.p) FILTER(WHERE o=1),0) win,coalesce(sum(g.p) FILTER(WHERE o=.5),0) hw,coalesce(sum(g.p) FILTER(WHERE o=0),0) push,coalesce(sum(g.p) FILTER(WHERE o=-.5),0) hl,coalesce(sum(g.p) FILTER(WHERE o=-1),0) loss
  FROM betags_quant.score_grid(v.lambda_home,v.lambda_away) g CROSS JOIN LATERAL (VALUES(betags_quant.settle(m,s,l,g.h,g.a))) x(o)
  WHERE o IS NOT NULL HAVING sum(g.p) BETWEEN 1-1e-9 AND 1+1e-9
 ) p
 ),quotes AS MATERIALIZED(
 SELECT p.*,q.price,q.bid,q.bname,snap.captured_at quote_at,snap.provider_updated_at
 FROM probs p LEFT JOIN LATERAL (
   SELECT z.* FROM public.betags_v1_odds_snapshots z WHERE z.fixture_id=p.fixture_id AND z.kickoff=p.kickoff AND z.captured_at<=p.decision_at AND z.provider_updated_at<=z.captured_at
   AND CASE WHEN public.betags_v1_odds_payload_status(p.fixture_id,p.kickoff,z.captured_at,z.payload) IN('CAPTURA_VIGENTE','CAPTURA_ANTIGUA','SIN_MERCADOS') THEN z.provider_updated_at=(z.payload#>>'{response,0,update}')::timestamptz ELSE false END
   ORDER BY z.captured_at DESC,z.id DESC LIMIT 1
 ) snap ON true LEFT JOIN LATERAL (
   SELECT r.bid,min(r.bname) bname,min(r.price) price FROM betags_quant.raw_quotes(snap.payload,p.fixture_id) r CROSS JOIN LATERAL betags_quant.normal_quote(r.mid,r.mname,r.label) k
   WHERE k.market=m AND k.selection=s AND k.line=l AND r.price>1 AND r.price<=1000 AND r.bid>0 AND r.bname IS NOT NULL
   AND snap.provider_updated_at>=p.decision_at-make_interval(mins=>max_age)
   GROUP BY r.bid HAVING count(*)=1 ORDER BY min(r.price) DESC,r.bid LIMIT 1
 ) q ON true
 ),scored AS MATERIALIZED(
 SELECT q.*,CASE outcome WHEN 1 THEN win WHEN .5 THEN hw WHEN 0 THEN push WHEN -.5 THEN hl WHEN -1 THEN loss END actual_p,
 (win-(outcome=1)::int)^2+(hw-(outcome=.5)::int)^2+(push-(outcome=0)::int)^2+(hl-(outcome=-.5)::int)^2+(loss-(outcome=-1)::int)^2 as brier,
 CASE WHEN price IS NOT NULL THEN CASE WHEN outcome>0 THEN outcome*(price-1) ELSE outcome END END profit,
 CASE WHEN price IS NOT NULL THEN (price-1)*(win+hw/2)-(loss+hl/2) END ev FROM quotes q
 ),economic AS MATERIALIZED(
 SELECT *,sum(profit) OVER(ORDER BY settled_at,fixture_id,kickoff ROWS UNBOUNDED PRECEDING) equity,
 row_number() OVER(ORDER BY settled_at,fixture_id,kickoff)-row_number() OVER(PARTITION BY sign(profit) ORDER BY settled_at,fixture_id,kickoff) run_group
 FROM scored WHERE profit IS NOT NULL
 ),dd AS (SELECT greatest(0,max(equity) OVER(ORDER BY settled_at,fixture_id,kickoff ROWS UNBOUNDED PRECEDING))-equity drawdown FROM economic),
 streak AS (SELECT sign(profit) sign,count(*) len FROM economic GROUP BY sign(profit),run_group),
 a AS (
 SELECT count(*) n,count(*) FILTER(WHERE price IS NOT NULL) nq,count(*) FILTER(WHERE outcome=1) wins,count(*) FILTER(WHERE outcome=.5) half_wins,count(*) FILTER(WHERE outcome=0) pushes,count(*) FILTER(WHERE outcome=-.5) half_losses,count(*) FILTER(WHERE outcome=-1) losses,
 avg(brier) brier,avg(-ln(greatest(1e-15,actual_p))) log_loss,sum(profit) profit,avg(profit) yield,avg(price) avg_odds,avg(ev) avg_ev FROM scored
 )
 SELECT jsonb_build_object('estado','OK_VALIDATION','version','BETAGS_V51_STRICT_GEO_MARKET','external_calls',0,'market',m,'selection',s,'line',l,'league_id',league,'from',dfrom,'to',dto,'decision_hours',hours_before,'odds_max_age_min',max_age,
 'calendar_finished',universe,'registered_before_cutoff',(SELECT count(*) FROM chosen),'verified_results',n,'quoted',nq,'wins',wins,'half_wins',half_wins,'pushes',pushes,'half_losses',half_losses,'losses',losses,
 'brier_5class',brier,'log_loss_5class',log_loss,'profit_units',profit,'yield',yield,'average_odds',avg_odds,'mean_ev',avg_ev,
 'max_drawdown',(SELECT max(drawdown) FROM dd),'max_win_streak',(SELECT coalesce(max(len),0) FROM streak WHERE sign=1),'max_loss_streak',(SELECT coalesce(max(len),0) FROM streak WHERE sign=-1),
 'confidence',NULL,'sample_state',CASE WHEN n<200 OR nq<200 THEN 'MUESTRA_INSUFICIENTE' ELSE 'REQUIERE_WALK_FORWARD' END,'eligible_bot',false,
 'rows',(SELECT coalesce(jsonb_agg(jsonb_build_object('fixture_id',fixture_id,'home',home_team,'away',away_team,'league_id',league_id,'kickoff',kickoff,'decision_at',decision_at,'settled_at',settled_at,'outcome',outcome,'odds',price,'quote_at',quote_at,'bookmaker',bname,'profit_units',profit) ORDER BY kickoff,fixture_id),'[]'::jsonb) FROM (SELECT * FROM scored ORDER BY kickoff,fixture_id LIMIT 500) p),'rows_truncated',n>500) INTO j FROM a;
 RETURN j;
END $fn$;

CREATE OR REPLACE FUNCTION public.betags_v51_validate_market(p_market text,p_selection text,p_line numeric,p_from date,p_to date,p_league bigint,p_hours_before integer,p_max_age integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '30s' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 RETURN betags_quant.validate_market(p_market,p_selection,p_line,p_from,p_to,p_league,p_hours_before,p_max_age);
END $fn$;
REVOKE ALL ON FUNCTION betags_quant.validate_market(text,text,numeric,date,date,bigint,integer,integer) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.betags_v51_validate_market(text,text,numeric,date,date,bigint,integer,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v51_validate_market(text,text,numeric,date,date,bigint,integer,integer) TO authenticated;

DO $test$
DECLARE t record; settled numeric; x record; z jsonb; c integer; n integer; q record;
BEGIN
 FOR t IN SELECT * FROM (VALUES
 ('OU','OVER',2.25::numeric,1,1,-0.5::numeric),('OU','UNDER',2.25,1,1,.5),
 ('OU','OVER',2.75,2,1,.5),('OU','UNDER',2.75,2,1,-.5),
 ('OU','OVER',3,2,1,0),('OU','UNDER',3,2,1,0),
 ('OU','OVER',2.5,2,1,1),('OU','UNDER',2.5,2,1,-1),
 ('HOME_TOTAL','OVER',1.5,2,0,1),('AWAY_TOTAL','OVER',1.5,2,0,-1),
 ('AH','HOME',-.25,1,1,-.5),('AH','AWAY',-.25,1,1,.5),
 ('AH','HOME',-.75,2,1,.5),('AH','AWAY',-.75,2,1,-.5),
 ('AH','HOME',-1,2,1,0),('AH','HOME',.25,1,1,.5),
 ('EH','DRAW',-1,2,1,1),('EH','AWAY',-1,2,1,-1),
 ('DNB','HOME',0,1,1,0),('DNB','AWAY',0,1,1,0),
 ('DC','HOME/DRAW',0,0,0,1),('DC','HOME/AWAY',0,1,1,-1),
 ('EXACT','2:1',0,2,1,1),('EXACT','1:2',0,2,1,-1),
 ('BTTS','YES',0,2,0,-1),('BTTS','NO',0,2,0,1),
 ('RESULT_BTTS','HOME/YES',0,2,1,1),('RESULT_OU','HOME/OVER',2.5,2,1,1),
 ('BTTS_OU','UNDER/YES',2.5,1,1,1),('WIN_NIL','HOME',0,2,0,1),
 ('HOME_SCORE','NO',0,0,2,1),('ODD_EVEN','ODD',0,1,2,1),
 ('HOME_EXACT','EXACT',2,2,0,1),('MARGIN','AWAY_PLUS',4,0,5,1),
 ('UNKNOWN','HOME',0,1,0,NULL),('OU','OVER',2.1,2,1,NULL),
 ('RESULT_OU','HOME/OVER',2.25,2,1,NULL)
 ) AS t(m,s,l,h,a,expected) LOOP
  settled:=betags_quant.settle(t.m,t.s,t.l,t.h,t.a);
  IF settled IS DISTINCT FROM t.expected THEN RAISE EXCEPTION 'Settlement test % % %: % != %',t.m,t.s,t.l,settled,t.expected;END IF;
 END LOOP;
 FOR t IN SELECT * FROM (VALUES (0::double precision,0::double precision),(1.65,.95),(4.5,3.2),(20,20)) x(lh,la) LOOP
  SELECT sum(p) mass,sum(p) FILTER(WHERE h>a) ph,sum(p) FILTER(WHERE h=a) pd,sum(p) FILTER(WHERE h<a) pa,
  sum(p) FILTER(WHERE h+a>2) po,sum(p) FILTER(WHERE h>0 AND a>0) pb INTO x FROM betags_quant.score_grid(t.lh,t.la);
  SELECT * INTO q FROM public.betags_v1_poisson_markets(t.lh,t.la);
  IF x.mass IS NULL OR abs(x.mass-1)>1e-9 OR abs(coalesce(x.ph,0)-q.p_home)>1e-9 OR abs(coalesce(x.pd,0)-q.p_draw)>1e-9 OR abs(coalesce(x.pa,0)-q.p_away)>1e-9 OR abs(coalesce(x.po,0)-q.p_over25)>1e-9 OR abs(coalesce(x.pb,0)-q.p_btts_yes)>1e-9 THEN RAISE EXCEPTION 'Grid regression % %',t.lh,t.la;END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM betags_quant.score_grid(-1,1)) OR EXISTS(SELECT 1 FROM betags_quant.score_grid(21,1)) THEN RAISE EXCEPTION 'Out of domain';END IF;
 IF NOT EXISTS(SELECT 1 FROM betags_quant.normal_quote('5','Goals Over/Under','Over 2.25') WHERE market='OU' AND selection='OVER' AND line=2.25) THEN RAISE EXCEPTION 'OU normalization';END IF;
 IF NOT EXISTS(SELECT 1 FROM betags_quant.normal_quote('25','Result/Total Goals','Home/Over 2.5') WHERE market='RESULT_OU' AND selection='HOME/OVER' AND line=2.5) THEN RAISE EXCEPTION 'Result combination normalization';END IF;
 IF NOT EXISTS(SELECT 1 FROM betags_quant.normal_quote('49','Total Goals/Both Teams To Score','u/yes 2.5') WHERE market='BTTS_OU' AND selection='UNDER/YES' AND line=2.5) THEN RAISE EXCEPTION 'BTTS combo normalization';END IF;
 IF EXISTS(SELECT 1 FROM betags_quant.normal_quote('4','Asian Handicap','Away -0.25')) OR EXISTS(SELECT 1 FROM betags_quant.normal_quote('5','Cards Over/Under','Over 2.5')) OR EXISTS(SELECT 1 FROM betags_quant.normal_quote('38','Exact Goals Number','more 7')) THEN RAISE EXCEPTION 'Unsafe normalization';END IF;
 IF has_function_privilege('anon','public.betags_v51_read_goal_markets(bigint,timestamptz)','EXECUTE') OR NOT has_function_privilege('authenticated','public.betags_v51_read_goal_markets(bigint,timestamptz)','EXECUTE') OR has_schema_privilege('authenticated','betags_quant','USAGE') THEN RAISE EXCEPTION 'ACL regression';END IF;
 -- A real fixture with a registered prediction and a raw odds snapshot exercises the full path.
 SELECT f.fixture_id,f.kickoff INTO q FROM public.betags_v1_fixtures f JOIN public.betags_v1_prediction_log g ON g.fixture_id=f.fixture_id AND g.kickoff=f.kickoff JOIN public.betags_v1_odds_snapshots s ON s.fixture_id=f.fixture_id AND s.kickoff=f.kickoff ORDER BY g.generated_at DESC,s.captured_at DESC LIMIT 1;
 IF FOUND THEN
  z:=betags_quant.market_report(q.fixture_id,q.kickoff);
  IF z->>'estado'<>'OK_MARKETS' OR z->>'external_calls'<>'0' OR jsonb_array_length(z->'markets')<100 THEN RAISE EXCEPTION 'Real report %',z->>'estado';END IF;
  SELECT count(*),count(*) FILTER(WHERE e->>'p_win' IS NOT NULL AND abs((e->>'p_win')::numeric+(e->>'p_half_win')::numeric+(e->>'p_push')::numeric+(e->>'p_half_loss')::numeric+(e->>'p_loss')::numeric-1)>1e-8) INTO c,n FROM jsonb_array_elements(z->'markets') e;
  IF n<>0 OR c<100 OR EXISTS(SELECT 1 FROM jsonb_array_elements(z->'markets') e WHERE e->>'eligible_bot'<>'false') THEN RAISE EXCEPTION 'Probability normalization or unsafe activation';END IF;
 END IF;
END $test$;

DO $test$
DECLARE j jsonb; d date:=(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date; r jsonb;
BEGIN
 IF betags_quant.settle('MARGIN','HOME',0,2,0) IS NOT NULL THEN RAISE EXCEPTION 'Invalid margin line';END IF;
 j:=betags_quant.validate_market('OU','OVER',2.25,d-7,d,NULL,3,180);
 IF j->>'estado'<>'OK_VALIDATION' OR j->>'eligible_bot'<>'false' OR j->>'external_calls'<>'0' OR (j->>'quoted')::int>(j->>'verified_results')::int OR (j->>'verified_results')::int>(j->>'registered_before_cutoff')::int THEN RAISE EXCEPTION 'Validation consistency';END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(j->'rows') LOOP
  IF (r->>'decision_at')::timestamptz >= (r->>'kickoff')::timestamptz OR (r->>'quote_at')::timestamptz > (r->>'decision_at')::timestamptz THEN RAISE EXCEPTION 'Temporal leakage';END IF;
 END LOOP;
 IF has_function_privilege('anon','public.betags_v51_validate_market(text,text,numeric,date,date,bigint,integer,integer)','EXECUTE') OR NOT has_function_privilege('authenticated','public.betags_v51_validate_market(text,text,numeric,date,date,bigint,integer,integer)','EXECUTE') THEN RAISE EXCEPTION 'Validation ACL';END IF;
END $test$;
