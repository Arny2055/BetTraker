create or replace view public.sc_model_results with (security_invoker=true) as
select g.id,g.lid,g.season,g.kick,g.status,g.h,g.a,g.hg,g.ag
from public.sc_games g
where g.status='FT' and g.id>0 and g.lid>0 and g.season is not null and g.h>0 and g.a>0 and g.h<>g.a
and g.hg>=0 and g.ag>=0 and g.kick<=now()-interval '90 minutes'
and not exists(select 1 from public.sc_games d where d.id<>g.id and d.lid=g.lid and d.season=g.season and d.h=g.h and d.a=g.a and d.kick=g.kick and d.status='FT');
revoke all on public.sc_model_results from public,anon,authenticated;
grant select on public.sc_model_results to anon,authenticated,service_role;
create or replace view scanner.training_games with (security_invoker=true) as
select g.*,r.known_at result_known_at from public.sc_model_results g left join scanner.bt_results r on r.fid=g.id
where r.fid is null or ((r.kick,r.hg,r.ag) is not distinct from (g.kick,g.hg,g.ag) and r.known_at>=g.kick and r.known_at<=now());
revoke all on scanner.training_games from public,anon,authenticated,service_role;
create or replace function scanner.training_game_key(p_id int,p_h int,p_a int,p_kick timestamptz,p_hg int,p_ag int) returns text
language sql immutable set search_path='' as $$
select p_id::text||':'||p_h::text||':'||p_a::text||':'||extract(epoch from p_kick)::text||':'||p_hg::text||':'||p_ag::text $$;
create or replace function scanner.training_signature_for(p_lid integer,p_season integer,p_cutoff timestamptz) returns text
language sql stable set search_path='' as $$
select 'ft90-v1:'||md5(coalesce(string_agg(scanner.training_game_key(g.id,g.h,g.a,g.kick,g.hg,g.ag),',' order by g.id),''))
from scanner.training_games g where lid=p_lid and season=p_season and g.kick<=p_cutoff-interval '90 minutes'
and (g.result_known_at is null or g.result_known_at<=p_cutoff) $$;
create or replace view scanner.training_summary with (security_invoker=true) as
select l.id lid,l.season,count(g.id)::integer matches,count(g.result_known_at)::integer timestamped,max(g.kick) last_match,
'ft90-v1:'||md5(coalesce(string_agg(scanner.training_game_key(g.id,g.h,g.a,g.kick,g.hg,g.ag),',' order by g.id),'')) signature
from public.sc_leagues l left join scanner.training_games g on g.lid=l.id and g.season=l.season where l.active group by l.id,l.season;
revoke all on scanner.training_summary from public,anon,authenticated,service_role;
revoke all on function scanner.training_game_key(integer,integer,integer,timestamptz,integer,integer) from public,anon,authenticated,service_role;
revoke all on function scanner.training_signature_for(integer,integer,timestamptz) from public,anon,authenticated,service_role;
alter table scanner.maher_fits add column if not exists source_signature text;
create or replace view public.sc_form with (security_invoker=true) as
select g.lid,g.season,v.side,v.team,count(*) n,avg(v.gf) gf,avg(v.gc) gc from public.sc_model_results g
cross join lateral (values ('H'::text,g.h,g.hg,g.ag),('A'::text,g.a,g.ag,g.hg)) v(side,team,gf,gc) group by g.lid,g.season,v.side,v.team;
create or replace function scanner.valid_market_probabilities(p jsonb) returns boolean
language plpgsql immutable set search_path='' as $$
declare k text; z numeric;
begin
 if jsonb_typeof(p) is distinct from 'object' then return false;end if;
 foreach k in array array['1','X','2','O','U','Y','N'] loop
  if jsonb_typeof(p->k) is distinct from 'number' then return false;end if;
  z:=(p->>k)::numeric;if z<0 or z>1 then return false;end if;
 end loop;
 return abs((p->>'1')::numeric+(p->>'X')::numeric+(p->>'2')::numeric-1)<=0.001
 and abs((p->>'O')::numeric+(p->>'U')::numeric-1)<=0.001 and abs((p->>'Y')::numeric+(p->>'N')::numeric-1)<=0.001;
