
-- Maher: separate home/away attack and defence, regularized Poisson fitted
-- on finalized 90-minute results of the active season. No football API calls.
create table if not exists scanner.maher_fits (
  lid integer not null, season integer not null, source_loaded timestamptz not null,
  trained_at timestamptz not null, matches integer not null, iterations integer not null,
  converged boolean not null, status text not null, mu_home float8, mu_away float8,
  parameters jsonb not null default '[]', primary key(lid,season)
);
alter table scanner.maher_fits enable row level security;
revoke all on scanner.maher_fits from public,anon,authenticated;
create table if not exists public.sc_maher_predictions (
  lid integer not null, season integer not null, h integer not null, a integer not null,
  trained_at timestamptz not null, home_n integer not null check(home_n>=4), away_n integer not null check(away_n>=4),
  home_lambda float8 not null check(home_lambda>0 and home_lambda<=100),
  away_lambda float8 not null check(away_lambda>0 and away_lambda<=100),
  probs jsonb not null, primary key(lid,season,h,a), check(h<>a)
);
alter table public.sc_maher_predictions enable row level security;
revoke all on public.sc_maher_predictions from public,anon,authenticated;
grant select on public.sc_maher_predictions to anon,authenticated;
create policy sc_maher_read on public.sc_maher_predictions for select to anon,authenticated using (true);

create or replace function scanner.fit_maher(p_lid integer,p_season integer,p_loaded timestamptz)
returns integer language plpgsql security invoker set search_path='' as $$
declare
  teams integer[]; hi integer[]; ai integer[]; hg float8[]; ag float8[];
  n integer; m integer; k integer; i integer; j integer; t integer; iter integer:=0;
  nh integer[]; na integer[]; sh float8[]; sa float8[]; ch float8[]; ca float8[];
  ah float8[]; aa float8[]; dh float8[]; da float8[];
  den1 float8[]; den2 float8[]; prev float8; dif float8; conv boolean:=false;
  mh float8; ma float8; prior float8:=3; fitted_at timestamptz:=statement_timestamp(); inserted integer:=0;
