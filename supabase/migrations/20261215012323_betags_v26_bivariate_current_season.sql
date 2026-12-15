create function public.betags_v26_bivariate_markets(p_home double precision,p_away double precision,p_shared double precision) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare a double precision; b double precision; s double precision; u double precision; yes_btts double precision; r record;
begin
 if not(p_home between 0 and 100 and p_away between 0 and 100 and p_shared between 0 and least(p_home,p_away)) then return null; end if;
 a:=p_home-p_shared;b:=p_away-p_shared;s:=a+b;
 select * into r from public.betags_v1_poisson_markets(a,b);
 if not found then return null; end if;
 u:=least(1.0,greatest(0.0,exp(-(s+p_shared))*(1+s+s*s/2+p_shared)));
 yes_btts:=least(1.0,greatest(0.0,1-exp(-p_home)-exp(-p_away)+exp(-(p_home+p_away-p_shared))));
 return jsonb_build_object('probabilidades',jsonb_build_array(r.p_home,r.p_draw,r.p_away,1-u,u,yes_btts,1-yes_btts),'mass',r.retained_mass,'lambda_ind_home',a,'lambda_ind_away',b,'lambda_shared',p_shared);
end $$;
create function public.betags_v26_read_bivariate(p_fixture_id bigint,p_kickoff timestamptz) returns jsonb language plpgsql stable security definer set search_path='' set timezone='UTC' as $$
declare f public.betags_v1_fixtures%rowtype; t timestamptz:=statement_timestamp(); sf timestamptz; rec record; h double precision; a double precision; c double precision; outp jsonb;
begin
 if auth.uid() is null or not exists(select 1 from public.betags_v1_readers where user_id=auth.uid()) then raise exception 'No autorizado' using errcode='42501'; end if;
 select * into f from public.betags_v1_fixtures where fixture_id=p_fixture_id;
 if not found or f.kickoff is distinct from p_kickoff then return jsonb_build_object('estado','IDENTIDAD_NO_VERIFICADA','external_calls',0);end if;
 if f.status is distinct from 'NS' or f.kickoff<=t+interval '5 minutes' then return jsonb_build_object('estado','FUERA_CORTE_PREPARTIDO','external_calls',0);end if;
 if f.updated_at is null or f.updated_at not between t-interval '6 hours' and t then return jsonb_build_object('estado','CALENDARIO_NO_CONCILIADO','external_calls',0);end if;
 select s.source_fetched_at into sf from public.betags_v1_regular_seasons_admitted s join public.betags_v22a_leagues l on l.league_id=s.league_id and l.temporada_actual=s.season where s.league_id=f.league_id and s.season=f.season and s.apta and s.source_fetched_at<=t;
 if not found then return jsonb_build_object('estado','TEMPORADA_ACTUAL_NO_ADMITIDA','external_calls',0);end if;
 with hist as materialized (
 select z.fixture_id,z.home_id,z.away_id,z.hg::double precision hg,z.ag::double precision ag,z.kickoff
 from public.betags_v1_regular_history_admitted z where z.league_id=f.league_id and z.season=f.season and z.kickoff<=least(t,sf)-interval '3 hours' and z.fixture_id<>f.fixture_id and z.hg>=0 and z.ag>=0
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
end $$;
revoke all on function public.betags_v26_bivariate_markets(double precision,double precision,double precision),public.betags_v26_read_bivariate(bigint,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.betags_v26_read_bivariate(bigint,timestamptz) to authenticated;