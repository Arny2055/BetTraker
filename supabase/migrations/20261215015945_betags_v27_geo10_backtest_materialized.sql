CREATE OR REPLACE FUNCTION public.betags_v27_backtest_geo10(p_league bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
 SET statement_timeout TO '45s'
AS $function$
with hist as materialized (
 select z.* from public.betags_v22b_history z join public.betags_v22a_leagues l on l.league_id=z.league_id and l.temporada_actual=z.season where z.league_id=p_league and z.source_fetched_at<=statement_timestamp() and z.kickoff<z.source_fetched_at-interval '3 hours' and z.hg>=0 and z.ag>=0 and not exists(select 1 from public.betags_v1_archive_conflicts x where x.fixture_id=z.fixture_id)
), eligible as materialized (
 select t.*,h.n home_n,a.n away_n,h.n_all home_all_n,a.n_all away_all_n,h.gf home_gf,h.gc home_gc,a.gf away_gf,a.gc away_gc,h.gf_all all_hgf,h.gc_all all_hgc,a.gf_all all_agf,a.gc_all all_agc,greatest(h.latest,a.latest) latest_input
 from hist t
 cross join lateral (select count(*) filter(where rn<=10) n,count(*) n_all,avg(hg::double precision) filter(where rn<=10) gf,avg(ag::double precision) filter(where rn<=10) gc,avg(hg::double precision) gf_all,avg(ag::double precision) gc_all,max(kickoff) latest from (select z.*,row_number() over(order by kickoff desc,fixture_id desc) rn from hist z where z.home_id=t.home_id and z.fixture_id<>t.fixture_id and z.kickoff<t.kickoff-interval '30 hours') q) h
 cross join lateral (select count(*) filter(where rn<=10) n,count(*) n_all,avg(ag::double precision) filter(where rn<=10) gf,avg(hg::double precision) filter(where rn<=10) gc,avg(ag::double precision) gf_all,avg(hg::double precision) gc_all,max(kickoff) latest from (select z.*,row_number() over(order by kickoff desc,fixture_id desc) rn from hist z where z.away_id=t.away_id and z.fixture_id<>t.fixture_id and z.kickoff<t.kickoff-interval '30 hours') q) a where h.n=10 and a.n=10
), pairs as materialized (
 select e.*,public.betags_v26_bivariate_markets(sqrt(home_gf*away_gc),sqrt(away_gf*home_gc),0) recent,public.betags_v26_bivariate_markets(sqrt(all_hgf*all_agc),sqrt(all_agf*all_hgc),0) full_geo,
 array[(hg>ag)::int,(hg=ag)::int,(hg<ag)::int,(hg+ag>=3)::int,(hg+ag<3)::int,(hg>0 and ag>0)::int,(hg=0 or ag=0)::int] y
 from eligible e
), predictions as materialized (
 select fixture_id,kickoff,latest_input,y,home_all_n,away_all_n,v.model,array(select x::double precision from jsonb_array_elements_text(v.p) with ordinality q(x,i) order by i) p from pairs cross join lateral (values('GEO10',recent->'probabilidades'),('GEO_FULL',full_geo->'probabilidades')) v(model,p)
), checked as materialized (
 select *,coalesce(cardinality(p)=7 and not exists(select 1 from unnest(p) u(x) where x is null or not(x between 0 and 1)) and abs(p[1]+p[2]+p[3]-1)<1e-8 and abs(p[4]+p[5]-1)<1e-8 and abs(p[6]+p[7]-1)<1e-8 and latest_input<kickoff-interval '30 hours',false) ok from predictions
), good as materialized (
 select * from checked where fixture_id in(select fixture_id from checked group by fixture_id having count(*)=2 and bool_and(ok))
), scores as (
 select model,fixture_id,s.market,s.brier,s.ll from good cross join lateral(values
 ('1X2',power(p[1]-y[1],2)+power(p[2]-y[2],2)+power(p[3]-y[3],2),-ln(greatest(1e-12,p[case when y[1]=1 then 1 when y[2]=1 then 2 else 3 end]))),
 ('OU25',power(p[4]-y[4],2),-ln(greatest(1e-12,case when y[4]=1 then p[4] else p[5] end))),
 ('BTTS',power(p[6]-y[6],2),-ln(greatest(1e-12,case when y[6]=1 then p[6] else p[7] end)))
 ) s(market,brier,ll)
), metrics as(select model,market,count(*) n,avg(brier) brier,avg(ll) logloss from scores group by model,market),
 selections as(select model,i,count(*) n,avg(power(p[i]-y[i],2)) brier,avg(-ln(greatest(1e-12,case when y[i]=1 then p[i] else 1-p[i] end))) logloss,avg(p[i]) mean_p,avg(y[i]) actual from good cross join generate_series(1,7)i group by model,i)
select jsonb_build_object('estado',case when (select count(distinct fixture_id) from good)>=50 then 'EXPLORATORIO' else 'MUESTRA_INSUFICIENTE' end,'league_id',p_league,'history',(select count(*) from hist),'eligible',(select count(*) from eligible),'paired',(select count(distinct fixture_id) from good),'different_window',(select count(distinct fixture_id) from good where home_all_n>10 or away_all_n>10),'invalid',(select count(*) from checked where not ok),'metrics',coalesce((select jsonb_agg(to_jsonb(m) order by model,market) from metrics m),'[]'::jsonb),'selections',coalesce((select jsonb_agg(to_jsonb(s) order by model,i) from selections s),'[]'::jsonb),'mode','WALK_FORWARD_RETROSPECTIVO_30H','external_calls',0,'promoted',false);
$function$
