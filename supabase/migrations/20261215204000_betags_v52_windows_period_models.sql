
-- V52: explicitly selected statistical windows; V49/V50 bot inputs unchanged.
CREATE OR REPLACE FUNCTION betags_quant.team_window_stats(p_league bigint,p_team bigint,p_season integer,p_ko timestamptz,p_cut timestamptz,p_retro boolean,p_window text,p_venue text)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$
WITH hist AS MATERIALIZED (
 SELECT h.*,h.home_id=p_team is_home,row_number() OVER(ORDER BY h.kickoff DESC,h.fixture_id DESC) rn
 FROM betags_features.history h
 WHERE h.league_id=p_league AND NOT h.invalid AND (h.home_id=p_team OR h.away_id=p_team)
 AND (p_venue='ALL' OR (p_venue='HOME' AND h.home_id=p_team) OR (p_venue='AWAY' AND h.away_id=p_team))
 AND h.kickoff<=p_cut-interval '3 hours' AND (p_retro OR h.seen_at<=p_cut)
 AND (p_window NOT IN('CURRENT','PREVIOUS') OR h.season=CASE p_window WHEN 'CURRENT' THEN p_season ELSE p_season-1 END)
 ORDER BY h.kickoff DESC,h.fixture_id DESC LIMIT CASE p_window WHEN '5' THEN 5 WHEN '10' THEN 10 WHEN '15' THEN 15 WHEN '20' THEN 20 ELSE NULL END
), r AS (
 SELECT h.*,CASE WHEN is_home THEN hg ELSE ag END gf,CASE WHEN is_home THEN ag ELSE hg END gc,
 CASE WHEN hh BETWEEN 0 AND hg AND ah BETWEEN 0 AND ag AND (p_retro OR ht_seen_at<=p_cut) THEN CASE WHEN is_home THEN hh ELSE ah END END gfht,
 CASE WHEN hh BETWEEN 0 AND hg AND ah BETWEEN 0 AND ag AND (p_retro OR ht_seen_at<=p_cut) THEN CASE WHEN is_home THEN ah ELSE hh END END gcht,
 s.shots,s.sot,s.corners,s.yellow,s.red,o.shots conceded,o.corners corners_against,s.captured_at stats_captured,o.captured_at opponent_stats_captured,
 CASE WHEN e.fixture_id IS NOT NULL AND (p_retro OR e.available_at<=p_cut) THEN CASE WHEN is_home THEN
 (CASE WHEN hg>ag THEN 1.0 WHEN hg=ag THEN .5 ELSE 0 END)-1/(1+power(10::numeric,(e.away_pre-e.home_pre-60)/400))
 ELSE (CASE WHEN ag>hg THEN 1.0 WHEN ag=hg THEN .5 ELSE 0 END)-1/(1+power(10::numeric,(e.home_pre+60-e.away_pre)/400)) END END adjusted
 FROM hist h LEFT JOIN betags_features.stats s ON s.fixture_id=h.fixture_id AND s.team_id=p_team AND (p_retro OR s.captured_at<=p_cut)
 LEFT JOIN betags_features.stats o ON o.fixture_id=h.fixture_id AND o.team_id=CASE WHEN is_home THEN away_id ELSE home_id END AND (p_retro OR o.captured_at<=p_cut)
 LEFT JOIN betags_features.elo_events e ON e.fixture_id=h.fixture_id
), baseline AS (
 SELECT avg((hg+ag)/2.0) gl FROM betags_features.history h WHERE h.league_id=p_league AND NOT h.invalid AND h.kickoff BETWEEN p_cut-interval '365 days' AND p_cut-interval '3 hours' AND (p_retro OR h.seen_at<=p_cut)
), latest AS (
 SELECT max(kickoff) last_ko FROM betags_features.history h WHERE h.league_id=p_league AND NOT h.invalid AND (h.home_id=p_team OR h.away_id=p_team) AND h.kickoff<=p_cut-interval '3 hours' AND (p_retro OR h.seen_at<=p_cut)
), elo AS (
 SELECT CASE WHEN home_id=p_team THEN home_post ELSE away_post END val FROM betags_features.elo_events e WHERE league_id=p_league AND (home_id=p_team OR away_id=p_team) AND kickoff<=p_cut-interval '3 hours' AND (p_retro OR available_at<=p_cut) ORDER BY kickoff DESC,fixture_id DESC LIMIT 1
), a AS (
 SELECT count(*) n,count(*) FILTER(WHERE gf>gc) wins,count(*) FILTER(WHERE gf=gc) draws,count(*) FILTER(WHERE gf<gc) losses,
 sum(gf) gf_sum,sum(gc) gc_sum,avg(gf) gf,avg(gc) gc,avg(gf+gc) total, count(*) FILTER(WHERE gc=0) clean_sheets,count(*) FILTER(WHERE gf=0) failed_score,
 100*avg((gf+gc>=3)::int) over25,100*avg((gf>0 AND gc>0)::int) btts,
 sum((nrows-rn+1)*(CASE WHEN gf>gc THEN 3 WHEN gf=gc THEN 1 ELSE 0 END))::numeric/nullif(sum(nrows-rn+1),0) weighted,
 count(shots) n_shots,count(sot) n_sot,count(conceded) n_conceded,count(corners) n_corners,count(corners_against) n_ca,count(yellow) n_yellow,count(red) n_red,count(gfht) n_ht,count(adjusted) n_adj,
 avg(shots) shots,avg(sot) sot,avg(conceded) conceded,avg(corners) corners,avg(corners_against) ca,avg(yellow) yellow,avg(red) red,
 100*sum(gf) FILTER(WHERE shots IS NOT NULL)/nullif(sum(shots),0) efficiency,avg(gfht) gfht,avg(gcht) gcht,avg(gf-gfht) gf2,avg(gc-gcht) gc2,
 100*avg((gfht+gcht>0)::int) over05ht,100*avg(adjusted) adjusted,min(kickoff) first_ko,max(kickoff) last_ko,max(seen_at) last_seen,max(stats_captured) last_stats,max(opponent_stats_captured) last_opp_stats
 FROM (SELECT r.*,count(*) OVER() nrows FROM r) q
)
SELECT jsonb_build_object('n',n,'wins',CASE WHEN n>0 THEN wins END,'draws',CASE WHEN n>0 THEN draws END,'losses',CASE WHEN n>0 THEN losses END,
 'gf_total',gf_sum,'gc_total',gc_sum,'goal_difference',gf_sum-gc_sum,'gf',CASE WHEN n>=5 THEN gf END,'gc',CASE WHEN n>=5 THEN gc END,'goals_avg',CASE WHEN n>=5 THEN total END,
 'clean_sheets',CASE WHEN n>0 THEN clean_sheets END,'failed_score',CASE WHEN n>0 THEN failed_score END,'attack',CASE WHEN n>=5 THEN gf/nullif(gl,0) END,'defense',CASE WHEN n>=5 THEN gc/nullif(gl,0) END,
 'over25',CASE WHEN n>=5 THEN over25 END,'under25',CASE WHEN n>=5 THEN 100-over25 END,'btts_yes',CASE WHEN n>=5 THEN btts END,'btts_no',CASE WHEN n>=5 THEN 100-btts END,
 'weighted_form',CASE WHEN n>=5 THEN weighted END,'rest_days',extract(epoch FROM(p_ko-latest.last_ko))/86400,'elo',elo.val,
 'shots',CASE WHEN n_shots>=5 THEN shots END,'sot',CASE WHEN n_sot>=5 THEN sot END,'shots_conceded',CASE WHEN n_conceded>=5 THEN conceded END,'efficiency',CASE WHEN n_shots>=5 THEN efficiency END,
 'corners',CASE WHEN n_corners>=5 THEN corners END,'corners_against',CASE WHEN n_ca>=5 THEN ca END,'yellow',CASE WHEN n_yellow>=5 THEN yellow END,'red',CASE WHEN n_red>=5 THEN red END,
 'gf_ht',CASE WHEN n_ht>=5 THEN gfht END,'gc_ht',CASE WHEN n_ht>=5 THEN gcht END,'gf_2h',CASE WHEN n_ht>=5 THEN gf2 END,'gc_2h',CASE WHEN n_ht>=5 THEN gc2 END,'over05_ht',CASE WHEN n_ht>=5 THEN over05ht END,
 'opponent_adjusted',CASE WHEN n_adj>=5 THEN adjusted END,'first_match',first_ko,'last_match',a.last_ko,'last_seen',last_seen,'last_stats',last_stats,'last_opponent_stats',last_opp_stats,
 'samples',jsonb_build_object('shots',n_shots,'sot',n_sot,'shots_conceded',n_conceded,'corners',n_corners,'corners_against',n_ca,'yellow',n_yellow,'red',n_red,'halftime',n_ht,'opponent_adjusted',n_adj),
 'coverage',jsonb_build_object('shots',n_shots::numeric/nullif(n,0),'sot',n_sot::numeric/nullif(n,0),'corners',n_corners::numeric/nullif(n,0),'yellow',n_yellow::numeric/nullif(n,0),'halftime',n_ht::numeric/nullif(n,0)),
 'possession',NULL,'pass_accuracy',NULL,'shots_inside_box',NULL,'shots_outside_box',NULL,'xg',NULL,'xga',NULL)
