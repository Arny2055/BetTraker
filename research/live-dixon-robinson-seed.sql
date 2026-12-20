with candidates as materialized (
select g.id,g.lid,g.kick,g.h,g.a,g.hg,g.ag,hh.n home_n,aa.n away_n,sqrt(hh.gf*aa.gc)::double precision lambda_h,sqrt(aa.gf*hh.gc)::double precision lambda_a
from public.sc_games g
join lateral (select count(*) n,avg(x.hg) gf,avg(x.ag) gc from public.sc_games x where x.lid=g.lid and x.season=g.season and x.h=g.h and x.status='FT' and x.kick<g.kick-interval '24 hours' and x.hg is not null and x.ag is not null) hh on hh.n>=4
join lateral (select count(*) n,avg(x.ag) gf,avg(x.hg) gc from public.sc_games x where x.lid=g.lid and x.season=g.season and x.a=g.a and x.status='FT' and x.kick<g.kick-interval '24 hours' and x.hg is not null and x.ag is not null) aa on aa.n>=4
where g.status='FT' and g.hg is not null and g.ag is not null and g.kick<now()-interval '4 hours' and g.lid in (39,140,135,78,61,40,94,88) and hh.gf*aa.gc>0 and aa.gf*hh.gc>0
), ranked as (select *,row_number() over(partition by lid order by md5(id::text||'dr-v1')) rn from candidates)
insert into scanner.live_research_games(fid,lid,kick,h,a,hg,ag,lambda_h,lambda_a,home_n,away_n)
select id,lid,kick,h,a,hg,ag,lambda_h,lambda_a,home_n,away_n from ranked where rn<=75 on conflict do nothing returning fid;
