-- COM-Poisson: mean-preserving current-season model, using Maher means.
-- Regularized conditional variance method of moments; not the full Bayesian CMP paper.
create table scanner.cmp_fits(
 lid integer not null, season integer not null, source_maher_at timestamptz not null,
 trained_at timestamptz not null,status text not null,matches integer not null,
 observations integer not null,nu float8,target_variance float8,matchups integer not null,
 primary key(lid,season),check(nu is null or nu between 0.65 and 1.5)
);
alter table scanner.cmp_fits enable row level security;
revoke all on scanner.cmp_fits from public,anon,authenticated;
create table public.sc_cmp_predictions(
 lid integer not null,season integer not null,h integer not null,a integer not null,
 trained_at timestamptz not null,source_maher_at timestamptz not null,
 home_n integer not null check(home_n>=4),away_n integer not null check(away_n>=4),
 home_mean float8 not null check(home_mean>0 and home_mean<=20),
 away_mean float8 not null check(away_mean>0 and away_mean<=20),
 nu float8 not null check(nu between 0.65 and 1.5),probs jsonb not null,
 primary key(lid,season,h,a),check(h<>a)
);
alter table public.sc_cmp_predictions enable row level security;
revoke all on public.sc_cmp_predictions from public,anon,authenticated;
grant select on public.sc_cmp_predictions to anon,authenticated;
create policy sc_cmp_read on public.sc_cmp_predictions for select to anon,authenticated using(true);

-- Find the CMP rate via Newton in log(lambda), using d E[X] / d log(lambda)=Var(X).
-- The recurrence avoids factorial overflow; stop only after a negligible tail.
create function scanner.cmp_distribution(mu float8,nu float8)
returns float8[] language plpgsql immutable strict security invoker set search_path='' as $fn$
declare eta float8; rate float8; w float8; z float8; m1 float8; m2 float8; m float8; v float8;
 weights float8[]; normalized float8[]; k int; converged_tail boolean;
begin
 if not (mu>0 and mu<=20 and nu between 0.65 and 1.5) then return null;end if;
 eta:=nu*ln(mu);
 for step in 1..30 loop
   rate:=exp(eta);w:=1;z:=1;m1:=0;m2:=0;weights:=array[1::float8];converged_tail:=false;
   for k in 1..160 loop
     w:=w*rate/power(k::float8,nu);
     weights:=array_append(weights,w); z:=z+w;m1:=m1+k*w;m2:=m2+k*k*w;
     if k>mu+8 and w<z*1e-15 and rate/power((k+1)::float8,nu)<0.8 then converged_tail:=true;exit;end if;
   end loop;
   if not converged_tail then return null;end if;
   m:=m1/z;v:=m2/z-m*m;
   if abs(m-mu)<1e-10 then
      select array_agg(t.w/z order by t.i) into normalized from unnest(weights) with ordinality t(w,i);
      return normalized;
   end if;
   if v<=0 then return null;end if;
   eta:=eta+greatest(-1.0,least(1.0,(mu-m)/v));
 end loop;
 return null;
end $fn$;
create function scanner.cmp_variance(mu float8,nu float8)
returns float8 language sql immutable strict security invoker set search_path='' as $fn$
 select sum((i-1-mu)*(i-1-mu)*p) from unnest(scanner.cmp_distribution(mu,nu)) with ordinality t(p,i)
$fn$;
create function scanner.cmp_market_probs(h float8,a float8,nu float8)
returns jsonb language plpgsql immutable strict security invoker set search_path='' as $fn$
declare hp float8[]:=scanner.cmp_distribution(h,nu);ap float8[]:=scanner.cmp_distribution(a,nu);
 win float8:=0;draw float8:=0;away float8;under25 float8;btts float8;cdf float8:=0;
