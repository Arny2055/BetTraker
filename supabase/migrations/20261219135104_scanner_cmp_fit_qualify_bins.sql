create or replace function scanner.fit_cmp(p_lid integer,p_season integer)
returns integer language plpgsql security invoker set search_path='' as $fn$
declare fit scanner.maher_fits%rowtype; ts timestamptz:=statement_timestamp();
 n int:=0;obs int:=0;targets float8;means float8[];counts int[];target_v float8;pred_v float8;
 lo float8:=0.65;hi float8:=1.5;mid float8;nu_fit float8;added int:=0;state text:='insufficient_maher';
begin
 select * into fit from scanner.maher_fits where lid=p_lid and season=p_season;
 if not found then return 0;end if;
 if fit.status='ready' then
   -- Group means in quarter-goal bins for fast, stable conditional moment fitting.
   -- 80 pseudo goal observations shrink dispersion toward the Poisson variance.
   with games as materialized (
    select g.hg,g.ag,p.home_lambda,p.away_lambda
    from public.sc_games g join public.sc_maher_predictions p
     on p.lid=g.lid and p.season=g.season and p.h=g.h and p.a=g.a and p.trained_at=fit.trained_at
    where g.lid=p_lid and g.season=p_season and g.status='FT' and g.kick<fit.trained_at
     and g.hg>=0 and g.ag>=0 and p.home_lambda>0 and p.away_lambda>0
   ),observations as (
    select v.goals,v.mu from games g cross join lateral(values(g.hg,g.home_lambda),(g.ag,g.away_lambda))v(goals,mu)
   ), bins as (
    select round(mu*4) bin,avg(mu)::float8 mu,count(*)::int n,sum((goals-mu)*(goals-mu))::float8 sse
    from observations group by round(mu*4)
   )
   select coalesce(sum(b.n),0)::int,array_agg(b.mu order by b.bin),array_agg(b.n order by b.bin),
     (sum(b.sse)+80*sum(b.mu*b.n)/nullif(sum(b.n),0))/(sum(b.n)+80)
   into obs,means,counts,target_v from bins b;
   n:=obs/2;state:='insufficient_samples';
   if n>=40 and target_v is not null then
     for step in 1..15 loop
       mid:=(lo+hi)/2;pred_v:=0;
       for i in 1..array_length(means,1) loop
          pred_v:=pred_v+counts[i]*scanner.cmp_variance(means[i],mid);
       end loop;
       if pred_v is null then exit;end if;
       if pred_v/obs>target_v then lo:=mid;else hi:=mid;end if;
     end loop;
     if pred_v is not null then nu_fit:=(lo+hi)/2;state:='ready';end if;
   end if;
 end if;
 delete from public.sc_cmp_predictions where lid=p_lid;
 if state='ready' then
   with predicted as materialized (
    select p.*,scanner.cmp_market_probs(p.home_lambda,p.away_lambda,nu_fit) cmp
    from public.sc_maher_predictions p where p.lid=p_lid and p.season=p_season and p.trained_at=fit.trained_at
   )
   insert into public.sc_cmp_predictions(lid,season,h,a,trained_at,source_maher_at,home_n,away_n,home_mean,away_mean,nu,probs)
   select p.lid,p.season,p.h,p.a,ts,p.trained_at,p.home_n,p.away_n,p.home_lambda,p.away_lambda,nu_fit,p.cmp
   from predicted p where p.cmp is not null;
   get diagnostics added=row_count;
   if added=0 then state:='insufficient_maher';end if;
 end if;
 insert into scanner.cmp_fits values(p_lid,p_season,fit.trained_at,ts,state,n,obs,nu_fit,target_v,added)
 on conflict(lid,season) do update set source_maher_at=excluded.source_maher_at,trained_at=excluded.trained_at,
 status=excluded.status,matches=excluded.matches,observations=excluded.observations,nu=excluded.nu,
 target_variance=excluded.target_variance,matchups=excluded.matchups;
 return added;
end $fn$;
