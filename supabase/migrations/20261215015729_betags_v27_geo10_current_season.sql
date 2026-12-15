create function public.betags_v27_geo10_inputs(p_league bigint,p_season integer,p_home bigint,p_away bigint,p_fixture bigint,p_cutoff timestamptz,p_snapshot timestamptz) returns table(home_n bigint,away_n bigint,home_all_n bigint,away_all_n bigint,home_gf double precision,home_gc double precision,away_gf double precision,away_gc double precision,all_hgf double precision,all_hgc double precision,all_agf double precision,all_agc double precision,latest_input timestamptz) language sql stable set search_path='' as $$
with hist as materialized (
 select z.fixture_id,z.home_id,z.away_id,z.hg::double precision hg,z.ag::double precision ag,z.kickoff
 from public.betags_v22b_history z
 where z.league_id=p_league and z.season=p_season and z.source_fetched_at=p_snapshot and z.kickoff<p_cutoff and z.fixture_id<>p_fixture and z.hg>=0 and z.ag>=0
 and not exists(select 1 from public.betags_v1_archive_conflicts x where x.fixture_id=z.fixture_id)
 and (z.home_id=p_home or z.away_id=p_away)
), h as (select *,row_number() over(order by kickoff desc,fixture_id desc) rn from hist where home_id=p_home),
 a as (select *,row_number() over(order by kickoff desc,fixture_id desc) rn from hist where away_id=p_away),
 hs as (select count(*) filter(where rn<=10) n,count(*) n_all,avg(hg) filter(where rn<=10) gf,avg(ag) filter(where rn<=10) gc,avg(hg) gf_all,avg(ag) gc_all,max(kickoff) latest from h),
 as_ as (select count(*) filter(where rn<=10) n,count(*) n_all,avg(ag) filter(where rn<=10) gf,avg(hg) filter(where rn<=10) gc,avg(ag) gf_all,avg(hg) gc_all,max(kickoff) latest from a)
select hs.n,as_.n,hs.n_all,as_.n_all,hs.gf,hs.gc,as_.gf,as_.gc,hs.gf_all,hs.gc_all,as_.gf_all,as_.gc_all,greatest(hs.latest,as_.latest) from hs cross join as_;
$$;
create function public.betags_v27_read_geo10(p_fixture_id bigint,p_kickoff timestamptz) returns jsonb language plpgsql stable security definer set search_path='' set timezone='UTC' as $$
declare f public.betags_v1_fixtures%rowtype;t timestamptz:=statement_timestamp();sf timestamptz; rec record; lh double precision;la double precision;j jsonb;
begin
 if auth.uid() is null or not exists(select 1 from public.betags_v1_readers where user_id=auth.uid()) then raise exception 'No autorizado' using errcode='42501';end if;
 select * into f from public.betags_v1_fixtures where fixture_id=p_fixture_id;
 if not found or f.kickoff is distinct from p_kickoff then return jsonb_build_object('estado','IDENTIDAD_NO_VERIFICADA','external_calls',0);end if;
 if f.status is distinct from 'NS' or f.kickoff<=t+interval '5 minutes' then return jsonb_build_object('estado','FUERA_CORTE_PREPARTIDO','external_calls',0);end if;
 if f.updated_at is null or f.updated_at not between t-interval '6 hours' and t then return jsonb_build_object('estado','CALENDARIO_NO_CONCILIADO','external_calls',0);end if;
 select s.source_fetched_at into sf from public.betags_v22b_manifest s join public.betags_v22a_leagues l on l.league_id=s.league_id and l.temporada_actual=s.season where s.league_id=f.league_id and s.season=f.season and s.apta_datos_actuales and s.source_fetched_at<=t;
 if not found then return jsonb_build_object('estado','TEMPORADA_ACTUAL_NO_ADMITIDA_O_DESACTUALIZADA','external_calls',0);end if;
 if not exists(select 1 from public.betags_v22b_rows_current v where v.fixture_id=f.fixture_id and v.league_id=f.league_id and v.season=f.season and v.kickoff=f.kickoff and v.home_id=f.home_id and v.away_id=f.away_id and v.disposition='NS_VALIDO' and v.source_fetched_at=sf) then return jsonb_build_object('estado','IDENTIDAD_TEMPORADA_NO_CONCILIADA','external_calls',0);end if;
 select * into rec from public.betags_v27_geo10_inputs(f.league_id,f.season,f.home_id,f.away_id,f.fixture_id,least(t,sf)-interval '3 hours',sf);
 if rec.home_n<>10 or rec.away_n<>10 then return jsonb_build_object('estado','MUESTRA_INSUFICIENTE','home_pj',rec.home_n,'away_pj',rec.away_n,'external_calls',0);end if;
 lh:=sqrt(rec.home_gf*rec.away_gc);la:=sqrt(rec.away_gf*rec.home_gc);
 j:=public.betags_v26_bivariate_markets(lh,la,0);
 if j is null then return jsonb_build_object('estado','PARAMETROS_INVALIDOS','external_calls',0);end if;
 return j||jsonb_build_object('estado','PREVIA_EXPERIMENTAL','modelo','GEO10_GF_GC_V1','fixture_id',f.fixture_id,'kickoff',f.kickoff,'season',f.season,'evaluado_en',t,'source_fetched_at',sf,'latest_input_kickoff',rec.latest_input,'lambda_home',lh,'lambda_away',la,'home_pj',rec.home_n,'away_pj',rec.away_n,'home_gf',rec.home_gf,'home_gc',rec.home_gc,'away_gf',rec.away_gf,'away_gc',rec.away_gc,'home_all_pj',rec.home_all_n,'away_all_pj',rec.away_all_n,'geo_full',public.betags_v26_bivariate_markets(sqrt(rec.all_hgf*rec.all_agc),sqrt(rec.all_agf*rec.all_hgc),0),'external_calls',0,'registered',false);