begin
  -- Keep old cache on errors; the delete and insert are transactional.
  select array_agg(team order by team) into teams
  from (select h as team from public.sc_games g where g.lid=p_lid and g.season=p_season and g.status='FT' and g.kick<fitted_at and g.hg>=0 and g.ag>=0
        union select a from public.sc_games g where g.lid=p_lid and g.season=p_season and g.status='FT' and g.kick<fitted_at and g.hg>=0 and g.ag>=0) s;
  n:=coalesce(cardinality(teams),0);
  select array_agg(array_position(teams,h) order by id),array_agg(array_position(teams,a) order by id),
    array_agg(g.hg::float8 order by id),array_agg(g.ag::float8 order by id),
    count(*)::integer,avg(g.hg)::float8,avg(g.ag)::float8
  into hi,ai,hg,ag,m,mh,ma from public.sc_games g
  where g.lid=p_lid and g.season=p_season and g.status='FT' and g.kick<fitted_at and g.hg>=0 and g.ag>=0 and g.h<>g.a;
  if n>=4 and m>=greatest(40,n*3) and mh>0 and ma>0 then
    nh:=array_fill(0,array[n]); na:=array_fill(0,array[n]);
    sh:=array_fill(0::float8,array[n]); sa:=sh; ch:=sh; ca:=sh;
    ah:=array_fill(1::float8,array[n]); aa:=ah; dh:=ah; da:=ah;
    for k in 1..m loop
      i:=hi[k]; j:=ai[k]; nh[i]:=nh[i]+1; na[j]:=na[j]+1;
      sh[i]:=sh[i]+hg[k]; sa[j]:=sa[j]+ag[k]; ch[i]:=ch[i]+ag[k]; ca[j]:=ca[j]+hg[k];
    end loop;
    -- Coordinate ascent on independent Poisson likelihood with Gamma priors
    -- centred at neutral strength 1 (mode=1, equivalent prior exposure 3).
    for iteration_no in 1..100 loop
      iter:=iteration_no;
      dif:=0; den1:=array_fill(0::float8,array[n]); den2:=den1;
      for k in 1..m loop
        i:=hi[k];j:=ai[k]; den1[i]:=den1[i]+da[j]; den2[j]:=den2[j]+dh[i];
      end loop;
      for t in 1..n loop
        prev:=ah[t];ah[t]:=(sh[t]+prior*mh)/(mh*(den1[t]+prior)); dif:=greatest(dif,abs(ln(ah[t]/prev)));
        prev:=aa[t];aa[t]:=(sa[t]+prior*ma)/(ma*(den2[t]+prior)); dif:=greatest(dif,abs(ln(aa[t]/prev)));
      end loop;
      den1:=array_fill(0::float8,array[n]);den2:=den1;
      for k in 1..m loop
        i:=hi[k];j:=ai[k];den1[i]:=den1[i]+aa[j];den2[j]:=den2[j]+ah[i];
      end loop;
      for t in 1..n loop
        prev:=dh[t];dh[t]:=(ch[t]+prior*ma)/(ma*(den1[t]+prior)); dif:=greatest(dif,abs(ln(dh[t]/prev)));
        prev:=da[t];da[t]:=(ca[t]+prior*mh)/(mh*(den2[t]+prior)); dif:=greatest(dif,abs(ln(da[t]/prev)));
      end loop;
      if dif<0.00001 then conv:=true; exit; end if;
    end loop;
  end if;
  -- No fallback to a different model labelled Maher: insufficient or nonconvergent fit is unavailable.
  delete from public.sc_maher_predictions p where p.lid=p_lid;
  if conv then
    insert into public.sc_maher_predictions(lid,season,h,a,trained_at,home_n,away_n,home_lambda,away_lambda,probs)
    select p_lid,p_season,teams[u.i],teams[v.j],fitted_at,nh[u.i],na[v.j],z.x,z.y,public.sc_poisson(z.x,z.y)
    from generate_series(1,n) u(i) cross join generate_series(1,n) v(j)
    cross join lateral(select mh*ah[u.i]*da[v.j] x,ma*aa[v.j]*dh[u.i] y) z
    where u.i<>v.j and nh[u.i]>=4 and na[v.j]>=4 and z.x>0 and z.y>0 and z.x<=100 and z.y<=100;
    get diagnostics inserted=row_count;
  end if;
  insert into scanner.maher_fits(lid,season,source_loaded,trained_at,matches,iterations,converged,status,mu_home,mu_away,parameters)
  values(p_lid,p_season,p_loaded,fitted_at,m,case when conv then iter when n>=4 and m>=greatest(40,n*3) and mh>0 and ma>0 then 100 else 0 end,conv,
   case when conv and inserted>0 then 'ready' when conv then 'insufficient_team_samples' when n<4 or m<greatest(40,n*3) or coalesce(mh,0)<=0 or coalesce(ma,0)<=0 then 'insufficient_league_samples' else 'not_converged' end,mh,ma,
   case when conv then (select jsonb_agg(jsonb_build_object('team',teams[s.i],'home_n',nh[s.i],'away_n',na[s.i],
       'attack_home',ah[s.i],'attack_away',aa[s.i],'weakness_home',dh[s.i],'weakness_away',da[s.i]) order by s.i) from generate_series(1,n) s(i)) else '[]'::jsonb end)
  on conflict(lid,season) do update set source_loaded=excluded.source_loaded,trained_at=excluded.trained_at,
   matches=excluded.matches,iterations=excluded.iterations,converged=excluded.converged,status=excluded.status,
   mu_home=excluded.mu_home,mu_away=excluded.mu_away,parameters=excluded.parameters;
  return inserted;
end $$;
revoke all on function scanner.fit_maher(integer,integer,timestamptz) from public,anon,authenticated;

create or replace function scanner.refresh_maher(p_limit integer default 5)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare r record; done integer:=0; pairs integer:=0;
begin
  if not pg_try_advisory_xact_lock(728193) then return jsonb_build_object('busy',true); end if;
  for r in select l.id,l.season,l.loaded from public.sc_leagues l
    left join scanner.maher_fits f on f.lid=l.id and f.season=l.season
    where l.active and l.loaded is not null and (f.source_loaded is null or f.source_loaded<l.loaded)
    order by l.rank limit least(greatest(coalesce(p_limit,5),1),20)
  loop
    pairs:=pairs+scanner.fit_maher(r.id,r.season,r.loaded); done:=done+1;
  end loop;
  return jsonb_build_object('leagues',done,'matchups',pairs);
end $$;
revoke all on function scanner.refresh_maher(integer) from public,anon,authenticated;
