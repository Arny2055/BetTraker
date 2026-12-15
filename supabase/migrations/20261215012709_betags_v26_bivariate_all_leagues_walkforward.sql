CREATE OR REPLACE FUNCTION public.betags_v26_read_bivariate(p_fixture_id bigint, p_kickoff timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
AS $function$
declare f public.betags_v1_fixtures%rowtype; t timestamptz:=statement_timestamp(); sf timestamptz; rec record; h double precision; a double precision; c double precision; outp jsonb;
begin
 if auth.uid() is null or not exists(select 1 from public.betags_v1_readers where user_id=auth.uid()) then raise exception 'No autorizado' using errcode='42501'; end if;
 select * into f from public.betags_v1_fixtures where fixture_id=p_fixture_id;
 if not found or f.kickoff is distinct from p_kickoff then return jsonb_build_object('estado','IDENTIDAD_NO_VERIFICADA','external_calls',0);end if;
 if f.status is distinct from 'NS' or f.kickoff<=t+interval '5 minutes' then return jsonb_build_object('estado','FUERA_CORTE_PREPARTIDO','external_calls',0);end if;
 if f.updated_at is null or f.updated_at not between t-interval '6 hours' and t then return jsonb_build_object('estado','CALENDARIO_NO_CONCILIADO','external_calls',0);end if;
 select s.source_fetched_at into sf from public.betags_v22b_manifest s join public.betags_v22a_leagues l on l.league_id=s.league_id and l.temporada_actual=s.season where s.league_id=f.league_id and s.season=f.season and s.apta_datos_actuales and s.source_fetched_at<=t;
 if not found then return jsonb_build_object('estado','TEMPORADA_ACTUAL_NO_ADMITIDA_O_DESACTUALIZADA','external_calls',0);end if;
 if not exists(select 1 from public.betags_v22b_rows_current v where v.fixture_id=f.fixture_id and v.league_id=f.league_id and v.season=f.season and v.kickoff=f.kickoff and v.home_id=f.home_id and v.away_id=f.away_id and v.disposition='NS_VALIDO' and v.source_fetched_at=sf) then return jsonb_build_object('estado','IDENTIDAD_TEMPORADA_NO_CONCILIADA','external_calls',0); end if;
 with hist as materialized (
 select z.fixture_id,z.home_id,z.away_id,z.hg::double precision hg,z.ag::double precision ag,z.kickoff
 from public.betags_v22b_history z where z.league_id=f.league_id and z.season=f.season and z.source_fetched_at=sf and z.kickoff<=least(t,sf)-interval '3 hours' and z.fixture_id<>f.fixture_id and z.hg>=0 and z.ag>=0
 and not exists(select 1 from public.betags_v1_archive_conflicts x where x.fixture_id=z.fixture_id)
 ), league as (select count(*) n,sum(hg) sh,sum(ag) sa,max(kickoff) last_kickoff from hist),
 home_stats as (select home_id,count(*) n,sum(hg) gf,sum(ag) gc from hist group by home_id),
 away_stats as (select away_id,count(*) n,sum(ag) gf,sum(hg) gc from hist group by away_id),
 residuals as (
 select z.hg-((hs.gf-z.hg)/(hs.n-1))*((ast.gc-z.hg)/(ast.n-1))/nullif((l.sh-z.hg)/(l.n-1),0) rh,
 z.ag-((ast.gf-z.ag)/(ast.n-1))*((hs.gc-z.ag)/(hs.n-1))/nullif((l.sa-z.ag)/(l.n-1),0) ra
 from hist z join home_stats hs using(home_id) join away_stats ast using(away_id) cross join league l
 where hs.n>=5 and ast.n>=5 and l.n>=60
 ), cov as (select count(*) filter(where rh is not null and ra is not null) n,covar_samp(rh,ra) raw from residuals)
 select l.n nl,l.sh/nullif(l.n,0) mh,l.sa/nullif(l.n,0) ma,l.last_kickoff,hs.n nh,hs.gf/nullif(hs.n,0) hgf,hs.gc/nullif(hs.n,0) hgc,ast.n na,ast.gf/nullif(ast.n,0) agf,ast.gc/nullif(ast.n,0) agc,cov.n nc,cov.raw into rec from league l cross join cov left join home_stats hs on hs.home_id=f.home_id left join away_stats ast on ast.away_id=f.away_id;
 if rec.nl<60 or coalesce(rec.nh,0)<5 or coalesce(rec.na,0)<5 or rec.nc<40 or rec.mh<=0 or rec.ma<=0 or rec.raw is null then return jsonb_build_object('estado','MUESTRA_INSUFICIENTE','home_pj',rec.nh,'away_pj',rec.na,'league_pj',rec.nl,'covariance_pj',rec.nc,'external_calls',0);end if;
 h:=rec.hgf*rec.agc/rec.mh;a:=rec.agf*rec.hgc/rec.ma;
 -- Marginal means are fixed; shared covariance estimated from leave-one-out residuals, shrunk toward independence.
 c:=least(0.95*least(h,a),greatest(0.0,rec.raw*rec.nc/(rec.nc+100.0)));
 outp:=public.betags_v26_bivariate_markets(h,a,c);
 if outp is null then return jsonb_build_object('estado','PARAMETROS_INVALIDOS','external_calls',0);end if;
 return outp||jsonb_build_object('estado','PREVIA_EXPERIMENTAL','modelo','BIVARIADO_GF_GC_V1','fixture_id',f.fixture_id,'kickoff',f.kickoff,'season',f.season,'evaluado_en',t,'source_fetched_at',sf,'latest_input_kickoff',rec.last_kickoff,'lambda_home',h,'lambda_away',a,'correlation',case when h>0 and a>0 then c/sqrt(h*a) else 0 end,'covariance_raw',rec.raw,'covariance_pj',rec.nc,'home_pj',rec.nh,'away_pj',rec.na,'league_pj',rec.nl,'home_gf',rec.hgf,'home_gc',rec.hgc,'away_gf',rec.agf,'away_gc',rec.agc,'league_avg_home',rec.mh,'league_avg_away',rec.ma,'attack_home',rec.hgf/rec.mh,'defense_home',rec.hgc/rec.ma,'attack_away',rec.agf/rec.ma,'defense_away',rec.agc/rec.mh,'external_calls',0,'registered',false);
end $function$
;
create function public.betags_v26_backtest_bivariate(p_league bigint) returns jsonb language sql stable security definer set search_path='' set statement_timeout='45s' as $$
with authz as materialized (select exists(select 1 from public.betags_v1_readers where user_id=auth.uid()) or current_setting('role',true)='postgres' or session_user='postgres' and current_setting('role',true)='none' as ok),
hist as materialized (
 select h.fixture_id,h.league_id,h.season,h.home_id,h.away_id,h.kickoff,h.hg::double precision hg,h.ag::double precision ag
 from public.betags_v22b_history h join public.betags_v22a_leagues l on l.league_id=h.league_id and l.temporada_actual=h.season cross join authz z
 where z.ok and h.league_id=p_league and h.source_fetched_at<=statement_timestamp() and h.kickoff<h.source_fetched_at-interval '3 hours' and h.hg>=0 and h.ag>=0
 and not exists(select 1 from public.betags_v1_archive_conflicts x where x.fixture_id=h.fixture_id)
), samples as materialized (
 select t.*,v.* from hist t cross join lateral (
 with tr as materialized (select * from hist h where h.kickoff<t.kickoff-interval '30 hours' and h.fixture_id<>t.fixture_id),
 l as (select count(*) n,sum(hg) sh,sum(ag) sa,max(kickoff) latest from tr),
 hs as (select home_id,count(*) n,sum(hg) gf,sum(ag) gc from tr group by home_id),
 ast as (select away_id,count(*) n,sum(ag) gf,sum(hg) gc from tr group by away_id),
 res as (
 select z.hg-((hs.gf-z.hg)/(hs.n-1))*((ast.gc-z.hg)/(ast.n-1))/nullif((l.sh-z.hg)/(l.n-1),0) rh,
 z.ag-((ast.gf-z.ag)/(ast.n-1))*((hs.gc-z.ag)/(hs.n-1))/nullif((l.sa-z.ag)/(l.n-1),0) ra
 from tr z join hs using(home_id) join ast using(away_id) cross join l where hs.n>=5 and ast.n>=5 and l.n>=60
 ), cov as (select count(*) filter(where rh is not null and ra is not null) nc,covar_samp(rh,ra) raw from res)
 select l.n nl,l.sh/nullif(l.n,0) mh,l.sa/nullif(l.n,0) ma,l.latest,hs.n nh,hs.gf/nullif(hs.n,0) hgf,hs.gc/nullif(hs.n,0) hgc,ast.n na,ast.gf/nullif(ast.n,0) agf,ast.gc/nullif(ast.n,0) agc,cov.nc,cov.raw from l cross join cov left join hs on hs.home_id=t.home_id left join ast on ast.away_id=t.away_id
 where l.n>=60 and hs.n>=5 and ast.n>=5 and cov.nc>=40 and cov.raw is not null and l.sh>0 and l.sa>0
 ) v
), params as materialized (
 select *,hgf*agc/mh lh,agf*hgc/ma la,sqrt(hgf*agc) gh,sqrt(agf*hgc) ga from samples
), probs as materialized (
 select *,least(0.95*least(lh,la),greatest(0.0,raw*nc/(nc+100.0))) c,
 array[(hg>ag)::int,(hg=ag)::int,(hg<ag)::int,(hg+ag>=3)::int,(hg+ag<3)::int,(hg>0 and ag>0)::int,(hg=0 or ag=0)::int] y
 from params
), paired as materialized (
 select t.*,public.betags_v26_bivariate_markets(gh,ga,0) g,public.betags_v26_bivariate_markets(lh,la,0) m,public.betags_v26_bivariate_markets(lh,la,c) b,
 jsonb_build_array(a.p_home,a.p_draw,a.p_away,a.p_over25,a.p_under25,a.p_btts_yes,a.p_btts_no) ap
 from probs t left join lateral public.betags_v1_adaptive_poisson_v1(nh,na,nl,hgf::numeric,hgc::numeric,agf::numeric,agc::numeric,mh::numeric,ma::numeric) a on true
), predictions as materialized (
 select t.fixture_id,t.kickoff,t.latest,t.c,t.y,v.model,array(select x::double precision from jsonb_array_elements_text(v.p) with ordinality q(x,i) order by i) p
 from paired t cross join lateral (values ('GEO',g->'probabilidades'),('MULT',m->'probabilidades'),('BIV',b->'probabilidades'),('ADAPTIVE',ap)) v(model,p)
), checked as materialized (
 select *,coalesce(cardinality(p)=7 and not exists(select 1 from unnest(p) u(x) where x is null or not(x between 0 and 1)) and abs(p[1]+p[2]+p[3]-1)<1e-8 and abs(p[4]+p[5]-1)<1e-8 and abs(p[6]+p[7]-1)<1e-8 and latest<kickoff-interval '30 hours',false) ok from predictions
), good as materialized (
 select * from checked where fixture_id in (select fixture_id from checked group by fixture_id having count(*)=4 and bool_and(ok))
), scores as (
 select model,fixture_id,kickoff,s.market,s.brier,s.ll from good cross join lateral (values
 ('1X2',power(p[1]-y[1],2)+power(p[2]-y[2],2)+power(p[3]-y[3],2),-ln(greatest(1e-12,p[case when y[1]=1 then 1 when y[2]=1 then 2 else 3 end]))),
 ('OU25',power(p[4]-y[4],2),-ln(greatest(1e-12,case when y[4]=1 then p[4] else p[5] end))),
 ('BTTS',power(p[6]-y[6],2),-ln(greatest(1e-12,case when y[6]=1 then p[6] else p[7] end)))
 ) s(market,brier,ll)
), metrics as (select model,market,count(*) n,avg(brier) brier,avg(ll) logloss from scores group by model,market),
selection_metrics as (select model,i,count(*) n,avg(power(p[i]-y[i],2)) brier,avg(-ln(greatest(1e-12,case when y[i]=1 then p[i] else 1-p[i] end))) logloss,avg(p[i]) mean_p,avg(y[i]) actual from good cross join generate_series(1,7)i group by model,i)
select case when not (select ok from authz) then jsonb_build_object('estado','NO_AUTORIZADO') else jsonb_build_object('estado',case when (select count(distinct fixture_id) from good)>=50 then 'EXPLORATORIO' else 'MUESTRA_INSUFICIENTE' end,'league_id',p_league,'history',(select count(*) from hist),'eligible',(select count(*) from samples),'paired',(select count(distinct fixture_id) from good),'invalid',(select count(*) from checked where not ok),'positive_cov',(select count(*) from good where model='BIV' and c>0),'avg_cov',(select avg(c) from good where model='BIV'),'metrics',coalesce((select jsonb_agg(to_jsonb(m) order by model,market) from metrics m),'[]'::jsonb),'selections',coalesce((select jsonb_agg(to_jsonb(m) order by model,i) from selection_metrics m),'[]'::jsonb),'mode','WALK_FORWARD_RETROSPECTIVO_30H','external_calls',0,'promoted',false) end;
$$;
revoke all on function public.betags_v26_backtest_bivariate(bigint) from public,anon,authenticated,service_role;
grant execute on function public.betags_v26_backtest_bivariate(bigint) to authenticated;