begin
 if hp is null or ap is null then return null;end if;
 for i in 1..array_length(hp,1) loop
   win:=win+hp[i]*cdf;
   draw:=draw+hp[i]*coalesce(ap[i],0);
   cdf:=cdf+coalesce(ap[i],0);
 end loop;
 win:=greatest(0,least(1,win));draw:=greatest(0,least(1-win,draw));away:=1-win-draw;
 under25:=greatest(0,least(1,hp[1]*(ap[1]+ap[2]+ap[3])+hp[2]*(ap[1]+ap[2])+hp[3]*ap[1]));
 btts:=(1-hp[1])*(1-ap[1]);
 return jsonb_build_object('1',win,'X',draw,'2',away,'O',1-under25,'U',under25,'Y',btts,'N',1-btts);
end $fn$;
revoke all on function scanner.cmp_distribution(float8,float8),scanner.cmp_variance(float8,float8),scanner.cmp_market_probs(float8,float8,float8) from public,anon,authenticated;

create function scanner.fit_cmp(p_lid integer,p_season integer)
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
   select coalesce(sum(n),0)::int,array_agg(mu order by bin),array_agg(n order by bin),
     (sum(sse)+80*sum(mu*n)/nullif(sum(n),0))/(sum(n)+80)
   into obs,means,counts,target_v from bins;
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
revoke all on function scanner.fit_cmp(integer,integer) from public,anon,authenticated;
create function scanner.refresh_cmp(p_limit integer default 5)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare r record;done int:=0;pairs int:=0;
begin
 if not pg_try_advisory_xact_lock(728195) then return jsonb_build_object('busy',true);end if;
 if not pg_try_advisory_xact_lock_shared(728193) then return jsonb_build_object('maher_busy',true);end if;
 for r in select l.id,l.season from public.sc_leagues l join scanner.maher_fits m on m.lid=l.id and m.season=l.season
 left join scanner.cmp_fits c on c.lid=l.id and c.season=l.season
 where l.active and (c.source_maher_at is null or c.source_maher_at<m.trained_at)
 order by l.rank limit least(greatest(coalesce(p_limit,5),1),10)
 loop pairs:=pairs+scanner.fit_cmp(r.id,r.season);done:=done+1;end loop;
 return jsonb_build_object('leagues',done,'matchups',pairs);
end $fn$;
revoke all on function scanner.refresh_cmp(integer) from public,anon,authenticated;

-- Numerics regression: preserve mean, normalized mass, complementary markets and classical limiting case.
do $test$
declare p float8[];q jsonb;baseline jsonb;v float8;k text;
begin
 foreach v in array array[0.65,0.8,1.0,1.3,1.5]::float8[] loop
  p:=scanner.cmp_distribution(1.6,v);
  if p is null or abs((select sum(x) from unnest(p)x)-1)>1e-10 or abs((select sum(x*(i-1)) from unnest(p) with ordinality t(x,i))-1.6)>1e-8 then raise exception 'CMP invalid mass/mean';end if;
  q:=scanner.cmp_market_probs(1.6,1.1,v);
  if q is null or abs((q->>'1')::float8+(q->>'X')::float8+(q->>'2')::float8-1)>1e-10
   or abs((q->>'O')::float8+(q->>'U')::float8-1)>1e-10 or abs((q->>'Y')::float8+(q->>'N')::float8-1)>1e-10 then raise exception 'CMP invalid market mass';end if;
 end loop;
 q:=scanner.cmp_market_probs(1.6,1.1,1);
 -- Independent analytically evaluated Poisson benchmark; no dependence on legacy truncation.
 baseline:='{"1":0.48957353712886176,"X":0.2489109806414348,"2":0.2615154822297037,"O":0.5063755089265375,"U":0.4936244910734625,"Y":0.5324379110470142,"N":0.4675620889529858}'::jsonb;
 foreach k in array array['1','X','2','O','U','Y','N'] loop
  if abs((q->>k)::float8-(baseline->>k)::float8)>1e-8 then raise exception 'CMP nu=1 benchmark failed %',k;end if;
 end loop;
end $test$;
