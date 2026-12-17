begin;
insert into sc_games(id,lid,season,kick,status,h,a,home,away,hg,ag)
select -9020-i,39,2026,now()-interval '5 days','FT',-800,-801,'Local','Visitante',i,1 from generate_series(1,3)i;
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window)
select id,lid,kick,'O',v,'Casa',kick-make_interval(mins=>m),.6,1.5,v,2,kick-make_interval(mins=>m),m,m<=1440
from sc_games cross join (values(2880,2.5),(1440,2.10),(720,2.0),(360,2.2)) t(m,v)
where id in (-9021,-9022);
insert into scanner.odds_checks(fid,kickoff,minutes_before,target,requested,finished,quotes)
select id,kick,5,kick-interval '5 minutes',kick-interval '5 minutes',kick-interval '4 minutes','[{"market":"O","price":2}]'::jsonb from sc_games where id in(-9021,-9022);
set local role anon;
set local request.headers='{"x-betags-device":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"}';
insert into sc_bots(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,scan_mode,scan_hours,active)
select 'pruebaBT'||m,array[39],array['O'],55,70,1.5,3,5,80,f,m,hrs,false from (values('window24','all',array[]::int[]),('hours','max',array[12,6]),('continuous48','both',array[]::int[])) t(m,f,hrs);
update sc_bots set stake=100,stake_unit='MXN' where name like 'pruebaBT%';
select name,public.sc_backtest(id,current_date-7,current_date,0)-'rows' as report from sc_bots where name like 'pruebaBT%';
rollback;