end $$;
revoke all on function scanner.valid_market_probabilities(jsonb) from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION scanner.fit_maher(p_lid integer, p_season integer, p_loaded timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  teams integer[]; hi integer[]; ai integer[]; hg float8[]; ag float8[];
  n integer; m integer; k integer; i integer; j integer; t integer; iter integer:=0;
  nh integer[]; na integer[]; sh float8[]; sa float8[]; ch float8[]; ca float8[];
  ah float8[]; aa float8[]; dh float8[]; da float8[];
  den1 float8[]; den2 float8[]; prev float8; dif float8; conv boolean:=false;
  mh float8; ma float8; prior float8:=3; fitted_at timestamptz:=statement_timestamp(); inserted integer:=0; src_signature text;
begin
  -- Keep old cache on errors; the delete and insert are transactional.
  with games as materialized (
    select g.id,g.h,g.a,g.hg,g.ag,g.kick from scanner.training_games g
    where g.lid=p_lid and g.season=p_season and g.kick<=fitted_at-interval '90 minutes'
    and (g.result_known_at is null or g.result_known_at<=fitted_at)
  ), team_list as (select array_agg(team order by team) teams from (select h as team from games union select a from games) s)
  select t.teams,array_agg(array_position(t.teams,g.h) order by g.id) filter(where g.id is not null),
    array_agg(array_position(t.teams,g.a) order by g.id) filter(where g.id is not null),
    array_agg(g.hg::float8 order by g.id) filter(where g.id is not null),array_agg(g.ag::float8 order by g.id) filter(where g.id is not null),
    count(g.id)::integer,avg(g.hg)::float8,avg(g.ag)::float8,
    'ft90-v1:'||md5(coalesce(string_agg(scanner.training_game_key(g.id,g.h,g.a,g.kick,g.hg,g.ag),',' order by g.id),''))
  into teams,hi,ai,hg,ag,m,mh,ma,src_signature from team_list t left join games g on true group by t.teams;
  n:=coalesce(cardinality(teams),0);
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
  insert into scanner.maher_fits(lid,season,source_loaded,trained_at,matches,iterations,converged,status,mu_home,mu_away,parameters,source_signature)
  values(p_lid,p_season,p_loaded,fitted_at,m,case when conv then iter when n>=4 and m>=greatest(40,n*3) and mh>0 and ma>0 then 100 else 0 end,conv,
   case when conv and inserted>0 then 'ready' when conv then 'insufficient_team_samples' when n<4 or m<greatest(40,n*3) or coalesce(mh,0)<=0 or coalesce(ma,0)<=0 then 'insufficient_league_samples' else 'not_converged' end,mh,ma,
   case when conv then (select jsonb_agg(jsonb_build_object('team',teams[s.i],'home_n',nh[s.i],'away_n',na[s.i],
       'attack_home',ah[s.i],'attack_away',aa[s.i],'weakness_home',dh[s.i],'weakness_away',da[s.i]) order by s.i) from generate_series(1,n) s(i)) else '[]'::jsonb end,src_signature)
  on conflict(lid,season) do update set source_loaded=excluded.source_loaded,trained_at=excluded.trained_at,
   matches=excluded.matches,iterations=excluded.iterations,converged=excluded.converged,status=excluded.status,
   mu_home=excluded.mu_home,mu_away=excluded.mu_away,parameters=excluded.parameters,source_signature=excluded.source_signature;
  return inserted;
end $function$;

CREATE OR REPLACE FUNCTION scanner.fit_cmp(p_lid integer, p_season integer)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare fit scanner.maher_fits%rowtype; ts timestamptz:=statement_timestamp();
 n int:=0;obs int:=0;targets float8;means float8[];counts int[];target_v float8;pred_v float8;
 lo float8:=0.65;hi float8:=1.5;mid float8;nu_fit float8;added int:=0;state text:='insufficient_maher';
begin
 select * into fit from scanner.maher_fits where lid=p_lid and season=p_season;
 if not found then return 0;end if;
 if fit.source_signature is null or fit.source_signature is distinct from scanner.training_signature_for(p_lid,p_season,fit.trained_at) then return 0;end if;
 if fit.status='ready' then
   -- Group means in quarter-goal bins for fast, stable conditional moment fitting.
   -- 80 pseudo goal observations shrink dispersion toward the Poisson variance.
   with games as materialized (
    select g.hg,g.ag,p.home_lambda,p.away_lambda,
      least(0.45,1.0/(p.home_n+3)+1.0/(p.away_n+3)+1.0/greatest(fit.matches,1))::float8 leverage
    from scanner.training_games g join public.sc_maher_predictions p
     on p.lid=g.lid and p.season=g.season and p.h=g.h and p.a=g.a and p.trained_at=fit.trained_at
    where g.lid=p_lid and g.season=p_season and g.kick<=fit.trained_at-interval '90 minutes' and (g.result_known_at is null or g.result_known_at<=fit.trained_at)
     and g.hg>=0 and g.ag>=0 and p.home_lambda>0 and p.away_lambda>0
   ),observations as (
    select v.goals,v.mu,g.leverage from games g cross join lateral(values(g.hg,g.home_lambda),(g.ag,g.away_lambda))v(goals,mu)
   ), bins as (
    select round(mu*4) bin,avg(mu)::float8 mu,count(*)::int n,sum((goals-mu)*(goals-mu)/(1-leverage))::float8 sse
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
 if fit.source_signature is distinct from scanner.training_signature_for(p_lid,p_season,fit.trained_at) then return 0;end if;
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
 insert into scanner.cmp_fits(lid,season,source_maher_at,trained_at,status,matches,observations,nu,target_variance,matchups,fit_revision) values(p_lid,p_season,fit.trained_at,ts,state,n,obs,nu_fit,target_v,added,2)
 on conflict(lid,season) do update set source_maher_at=excluded.source_maher_at,trained_at=excluded.trained_at,
 status=excluded.status,matches=excluded.matches,observations=excluded.observations,nu=excluded.nu,
 target_variance=excluded.target_variance,matchups=excluded.matchups,fit_revision=excluded.fit_revision;
 return added;
end $function$;

CREATE OR REPLACE FUNCTION scanner.fit_dixon(p_lid integer, p_season integer)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 f scanner.maher_fits%rowtype; ts timestamptz:=statement_timestamp();
 n int:=0; low_n int:=0; low_w float8:=0; lo float8; hi float8; mid float8;
 rho float8; coeff float8[]; weights float8[]; score float8; max_lambda float8;
 max_product float8; added int:=0; state text:='insufficient_maher';
begin
 select * into f from scanner.maher_fits where lid=p_lid and season=p_season;
 if not found then return 0;end if;
 if f.source_signature is null or f.source_signature is distinct from scanner.training_signature_for(p_lid,p_season,f.trained_at) then return 0;end if;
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
     from scanner.training_games g join public.sc_maher_predictions p
     on p.lid=g.lid and p.season=g.season and p.h=g.h and p.a=g.a and p.trained_at=f.trained_at
     where g.lid=p_lid and g.season=p_season and g.kick<=f.trained_at-interval '90 minutes' and (g.result_known_at is null or g.result_known_at<=f.trained_at)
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
 if f.source_signature is distinct from scanner.training_signature_for(p_lid,p_season,f.trained_at) then return 0;end if;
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
end $function$;

CREATE OR REPLACE FUNCTION scanner.refresh_maher(p_limit integer DEFAULT 5)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare r record; done integer:=0; pairs integer:=0;
begin
  if not pg_try_advisory_xact_lock(728193) then return jsonb_build_object('busy',true); end if;
  for r in select l.id,l.season,l.loaded from public.sc_leagues l
    join scanner.training_summary s on s.lid=l.id and s.season=l.season
    left join scanner.maher_fits f on f.lid=l.id and f.season=l.season
    where l.active and l.loaded is not null and (f.source_signature is distinct from s.signature or f.source_loaded is null or f.source_loaded<l.loaded)
    order by (f.matches is distinct from s.matches) desc, (f.source_signature is distinct from s.signature and f.source_signature is not null) desc,l.rank limit least(greatest(coalesce(p_limit,5),1),20)
  loop
    pairs:=pairs+scanner.fit_maher(r.id,r.season,r.loaded);
    perform scanner.fit_dixon(r.id,r.season);
    perform scanner.fit_cmp(r.id,r.season);
    done:=done+1;
  end loop;
  return jsonb_build_object('leagues',done,'matchups',pairs);
end $function$;

CREATE OR REPLACE FUNCTION scanner.frequency_capture_v2(target integer, cutoff timestamp with time zone)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
with fixture as (select * from public.sc_games where id=target and status='NS' and kick>cutoff),
past as materialized (
 select p.*,g.h as target_h,g.a as target_a from fixture g join scanner.training_games p on p.lid=g.lid and p.season=g.season
 where p.kick<=cutoff-interval '90 minutes' and (p.result_known_at is null or p.result_known_at<=cutoff) and p.id<>g.id
), expanded as (
 select p.id,p.kick,s.scope,s.flip,p.hg,p.ag,
 row_number() over(partition by s.scope order by p.kick desc,p.id desc) rn
 from past p cross join lateral (values
 ('league',false,true),
 ('home_venue',false,p.h=p.target_h),
 ('away_venue',false,p.a=p.target_a),
 ('home_all',p.a=p.target_h,p.h=p.target_h or p.a=p.target_h),
 ('away_all',p.h=p.target_a,p.h=p.target_a or p.a=p.target_a)
 ) s(scope,flip,eligible) where eligible
), periods as (
 select case when n=0 then scope else scope||'_'||n end scope,
 case when flip then ag else hg end h,case when flip then hg else ag end a
 from expanded cross join (values (0),(5),(10),(15)) t(n)
 where n=0 or (scope<>'league' and rn<=n)
), agg as (
 select scope,count(*) n,count(*) filter(where h>a) w,count(*) filter(where h=a) d,count(*) filter(where h<a) l,
 count(*) filter(where h+a>=3) o,count(*) filter(where h>0 and a>0) y
 from periods group by scope
)
select case when exists(select from fixture) then jsonb_build_object('version',2,'at',cutoff,'scopes',
 coalesce((select jsonb_object_agg(scope,jsonb_build_object('n',n,'counts',jsonb_build_object('1',w,'X',d,'2',l,'O',o,'U',n-o,'Y',y,'N',n-y))) from agg),'{}'::jsonb)) end
$function$;

CREATE OR REPLACE FUNCTION scanner.fixture_frequencies(target integer, cutoff timestamp with time zone)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
select jsonb_build_object('home_n',hh.n,'away_n',aa.n,
 'home_O',hh.o,'home_Y',hh.y,'away_O',aa.o,'away_Y',aa.y,
 'O',case when hh.n>=4 and aa.n>=4 then (hh.o+aa.o)/2 end,
 'U',case when hh.n>=4 and aa.n>=4 then 100-(hh.o+aa.o)/2 end,
 'Y',case when hh.n>=4 and aa.n>=4 then (hh.y+aa.y)/2 end,
 'N',case when hh.n>=4 and aa.n>=4 then 100-(hh.y+aa.y)/2 end)
from public.sc_games g
cross join lateral (
 select count(*) n,100*avg((p.hg+p.ag>=3)::int) o,100*avg((p.hg>0 and p.ag>0)::int) y
 from scanner.training_games p
 where p.lid=g.lid and p.season=g.season and p.h=g.h and p.status='FT' and p.hg is not null and p.ag is not null
 and p.kick<=least(g.kick,cutoff)-interval '90 minutes' and (p.result_known_at is null or p.result_known_at<=least(g.kick,cutoff)) and p.id<>g.id
) hh
cross join lateral (
 select count(*) n,100*avg((p.hg+p.ag>=3)::int) o,100*avg((p.hg>0 and p.ag>0)::int) y
 from scanner.training_games p
 where p.lid=g.lid and p.season=g.season and p.a=g.a and p.status='FT' and p.hg is not null and p.ag is not null
 and p.kick<=least(g.kick,cutoff)-interval '90 minutes' and (p.result_known_at is null or p.result_known_at<=least(g.kick,cutoff)) and p.id<>g.id
) aa where g.id=target and cutoff is not null
$function$;

CREATE OR REPLACE FUNCTION scanner.refresh_consensus()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare num int;
begin
 if not pg_try_advisory_xact_lock(728196) then return 0;end if;
 -- One complete pre-match snapshot per fixture, all five models at the same timestamp.
 with snapshots as materialized (
 select distinct on (g.id) g.id,g.lid,g.season,g.hg,g.ag,
 array[c.probabilities,c.model_snapshot#>'{force_poisson_v1,probabilities}',c.model_snapshot#>'{maher_poisson_v1,probabilities}',c.model_snapshot#>'{dixon_coles_poisson_v1,probabilities}',c.model_snapshot#>'{cmp_poisson_v1,probabilities}'] as ps
 from scanner.odds_checks c join scanner.training_games g on g.id=c.fid and g.kick=c.kickoff
 join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
 where g.status='FT' and g.hg>=0 and g.ag>=0 and g.kick<now() and c.finished<g.kick and c.error is null
 and (c.model_snapshot->>'at')::timestamptz<g.kick and (c.model_snapshot->>'season')::int=g.season
 and (c.model_snapshot->>'home')::int=g.h and (c.model_snapshot->>'away')::int=g.a
 and scanner.valid_market_probabilities(c.probabilities)
 and scanner.valid_market_probabilities(c.model_snapshot#>'{cmp_poisson_v1,probabilities}')
 and scanner.valid_market_probabilities(c.model_snapshot#>'{dixon_coles_poisson_v1,probabilities}')
 and scanner.valid_market_probabilities(c.model_snapshot#>'{maher_poisson_v1,probabilities}')
 and scanner.valid_market_probabilities(c.model_snapshot#>'{force_poisson_v1,probabilities}')
 order by g.id,c.finished desc,c.minutes_before
 ), scores as (
 select s.lid,s.season,s.id,f.family,m.i,
 -ln(greatest(0.000001,least(1,(m.p->>f.outcome)::float8))) loss
 from snapshots s cross join lateral unnest(s.ps) with ordinality m(p,i)
 cross join lateral(values ('1X2',case when hg>ag then '1' when hg=ag then 'X' else '2' end),
 ('OU',case when hg+ag>=3 then 'O' else 'U' end),('BTTS',case when hg>0 and ag>0 then 'Y' else 'N' end)) f(family,outcome)
 where m.p ?& array['1','X','2','O','U','Y','N']
 ), per_model as (
 select lid,season,family,i,count(*)::int n,avg(loss) loss from scores group by lid,season,family,i
 ), grouped as (
 select lid,season,family,min(n) n,array_agg(loss order by i) losses from per_model group by lid,season,family having count(*)=5 and min(n)=max(n)
 )
 insert into public.sc_consensus_weights(lid,season,trained_at,weights)
 select l.id,l.season,now(),jsonb_object_agg(f.family,scanner.consensus_fit(coalesce(g.n,0),g.losses))
 from public.sc_leagues l cross join (values('1X2'),('OU'),('BTTS')) f(family)
 left join grouped g on g.lid=l.id and g.season=l.season and g.family=f.family
 where l.active and l.season is not null group by l.id,l.season
 on conflict(lid,season) do update set weights=excluded.weights,trained_at=excluded.trained_at
 where sc_consensus_weights.weights is distinct from excluded.weights;
 get diagnostics num=row_count;return num;
end $function$;

CREATE OR REPLACE FUNCTION scanner.freeze_model()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
if new.kickoff>now() then
select b.probs,jsonb_build_object('engine','geo_poisson_v1','at',now(),'data_policy','ft90-v1','maher_source_signature',(select m.source_signature from scanner.maher_fits m where m.lid=b.lid and m.season=b.season),'home_lambda',b.x,'away_lambda',b.y,'home_n',b.hn,'away_n',b.an,'home',b.h,'away',b.a,'lid',b.lid,'season',b.season,'force_poisson_v1',jsonb_build_object('home_lambda',b.force_home,'away_lambda',b.force_away,'mu_home',b.mu_home,'mu_away',b.mu_away,'probabilities',b.force_probs),'maher_poisson_v1',jsonb_build_object('home_lambda',b.maher_home,'away_lambda',b.maher_away,'home_n',b.maher_home_n,'away_n',b.maher_away_n,'trained_at',b.maher_trained_at,'probabilities',b.maher_probs),'dixon_coles_poisson_v1',jsonb_build_object('home_lambda',b.dixon_home,'away_lambda',b.dixon_away,'home_n',b.dixon_home_n,'away_n',b.dixon_away_n,'rho',b.dixon_rho,'trained_at',b.dixon_trained_at,'source_maher_at',b.dixon_source_maher_at,'probabilities',b.dixon_probs),'cmp_poisson_v1',jsonb_build_object('home_mean',b.cmp_home,'away_mean',b.cmp_away,'home_n',b.cmp_home_n,'away_n',b.cmp_away_n,'nu',b.cmp_nu,'trained_at',b.cmp_trained_at,'source_maher_at',b.cmp_source_maher_at,'probabilities',b.cmp_probs),'consensus_v1',jsonb_build_object('probabilities',b.consensus_probs,'weights',b.consensus_weights,'trained_at',b.consensus_trained_at))
into new.probabilities,new.model_snapshot
from public.sc_board b where b.id=new.fid and b.status='NS' and b.kick=new.kickoff;
end if;
return new;
end$function$;
set local search_path=public,pg_catalog;
create or replace view public.sc_board with (security_invoker=true) as  WITH league_stats AS MATERIALIZED (
         SELECT sc_form.lid,
            sc_form.season,
            jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) FILTER (WHERE sc_form.side = 'H'::text) AS home_stats,
            jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) FILTER (WHERE sc_form.side = 'A'::text) AS away_stats,
            sum(sc_form.gf * sc_form.n::numeric) FILTER (WHERE sc_form.side = 'H'::text) / NULLIF(sum(sc_form.n) FILTER (WHERE sc_form.side = 'H'::text), 0::numeric) AS mu_home,
            sum(sc_form.gc * sc_form.n::numeric) FILTER (WHERE sc_form.side = 'H'::text) / NULLIF(sum(sc_form.n) FILTER (WHERE sc_form.side = 'H'::text), 0::numeric) AS mu_away
           FROM sc_form
          GROUP BY sc_form.lid, sc_form.season
        )
 SELECT g.id,
    g.lid,
    g.season,
    g.kick,
    g.status,
    g.h,
    g.a,
    g.home,
    g.away,
    g.hg,
    g.ag,
    hh.n AS hn,
    aa.n AS an,
    z.x,
    z.y,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.x, z.y)
            ELSE NULL::jsonb
        END AS probs,
    ( SELECT jsonb_object_agg(sc_prices.market, jsonb_build_array(sc_prices.price, sc_prices.book, sc_prices.seen)) AS jsonb_object_agg
           FROM sc_prices
          WHERE sc_prices.fid = g.id) AS prices,
    z.fx AS force_home,
    z.fy AS force_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.fx, z.fy)
            ELSE NULL::jsonb
        END AS force_probs,
    lg.mu_home,
    lg.mu_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.home_lambda
            ELSE NULL::double precision
        END AS maher_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.away_lambda
            ELSE NULL::double precision
        END AS maher_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN mp.probs
            ELSE NULL::jsonb
        END AS maher_probs,
    mp.home_n AS maher_home_n,
    mp.away_n AS maher_away_n,
    mp.trained_at AS maher_trained_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick THEN dp.home_lambda
            ELSE NULL::double precision
        END AS dixon_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick THEN dp.away_lambda
            ELSE NULL::double precision
        END AS dixon_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN dp.probs
            ELSE NULL::jsonb
        END AS dixon_probs,
    dp.home_n AS dixon_home_n,
    dp.away_n AS dixon_away_n,
    dp.rho AS dixon_rho,
    dp.trained_at AS dixon_trained_at,
    dp.source_maher_at AS dixon_source_maher_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND cp.trained_at < g.kick THEN cp.home_mean
            ELSE NULL::double precision
        END AS cmp_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND cp.trained_at < g.kick THEN cp.away_mean
            ELSE NULL::double precision
        END AS cmp_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND cp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN cp.probs
            ELSE NULL::jsonb
        END AS cmp_probs,
    cp.home_n AS cmp_home_n,
    cp.away_n AS cmp_away_n,
    cp.nu AS cmp_nu,
    cp.trained_at AS cmp_trained_at,
    cp.source_maher_at AS cmp_source_maher_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 AND dp.trained_at < g.kick AND cp.trained_at < g.kick AND mp.trained_at < g.kick AND cw.trained_at < g.kick AND dp.source_maher_at = mp.trained_at THEN sc_consensus_probs(sc_poisson(z.x, z.y), sc_poisson(z.fx, z.fy), mp.probs, dp.probs, cp.probs, cw.weights)
            ELSE NULL::jsonb
        END AS consensus_probs,
    cw.weights AS consensus_weights,
    cw.trained_at AS consensus_trained_at,
    g.elapsed,
    g.added
   FROM sc_games g
     JOIN sc_leagues l ON l.id = g.lid AND l.season = g.season AND l.active
     LEFT JOIN league_stats lg ON lg.lid = g.lid AND lg.season = g.season
     CROSS JOIN LATERAL ( SELECT ((lg.home_stats -> g.h::text) ->> 0)::bigint AS n,
            ((lg.home_stats -> g.h::text) ->> 1)::numeric AS gf,
            ((lg.home_stats -> g.h::text) ->> 2)::numeric AS gc) hh
     CROSS JOIN LATERAL ( SELECT ((lg.away_stats -> g.a::text) ->> 0)::bigint AS n,
            ((lg.away_stats -> g.a::text) ->> 1)::numeric AS gf,
            ((lg.away_stats -> g.a::text) ->> 2)::numeric AS gc) aa
     CROSS JOIN LATERAL ( SELECT sqrt(hh.gf * aa.gc)::double precision AS x,
            sqrt(aa.gf * hh.gc)::double precision AS y,
            (hh.gf * aa.gc / NULLIF(lg.mu_home, 0::numeric))::double precision AS fx,
            (aa.gf * hh.gc / NULLIF(lg.mu_away, 0::numeric))::double precision AS fy) z
     LEFT JOIN sc_maher_predictions mp ON mp.lid = g.lid AND mp.season = g.season AND mp.h = g.h AND mp.a = g.a
     LEFT JOIN sc_dixon_predictions dp ON dp.lid = g.lid AND dp.season = g.season AND dp.h = g.h AND dp.a = g.a AND dp.source_maher_at = mp.trained_at
     LEFT JOIN sc_cmp_predictions cp ON cp.lid = g.lid AND cp.season = g.season AND cp.h = g.h AND cp.a = g.a AND cp.source_maher_at = mp.trained_at
     LEFT JOIN sc_consensus_weights cw ON cw.lid = g.lid AND cw.season = g.season;

create or replace view scanner.model_data_health with (security_invoker=true) as
with raw as (
 select g.lid,g.season,count(*) filter(where status='FT') ft,
 count(*) filter(where status in('AET','PEN')) extra_or_penalties,
 count(*) filter(where status='FT' and (hg>=10 or ag>=10 or hg+ag>=12)) high_score_review,
 count(*) filter(where status in('NS','1H','HT','2H','LIVE','ET','BT','INT') and kick<=now()-interval '4 hours') pending_status_review
 from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.season=g.season and l.active group by g.lid,g.season
)
select s.lid,s.season,s.matches valid_matches,s.timestamped confirmed_timestamp_matches,s.last_match,
coalesce(r.ft,0)-s.matches excluded_ft,coalesce(r.extra_or_penalties,0) extra_or_penalties,
coalesce(r.high_score_review,0) high_score_review,coalesce(r.pending_status_review,0) pending_status_review,
m.matches maher_matches,m.trained_at maher_trained_at,m.status maher_status,
(m.source_signature=s.signature) data_current,d.status dixon_status,c.status cmp_status,
coalesce(d.source_maher_at=m.trained_at,false) dixon_current,coalesce(c.source_maher_at=m.trained_at,false) cmp_current
from scanner.training_summary s left join raw r on r.lid=s.lid and r.season=s.season left join scanner.maher_fits m on m.lid=s.lid and m.season=s.season
left join scanner.dixon_fits d on d.lid=s.lid and d.season=s.season left join scanner.cmp_fits c on c.lid=s.lid and c.season=s.season;
revoke all on scanner.model_data_health from public,anon,authenticated,service_role;