FROM a CROSS JOIN baseline CROSS JOIN latest LEFT JOIN elo ON true
$fn$;

CREATE OR REPLACE FUNCTION betags_quant.fixture_window_stats(fid bigint,ko timestamptz,w text,v text)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' SET statement_timeout TO '10s' AS $fn$
DECLARE f record;t timestamptz;retro boolean;h jsonb;a jsonb;
BEGIN
 IF fid IS NULL OR fid<=0 OR ko IS NULL OR w IS NULL OR w NOT IN('5','10','15','20','CURRENT','PREVIOUS') OR v IS NULL OR v NOT IN('ALL','VENUE') THEN RAISE EXCEPTION 'Parametros invalidos' USING ERRCODE='22023';END IF;
 SELECT * INTO f FROM public.betags_v1_fixtures WHERE fixture_id=fid AND kickoff=ko;
 IF NOT FOUND THEN RETURN jsonb_build_object('estado','IDENTIDAD_NO_CONCILIADA','external_calls',0);END IF;
 t:=least(statement_timestamp(),ko-interval '3 hours 40 seconds');retro:=ko<=statement_timestamp();
 h:=betags_quant.team_window_stats(f.league_id,f.home_id,f.season,ko,t,retro,w,CASE WHEN v='VENUE' THEN 'HOME' ELSE 'ALL' END);
 a:=betags_quant.team_window_stats(f.league_id,f.away_id,f.season,ko,t,retro,w,CASE WHEN v='VENUE' THEN 'AWAY' ELSE 'ALL' END);
 RETURN jsonb_build_object('estado','OK_WINDOW_STATS','version','BETAGS_V52_STATS','fixture_id',fid,'kickoff',ko,'cutoff',t,'retro',retro,'window',w,'venue',v,'target_season',CASE w WHEN 'CURRENT' THEN f.season WHEN 'PREVIOUS' THEN f.season-1 END,'min_sample',5,'home',h,'away',a,'source','API-Football archivado: history, stats y Elo derivado','external_calls',0);
