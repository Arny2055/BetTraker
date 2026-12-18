
-- Dixon-Coles: use the existing fitted Maher scoring rates, then estimate the
-- low-score dependence parameter on the current season by penalized likelihood.
-- No new provider queries. Store a separate immutable-at-refresh prediction cache.
create table if not exists scanner.dixon_fits (
 lid integer not null, season integer not null, source_maher_at timestamptz not null,
 trained_at timestamptz not null, status text not null, matches integer not null,
 low_matches integer not null, low_weight float8 not null,
 rho float8, rho_min float8, rho_max float8, matchups integer not null,
 primary key(lid,season)
);
alter table scanner.dixon_fits enable row level security;
revoke all on scanner.dixon_fits from public,anon,authenticated;
create table if not exists public.sc_dixon_predictions (
 lid integer not null, season integer not null, h integer not null, a integer not null,
 trained_at timestamptz not null, source_maher_at timestamptz not null,
 home_n integer not null check(home_n>=4), away_n integer not null check(away_n>=4),
 home_lambda float8 not null check(home_lambda>0 and home_lambda<=100),
 away_lambda float8 not null check(away_lambda>0 and away_lambda<=100),
 rho float8 not null check(rho between -0.25 and 0.25),
 probs jsonb not null, primary key(lid,season,h,a), check(h<>a)
);
alter table public.sc_dixon_predictions enable row level security;
revoke all on public.sc_dixon_predictions from public,anon,authenticated;
grant select on public.sc_dixon_predictions to anon,authenticated;
create policy sc_dixon_read on public.sc_dixon_predictions for select to anon,authenticated using(true);

-- Closed-form market corrections from the four tau terms. At fixed rates
-- Over/Under 2.5 is mathematically unchanged.
create or replace function scanner.dixon_probabilities(p jsonb,x float8,y float8,rho float8)
returns jsonb language plpgsql immutable strict security invoker set search_path='' as $$
declare delta float8;
begin
 if x<=0 or y<=0 or least(1-x*y*rho,1+x*rho,1+y*rho,1-rho)<=0 then return null;end if;
 delta:=-rho*x*y*exp(-x-y);
 return jsonb_build_object('1',(p->>'1')::float8-delta,'X',(p->>'X')::float8+2*delta,
  '2',(p->>'2')::float8-delta,'O',(p->>'O')::float8,'U',(p->>'U')::float8,
  'Y',(p->>'Y')::float8+delta,'N',(p->>'N')::float8-delta);
end $$;
revoke all on function scanner.dixon_probabilities(jsonb,float8,float8,float8) from public,anon,authenticated;

create or replace function scanner.fit_dixon(p_lid int,p_season int)
returns integer language plpgsql security invoker set search_path='' as $$
declare
 f scanner.maher_fits%rowtype; ts timestamptz:=statement_timestamp();
 n int:=0; low_n int:=0; low_w float8:=0; lo float8; hi float8; mid float8;
 rho float8; coeff float8[]; weights float8[]; score float8; max_lambda float8;
 max_product float8; added int:=0; state text:='insufficient_maher';