end $$;
create function public.betags_v27_backtest_geo10(p_league bigint) returns jsonb language sql stable set search_path='' set statement_timeout='45s' as $$
with hist as materialized (
 select z.* from public.betags_v22b_history z join public.betags_v22a_leagues l on l.league_id=z.league_id and l.temporada_actual=z.season where z.league_id=p_league and z.source_fetched_at<=statement_timestamp() and z.kickoff<z.source_fetched_at-interval '3 hours' and z.hg>=0 and z.ag>=0 and not exists(select 1 from public.betags_v1_archive_conflicts x where x.fixture_id=z.fixture_id)
), eligible as materialized (
 select t.*,h.* from hist t cross join lateral public.betags_v27_geo10_inputs(t.league_id,t.season,t.home_id,t.away_id,t.fixture_id,t.kickoff-interval '30 hours',t.source_fetched_at) h where h.home_n=10 and h.away_n=10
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
$$;
revoke all on function public.betags_v27_geo10_inputs(bigint,integer,bigint,bigint,bigint,timestamptz,timestamptz),public.betags_v27_read_geo10(bigint,timestamptz),public.betags_v27_backtest_geo10(bigint) from public,anon,authenticated,service_role;
grant execute on function public.betags_v27_read_geo10(bigint,timestamptz) to authenticated;
create table public.betags_v27_geo10_runs(league_id bigint not null,season integer not null,source_hash text not null,evaluated_at timestamptz not null default clock_timestamp(),result jsonb not null,primary key(league_id,season,source_hash),check(jsonb_typeof(result)='object'));
alter table public.betags_v27_geo10_runs enable row level security;
revoke all on public.betags_v27_geo10_runs from public,anon,authenticated,service_role;
create function public.betags_v27_read_geo10_coverage() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not exists(select 1 from public.betags_v1_readers where user_id=auth.uid()) then raise exception 'No autorizado' using errcode='42501';end if;
 return jsonb_build_object('estado','OK','external_calls',0,'ligas',coalesce((select jsonb_agg(jsonb_build_object('league_id',l.league_id,'nombre',l.nombre,'season',l.temporada_actual,'coverage',case when m.apta_datos_actuales and m.source_fetched_at<=statement_timestamp() then 'DATOS_ACTUALES_APTOS' when m.apta_backtest then 'SOLO_BACKTEST' else 'HISTORICO_NO_ADMITIDO' end,'history',coalesce(m.ft,0),'backtest',r.result,'evaluated_at',r.evaluated_at,'matches_current_capture',r.source_hash=m.source_hash) order by l.nombre) from public.betags_v22a_leagues l left join public.betags_v22b_manifest m on m.league_id=l.league_id and m.season=l.temporada_actual left join lateral(select b.* from public.betags_v27_geo10_runs b where b.league_id=l.league_id and b.season=l.temporada_actual order by b.evaluated_at desc limit 1)r on true),'[]'::jsonb));
end $$;
revoke all on function public.betags_v27_read_geo10_coverage() from public,anon,authenticated,service_role;
grant execute on function public.betags_v27_read_geo10_coverage() to authenticated;