END $fn$;
CREATE OR REPLACE FUNCTION public.betags_v52_read_window_stats(p_fixture_id bigint,p_kickoff timestamptz,p_window text,p_venue text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '10s' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 RETURN betags_quant.fixture_window_stats(p_fixture_id,p_kickoff,p_window,p_venue);
END $fn$;
REVOKE ALL ON FUNCTION betags_quant.team_window_stats(bigint,bigint,integer,timestamptz,timestamptz,boolean,text,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION betags_quant.fixture_window_stats(bigint,timestamptz,text,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.betags_v52_read_window_stats(bigint,timestamptz,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v52_read_window_stats(bigint,timestamptz,text,text) TO authenticated;

-- Separate 1H/2H models, conditioned on venue and half outcomes; no division of FT lambdas.
CREATE OR REPLACE FUNCTION betags_quant.period_normal_quote(mid text,nm text,label text)
RETURNS TABLE(period text,market text,selection text,line numeric) LANGUAGE plpgsql IMMUTABLE STRICT SET search_path TO '' AS $fn$
DECLARE id text; name text; n text:=lower(trim(nm));v text:=upper(trim(label));
BEGIN
 CASE
 WHEN (mid,n)=('13','first half winner') THEN period:='1H';id:='1';name:='Match Winner';
 WHEN (mid,n)=('3','second half winner') THEN period:='2H';id:='1';name:='Match Winner';
 WHEN (mid,n)=('6','goals over/under first half') THEN period:='1H';id:='5';name:='Goals Over/Under';
 WHEN (mid,n)=('26','goals over/under - second half') THEN period:='2H';id:='5';name:='Goals Over/Under';
 WHEN (mid,n)=('34','both teams score - first half') THEN period:='1H';id:='8';name:='Both Teams Score';
 WHEN (mid,n)=('35','both teams to score - second half') THEN period:='2H';id:='8';name:='Both Teams Score';
 WHEN (mid,n)=('20','double chance - first half') THEN period:='1H';id:='12';name:='Double Chance';
 WHEN (mid,n)=('33','double chance - second half') THEN period:='2H';id:='12';name:='Double Chance';
 WHEN (mid,n)=('31','correct score - first half') THEN period:='1H';id:='10';name:='Exact Score';
 WHEN (mid,n)=('62','correct score - second half') THEN period:='2H';id:='10';name:='Exact Score';
 WHEN (mid,n)=('105','home team total goals(1st half)') THEN period:='1H';id:='16';name:='Total - Home';
 WHEN (mid,n)=('106','away team total goals(1st half)') THEN period:='1H';id:='17';name:='Total - Away';
 WHEN (mid,n)=('107','home team total goals(2nd half)') THEN period:='2H';id:='16';name:='Total - Home';
 WHEN (mid,n)=('108','away team total goals(2nd half)') THEN period:='2H';id:='17';name:='Total - Away';
 WHEN (mid,n)=('72','goal line (1st half)') THEN period:='1H';id:='50';name:='Goal Line';
 WHEN (mid,n)=('22','odd/even - first half') THEN period:='1H';id:='21';name:='Odd/Even';
 WHEN (mid,n)=('63','odd/even - second half') THEN period:='2H';id:='21';name:='Odd/Even';
 WHEN (mid,n)=('46','exact goals number - first half') THEN period:='1H';id:='38';name:='Exact Goals Number';
 WHEN (mid,n)=('42','second half exact goals number') THEN period:='2H';id:='38';name:='Exact Goals Number';
 WHEN (mid,n)=('7','ht/ft double') AND v~'^(HOME|DRAW|AWAY)/(HOME|DRAW|AWAY)$' THEN period:='HTFT';market:='HTFT';selection:=v;line:=0;RETURN NEXT;RETURN;
 ELSE RETURN;
 END CASE;
 SELECT q.market,q.selection,q.line INTO market,selection,line FROM betags_quant.normal_quote(id,name,label) q;
 IF FOUND THEN RETURN NEXT;END IF;
END $fn$;

CREATE OR REPLACE FUNCTION betags_quant.period_report(fid bigint,ko timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' SET statement_timeout TO '25s' AS $fn$
DECLARE z jsonb;snap public.betags_v1_odds_snapshots%ROWTYPE;lh1 double precision;la1 double precision;lh2 double precision;la2 double precision;outrows jsonb;raw jsonb;mode text;
BEGIN
 z:=betags_quant.fixture_window_stats(fid,ko,'10','VENUE');
 IF z->>'estado'<>'OK_WINDOW_STATS' THEN RETURN z;END IF;
 lh1:=sqrt((z#>>'{home,gf_ht}')::double precision*(z#>>'{away,gc_ht}')::double precision);
 la1:=sqrt((z#>>'{away,gf_ht}')::double precision*(z#>>'{home,gc_ht}')::double precision);
 lh2:=sqrt((z#>>'{home,gf_2h}')::double precision*(z#>>'{away,gc_2h}')::double precision);
 la2:=sqrt((z#>>'{away,gf_2h}')::double precision*(z#>>'{home,gc_2h}')::double precision);
 IF lh1 IS NULL OR la1 IS NULL OR lh2 IS NULL OR la2 IS NULL OR NOT(lh1 BETWEEN 0 AND 10 AND la1 BETWEEN 0 AND 10 AND lh2 BETWEEN 0 AND 10 AND la2 BETWEEN 0 AND 10) THEN lh1:=NULL;la1:=NULL;lh2:=NULL;la2:=NULL;END IF;
 mode:=CASE WHEN lh1 IS NULL THEN 'SIN_MUESTRA' WHEN z->>'retro'='true' THEN 'GEO_PERIODOS_RETROSPECTIVO' ELSE 'GEO_PERIODOS_PREVIA' END;
 SELECT s.* INTO snap FROM public.betags_v1_odds_snapshots s WHERE s.fixture_id=fid AND s.kickoff=ko AND s.captured_at<ko-interval '5 minutes' AND s.captured_at<=statement_timestamp() AND s.provider_updated_at<=s.captured_at
 AND CASE WHEN public.betags_v1_odds_payload_status(fid,ko,s.captured_at,s.payload) IN('CAPTURA_VIGENTE','CAPTURA_ANTIGUA','SIN_MERCADOS') THEN s.provider_updated_at=(s.payload#>>'{response,0,update}')::timestamptz ELSE false END
 ORDER BY s.captured_at DESC,s.id DESC LIMIT 1;
 raw:=snap.payload;
 WITH rq AS MATERIALIZED(SELECT n.*,r.bid,r.bname,r.price FROM betags_quant.raw_quotes(raw,fid) r CROSS JOIN LATERAL betags_quant.period_normal_quote(r.mid,r.mname,r.label) n WHERE r.price>1 AND r.price<=1000 AND r.bid>0 AND r.bname IS NOT NULL),
 uq AS MATERIALIZED(SELECT period,market,selection,line,bid,min(bname) book,min(price) odds FROM rq GROUP BY period,market,selection,line,bid HAVING count(*)=1),
 best AS MATERIALIZED(SELECT DISTINCT ON(period,market,selection,line) * FROM uq ORDER BY period,market,selection,line,odds DESC,bid),
 keys AS MATERIALIZED(
  SELECT p.period,k.market,k.selection,k.line FROM betags_quant.baseline_keys() k CROSS JOIN (VALUES('1H'),('2H')) p(period)
  WHERE k.market IN('1X2','DC','DNB','OU','HOME_TOTAL','AWAY_TOTAL','GOAL_LINE','AH','EH','EXACT','BTTS','ODD_EVEN','TOTAL_EXACT')
  UNION SELECT 'HTFT','HTFT',h||'/'||a,0 FROM unnest(ARRAY['HOME','DRAW','AWAY']) h CROSS JOIN unnest(ARRAY['HOME','DRAW','AWAY']) a
  UNION SELECT period,market,selection,line FROM best
 ), g1 AS MATERIALIZED(SELECT * FROM betags_quant.score_grid(lh1,la1)),
 g2 AS MATERIALIZED(SELECT * FROM betags_quant.score_grid(lh2,la2)),
 grid AS MATERIALIZED(SELECT '1H' period,* FROM g1 UNION ALL SELECT '2H' period,* FROM g2),
 outcomes AS MATERIALIZED(SELECT k.period,k.market,k.selection,k.line,g.p,betags_quant.settle(k.market,k.selection,k.line,g.h,g.a) o FROM keys k JOIN grid g USING(period)),
 half_probs AS (
 SELECT period,market,selection,line,coalesce(sum(p) FILTER(WHERE o=1),0) win,coalesce(sum(p) FILTER(WHERE o=.5),0) hw,coalesce(sum(p) FILTER(WHERE o=0),0) push,coalesce(sum(p) FILTER(WHERE o=-.5),0) hl,coalesce(sum(p) FILTER(WHERE o=-1),0) loss FROM outcomes WHERE o IS NOT NULL GROUP BY period,market,selection,line HAVING sum(p) BETWEEN 1-1e-9 AND 1+1e-9
 ), htft AS MATERIALIZED(
 SELECT (CASE WHEN g1.h>g1.a THEN 'HOME' WHEN g1.h=g1.a THEN 'DRAW' ELSE 'AWAY' END)||'/'||(CASE WHEN g1.h+g2.h>g1.a+g2.a THEN 'HOME' WHEN g1.h+g2.h=g1.a+g2.a THEN 'DRAW' ELSE 'AWAY' END) selection,sum(g1.p*g2.p) win
 FROM g1 CROSS JOIN g2 GROUP BY 1
 ), probs AS(
 SELECT * FROM half_probs UNION ALL SELECT 'HTFT','HTFT',k.selection,0,least(1.0,greatest(0.0,coalesce(h.win,0))),0,0,0,1-least(1.0,greatest(0.0,coalesce(h.win,0))) FROM keys k LEFT JOIN htft h USING(selection) WHERE k.period='HTFT' AND EXISTS(SELECT 1 FROM htft)
 )
 SELECT jsonb_agg(jsonb_build_object('period',k.period,'market',k.market,'selection',k.selection,'line',k.line,'p_win',p.win,'p_half_win',p.hw,'p_push',p.push,'p_half_loss',p.hl,'p_loss',p.loss,
 'odds',q.odds,'bookmaker_id',q.bid,'bookmaker_name',q.book,'fair_odds',CASE WHEN p.win+p.hw/2>0 THEN 1+(p.loss+p.hl/2)/(p.win+p.hw/2) END,'ev',CASE WHEN q.odds>1 THEN (q.odds-1)*(p.win+p.hw/2)-(p.loss+p.hl/2) END,'eligible_bot',false) ORDER BY k.period,k.market,k.line,k.selection) INTO outrows FROM keys k LEFT JOIN probs p USING(period,market,selection,line) LEFT JOIN best q USING(period,market,selection,line);
 RETURN jsonb_build_object('estado','OK_PERIOD_MARKETS','version','BETAGS_V52_PERIOD_GEO','fixture_id',fid,'kickoff',ko,'model_status',mode,'cutoff',z->'cutoff','retro',z->'retro','home_sample',z#>'{home,samples,halftime}','away_sample',z#>'{away,samples,halftime}','lh1',lh1,'la1',la1,'lh2',lh2,'la2',la2,'snap_at',snap.captured_at,'provider_at',snap.provider_updated_at,'markets',coalesce(outrows,'[]'::jsonb),'external_calls',0,'eligible_bot',false);
END $fn$;
CREATE OR REPLACE FUNCTION public.betags_v52_read_period_markets(p_fixture_id bigint,p_kickoff timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '25s' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 RETURN betags_quant.period_report(p_fixture_id,p_kickoff);
END $fn$;
REVOKE ALL ON FUNCTION betags_quant.period_normal_quote(text,text,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION betags_quant.period_report(bigint,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.betags_v52_read_period_markets(bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v52_read_period_markets(bigint,timestamptz) TO authenticated;

DO $test$
DECLARE f record;w text;v text;z jsonb;team jsonb;row jsonb;mass numeric;cnt int;mode text;
BEGIN
 SELECT g.fixture_id,g.kickoff INTO f FROM public.betags_v1_prediction_log g JOIN public.betags_v1_fixtures fx ON fx.fixture_id=g.fixture_id AND fx.kickoff=g.kickoff ORDER BY g.generated_at DESC LIMIT 1;
 IF FOUND THEN
  FOREACH w IN ARRAY ARRAY['5','10','15','20','CURRENT','PREVIOUS'] LOOP
   FOREACH v IN ARRAY ARRAY['ALL','VENUE'] LOOP
    z:=betags_quant.fixture_window_stats(f.fixture_id,f.kickoff,w,v);
    IF z->>'estado'<>'OK_WINDOW_STATS' OR z->>'external_calls'<>'0' OR z->>'window'<>w OR z->>'venue'<>v THEN RAISE EXCEPTION 'Window report % %',w,v;END IF;
    FOR team IN SELECT value FROM jsonb_each(z) WHERE key IN('home','away') LOOP
     cnt:=(team->>'n')::int;
     IF cnt<0 OR (w~'^[0-9]+$' AND cnt>w::int) OR coalesce((team#>>'{samples,halftime}')::int,0)>cnt OR (team->>'last_match')::timestamptz>(z->>'cutoff')::timestamptz-interval '3 hours' THEN RAISE EXCEPTION 'Window sample invariant';END IF;
     IF cnt>0 AND (team->>'wins')::int+(team->>'draws')::int+(team->>'losses')::int<>cnt THEN RAISE EXCEPTION 'Results consistency';END IF;
     IF cnt<5 AND team->>'gf' IS NOT NULL THEN RAISE EXCEPTION 'Insufficient sample';END IF;
     IF cnt=0 AND (team->>'wins' IS NOT NULL OR team->>'gf_total' IS NOT NULL) THEN RAISE EXCEPTION 'Missing values substituted';END IF;
     IF (team#>>'{samples,shots}')::int<5 AND team->>'shots' IS NOT NULL THEN RAISE EXCEPTION 'Insufficient advanced sample';END IF;
    END LOOP;
   END LOOP;
  END LOOP;
  z:=betags_quant.period_report(f.fixture_id,f.kickoff);
  IF z->>'estado'<>'OK_PERIOD_MARKETS' OR z->>'external_calls'<>'0' OR z->>'eligible_bot'<>'false' OR jsonb_array_length(z->'markets')<100 THEN RAISE EXCEPTION 'Period report';END IF;
  IF z->>'model_status'<>'SIN_MUESTRA' THEN
   SELECT sum((e->>'p_win')::numeric) INTO mass FROM jsonb_array_elements(z->'markets') e WHERE e->>'period'='HTFT';
   IF mass IS NULL OR abs(mass-1)>1e-8 THEN RAISE EXCEPTION 'HTFT mass';END IF;
   FOR row IN SELECT value FROM jsonb_array_elements(z->'markets') WHERE value->>'p_win' IS NOT NULL LOOP
    mass:=(row->>'p_win')::numeric+(row->>'p_half_win')::numeric+(row->>'p_push')::numeric+(row->>'p_half_loss')::numeric+(row->>'p_loss')::numeric;
    IF abs(mass-1)>1e-8 OR row->>'eligible_bot'<>'false' THEN RAISE EXCEPTION 'Period probability invariant';END IF;
   END LOOP;
  END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM betags_quant.period_normal_quote('6','Goals Over/Under First Half','Over 0.75') WHERE period='1H' AND market='OU' AND selection='OVER' AND line=.75) THEN RAISE EXCEPTION 'HT normalization';END IF;
 IF NOT EXISTS(SELECT 1 FROM betags_quant.period_normal_quote('7','HT/FT Double','Home/Draw') WHERE period='HTFT' AND selection='HOME/DRAW') THEN RAISE EXCEPTION 'HTFT normalization';END IF;
 IF EXISTS(SELECT 1 FROM betags_quant.period_normal_quote('19','Asian Handicap First Half','Away -1')) OR EXISTS(SELECT 1 FROM betags_quant.period_normal_quote('45','Corners Over Under','Over 2.5')) THEN RAISE EXCEPTION 'Ambiguous mapping';END IF;
 IF has_function_privilege('anon','public.betags_v52_read_window_stats(bigint,timestamptz,text,text)','EXECUTE') OR has_function_privilege('anon','public.betags_v52_read_period_markets(bigint,timestamptz)','EXECUTE') OR NOT has_function_privilege('authenticated','public.betags_v52_read_period_markets(bigint,timestamptz)','EXECUTE') THEN RAISE EXCEPTION 'ACL';END IF;
END $test$;
