begin;
insert into auth.users(id) values ('00000000-0000-0000-0000-000000000018');
insert into public.sc_bots(owner,name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode)
select '00000000-0000-0000-0000-000000000018',m,array[39],array['1','X','2','O','U','Y','N'],0,100,1,100,-100,10000,m from unnest(array['min','max','both','all']) m;
insert into public.sc_games select -100,39,season,now()+interval '2 hours','NS',-11,-12,'A','B',null::int,null::int from sc_leagues where id=39;
insert into public.sc_games select -101,39,season,now()-interval '7 days','FT',-11,-12,'A','B',2,1 from sc_leagues where id=39;
insert into public.sc_prices select -100,m,p,'Test',now() from (values('1',1.5),('X',3),('2',4),('O',1.8),('U',2),('Y',1.7),('N',2.1))v(m,p);
select scanner.scan();select scanner.scan();
update public.sc_games set status='FT',hg=2,ag=1,kick=now()-interval '2 hours' where id=-100;
select scanner.scan();
select b.mode,count(*) n,sum(profit) result,round(max(prob) filter(where market='O'),5) over25 from public.sc_picks p join public.sc_bots b on p.bot=b.id where fid=-100 group by b.mode;
rollback;