begin
 select * into f from scanner.maher_fits where lid=p_lid and season=p_season;
 if not found then return 0;end if;
 if f.status='ready' then
   select max(greatest(home_lambda,away_lambda)),max(home_lambda*away_lambda)
     into max_lambda,max_product from public.sc_maher_predictions
     where lid=p_lid and season=p_season and trained_at=f.trained_at;
   -- Keep every tau positive for every cached eligible matchup, with margin.
   lo:=greatest(-0.25,-0.95/nullif(max_lambda,0));
   hi:=least(0.25,0.95/nullif(max_product,0),0.95);
   with games as (
     select g.hg,g.ag,p.home_lambda,p.away_lambda,
       exp(-ln(2.0::float8)*extract(epoch from (f.trained_at-g.kick))/86400/60)::float8 w
     from public.sc_games g join public.sc_maher_predictions p
     on p.lid=g.lid and p.season=g.season and p.h=g.h and p.a=g.a and p.trained_at=f.trained_at
     where g.lid=p_lid and g.season=p_season and g.status='FT' and g.kick<f.trained_at
       and g.hg>=0 and g.ag>=0
   ), observations as (
     select case when hg=0 and ag=0 then -home_lambda*away_lambda
       when hg=0 and ag=1 then home_lambda when hg=1 and ag=0 then away_lambda
       when hg=1 and ag=1 then -1::float8 else null end k,w from games
   )
   select count(*)::int,count(k)::int,coalesce(sum(w) filter(where k is not null),0),
     array_agg(k) filter(where k is not null),array_agg(w) filter(where k is not null)
   into n,low_n,low_w,coeff,weights from observations;
   state:='insufficient_low_score_samples';
   if n>=40 and low_n>=12 and low_w>=8 and max_lambda>0 and max_product>0 then
     -- Penalized 1D log likelihood: sum(w*log(1+k*rho))-rho^2/(2*.1^2).
     -- Its derivative is monotone decreasing, so bisection is stable.
     -- Recency half-life is 60 days; sigma=.10 shrinks weak estimates to zero.
     for step in 1..50 loop
       mid:=(lo+hi)/2;
       score:=-mid/0.01;
       for i in 1..low_n loop
         score:=score+weights[i]*coeff[i]/(1+coeff[i]*mid);
       end loop;
       if score>0 then lo:=mid;else hi:=mid;end if;
       exit when hi-lo<0.00000001;
     end loop;
     rho:=(lo+hi)/2;
     state:='ready';
   end if;
 end if;
 -- Replace only this model's cache, preserving the previous three models.
 delete from public.sc_dixon_predictions where lid=p_lid;
 if state='ready' then
   insert into public.sc_dixon_predictions(lid,season,h,a,trained_at,source_maher_at,home_n,away_n,home_lambda,away_lambda,rho,probs)
   select p.lid,p.season,p.h,p.a,ts,p.trained_at,p.home_n,p.away_n,p.home_lambda,p.away_lambda,rho,
     scanner.dixon_probabilities(p.probs,p.home_lambda,p.away_lambda,rho)
   from public.sc_maher_predictions p where p.lid=p_lid and p.season=p_season and p.trained_at=f.trained_at;
   get diagnostics added=row_count;
   if added=0 then state:='insufficient_maher';end if;
 end if;
 insert into scanner.dixon_fits(lid,season,source_maher_at,trained_at,status,matches,low_matches,low_weight,rho,rho_min,rho_max,matchups)
 values(p_lid,p_season,f.trained_at,ts,state,n,low_n,low_w,rho,
  greatest(-0.25,-0.95/nullif(max_lambda,0)),least(0.25,0.95/nullif(max_product,0),0.95),added)
 on conflict(lid,season) do update set source_maher_at=excluded.source_maher_at,trained_at=excluded.trained_at,
 status=excluded.status,matches=excluded.matches,low_matches=excluded.low_matches,low_weight=excluded.low_weight,
 rho=excluded.rho,rho_min=excluded.rho_min,rho_max=excluded.rho_max,matchups=excluded.matchups;
 return added;
end $$;
revoke all on function scanner.fit_dixon(int,int) from public,anon,authenticated;

create or replace function scanner.refresh_dixon(p_limit int default 10)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare r record; done int:=0; pairs int:=0;
begin
 -- Separate writer lock; a shared Maher lock ensures fitted inputs do not change mid-train.
 if not pg_try_advisory_xact_lock(728194) then return jsonb_build_object('busy',true);end if;
 if not pg_try_advisory_xact_lock_shared(728193) then return jsonb_build_object('maher_busy',true);end if;
 for r in select l.id,l.season from public.sc_leagues l
 join scanner.maher_fits m on m.lid=l.id and m.season=l.season
 left join scanner.dixon_fits d on d.lid=l.id and d.season=l.season
 where l.active and (d.source_maher_at is null or d.source_maher_at<m.trained_at)
 order by l.rank limit least(greatest(coalesce(p_limit,10),1),20)
 loop
   pairs:=pairs+scanner.fit_dixon(r.id,r.season);done:=done+1;
 end loop;
 return jsonb_build_object('leagues',done,'matchups',pairs);
end $$;
revoke all on function scanner.refresh_dixon(int) from public,anon,authenticated;
