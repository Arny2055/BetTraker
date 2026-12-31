-- #133: runs inside the existing isolated venue-window suite after its legacy assertions.
-- Production-like constraint and capability stub for this isolated fixture only.
alter table public.sc_bots add constraint sc_bots_model_check check(model in
 ('geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1','frequency_pure_v1','frequency_bayes_v1'));
create function public.sc_capacity() returns jsonb language sql as $$select jsonb_build_object('permissions','{}'::jsonb)$$;
-- Production-equivalent league summary: regression of window isolation for new model.
create function scanner.alert_league_profit(p_bot uuid,p_model text,p_lid integer,p_market text,p_fid integer)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object(
  'league',jsonb_build_object('n',count(*),'profit',round(sum(p.profit),2)),
  'market',jsonb_build_object('n',count(*) filter(where p.market=p_market),'profit',round(sum(p.profit) filter(where p.market=p_market),2)))
 from public.sc_picks p join public.sc_games g on g.id=p.fid and g.kick=p.entry_kick
 where p.bot=p_bot and p.rules->>'model'=p_model and g.lid=p_lid and p.fid<>p_fid
 and p.eval_state='eligible' and p.profit<>0 and p.created<=now()
 and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
$$;
\ir ../docs/proposals/table-poisson-bots.sql

do $$
declare
 u uuid:='00000000-0000-0000-0000-000000000001';
 other_u uuid:='00000000-0000-0000-0000-000000000002';
 b_ids uuid[]:=array[gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()];
 wins int[]:=array[0,5,10,15]; w int; j int; i int;
 k timestamptz:=now()+interval '6 hours'; seen_at timestamptz:=now()-interval '2 minutes';
 all_stats jsonb; s jsonb; p jsonb; pos jsonb; snap jsonb; bt jsonb; wanted float8[]:=array[0.8318958755496457,0.7049746820185745,0.7631336087339674,0.7849501823833465];
 wanted_x float8[]:=array[2.6666666666666665,2.299319727891157,2.4490740740740744,2.512110726643599];
 wanted_y float8[]:=array[0.5,0.8265306122448981,0.6805555555555557,0.6245674740484429];
 hist_key text; n_before int;
begin
 assert (public.sc_capacity()->>'table_poisson_ready')::boolean;
 assert not has_function_privilege('authenticated','scanner.table_poisson_stats(integer,integer,integer,timestamptz)','EXECUTE');
 assert not has_function_privilege('anon','scanner.table_poisson_prediction(jsonb,integer,integer,integer)','EXECUTE');
 insert into public.sc_leagues(id,season,active) values(777,2026,true);
 for i in 1..15 loop
  insert into public.sc_games(id,lid,season,kick,status,h,a,hg,ag) values
   (91000+i,777,2026,now()-make_interval(days=>i*2),'FT',1,2,2,1),
   (91100+i,777,2026,now()-make_interval(days=>i*2+1),'FT',2,1,1,3);
 end loop;
 -- The newest record is marked FT but its trusted confirmation is in the future; exclude it.
 insert into public.sc_games(id,lid,season,kick,status,h,a,hg,ag) values(91200,777,2026,now()-interval '3 hours','FT',1,2,30,30);
 insert into scanner.bt_results(fid,kick,hg,ag,known_at) values(91200,now()-interval '3 hours',30,30,now()+interval '2 hours');
 insert into public.sc_games(id,lid,season,kick,status,h,a) values (91201,777,2026,k,'NS',1,2),(91202,777,2026,k+interval '1 hour','NS',3,2);
 insert into public.sc_board(id,lid,season,h,a,home,away,kick,status,x,y,hn,an,probs) values
 (91201,777,2026,1,2,'T1','T2',k,'NS',1.5,1.0,15,15,public.sc_poisson(1.5,1.0)),
 (91202,777,2026,3,2,'T3','T2',k+interval '1 hour','NS',1,1,0,15,null);
 assert scanner.table_poisson_stats(777,2026,5,now()-interval '1 second') is null, 'historical recomputation permitted';
 all_stats:=scanner.table_poisson_all_stats(777,2026,array[0,5,10,15,5,7],now());
 assert (select count(*) from jsonb_object_keys(all_stats))=4;
 for j in 1..4 loop
  w:=wins[j];
  insert into public.sc_bots(id,owner,model,poisson_window,leagues,markets) values(b_ids[j],u,'table_poisson_v1',w,array[777],array['1','O']);
  s:=scanner.table_poisson_stats(777,2026,w,now());
  assert s=all_stats->w::text, 'batch stats not equal to individual window';
  assert (s#>>'{home,summary,gf}')::float8/(s#>>'{home,summary,gp}')::float8=1.5;
  assert (s#>>'{away,summary,gf}')::float8/(s#>>'{away,summary,gp}')::float8=2;
  p:=scanner.table_poisson_prediction(s,1,2,w);
  assert abs((p->>'home_lambda')::float8-wanted_x[j])<1e-10;
  assert abs((p->>'away_lambda')::float8-wanted_y[j])<1e-10;
  assert abs((p#>>'{probabilities,1}')::float8-wanted[j])<1e-10;
  assert abs((p#>>'{probabilities,1}')::float8+(p#>>'{probabilities,X}')::float8+(p#>>'{probabilities,2}')::float8-1)<1e-12;
  assert p#>'{extended_probabilities,O15}' is not null and p#>'{probabilities,O15}' is null;
  assert scanner.table_poisson_prediction(s,3,2,w)->'probabilities' is null;
  assert scanner.model_history_key('table_poisson_v1',w)=case when w=0 then 'table_poisson_v1' else 'table_poisson_v1:w'||w end;
 end loop;
 assert (scanner.table_poisson_markets(0,0)->>'X')::float8=1;
 assert scanner.table_poisson_markets(80,30) is null;
 insert into scanner.odds_checks(fid,kickoff,minutes_before,target,requested,finished,book_prices,quotes)
 values (91201,k,360,seen_at-interval '1 minute',seen_at-interval '30 seconds',seen_at,'{"BookA":{"1":2.2,"O":2.1}}','{"1":2.2,"O":2.1}');
 select model_snapshot into snap from scanner.odds_checks where fid=91201;
 assert snap#>'{table_poisson_v1,probabilities,1}' is not null;
 assert snap#>'{windows,w5,table_poisson_v1,probabilities,1}' is not null;
 assert snap#>'{windows,w10,table_poisson_v1,probabilities,1}' is not null;
 assert snap#>'{windows,w15,table_poisson_v1,probabilities,1}' is not null;
 insert into public.sc_prices(fid,market,price,book,seen) values(91201,'1',2.2,'BookA',seen_at),(91201,'O',2.1,'BookA',seen_at);
 perform set_config('test.uid',u::text,true);
 for j in 1..4 loop
  pos:=public.sc_bot_possibles(b_ids[j]);
  assert jsonb_array_length(pos->'rows')=2, 'possible count for window '||wins[j]||': '||pos::text;
  assert exists(select 1 from jsonb_array_elements(pos->'rows') v where v->>'market'='1' and abs((v->>'prob')::float8-wanted[j])<1e-10);
 end loop;
 perform set_config('test.uid',other_u::text,true);
 begin
  perform public.sc_bot_possibles(b_ids[1]);
  raise exception 'cross-account read allowed';
 exception when insufficient_privilege then null; end;
 perform set_config('test.uid',u::text,true);
 perform scanner.scan_poisson_windows();
 for j in 1..4 loop
  w:=wins[j]; hist_key:=scanner.model_history_key('table_poisson_v1',w);
  assert (select count(*) from scanner.market_history h where h.fid=91201 and h.model=hist_key)=2;
  assert (select count(*) from public.sc_picks where bot=b_ids[j] and fid=91201)=2;
  assert exists(select 1 from public.sc_picks where bot=b_ids[j] and fid=91201 and market='1'
    and abs(prob::float8-wanted[j])<1e-10 and rules->>'model'='table_poisson_v1' and (rules->>'poisson_window')::int=w);
  assert (select count(*) from scanner.alerts where bot=b_ids[j] and fid=91201 and model='table_poisson_v1')=2;
 end loop;
 assert not exists(select 1 from scanner.market_history where fid=91201 and model not like 'table_poisson_v1%'), 'unrelated model history for table-only league';
 select count(*) into n_before from public.sc_picks where bot=any(b_ids);
 perform scanner.scan_poisson_windows();
 assert n_before=(select count(*) from public.sc_picks where bot=any(b_ids));
 -- Historical synthetic observations only: separate window keys and reject incomplete/wrong counts.
 insert into public.sc_games(id,lid,season,kick,status,h,a,hg,ag) values(91203,777,2026,now()-interval '1 day','FT',1,2,2,1);
 for j in 1..4 loop
  w:=wins[j]; hist_key:=scanner.model_history_key('table_poisson_v1',w);
  insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,home_n,away_n)
  values (91203,777,now()-interval '1 day','1',2.0,'BookA',now()-interval '25 hours',0.6,2.0,3.0,3,now()-interval '25 hours',60,true,hist_key,case when w=0 then 4 else w end,case when w=0 then 4 else w end),
   (91203,777,now()-interval '1 day','O',2.0,'BookA',now()-interval '25 hours',0.6,2.0,2.0,2,now()-interval '25 hours',60,true,hist_key,case when w=0 then 3 else w-1 end,case when w=0 then 4 else w end);
  bt:=public.sc_backtest_prices(b_ids[j],current_date-3,current_date,null,0);
  assert (bt->>'total')::int=1, 'history mixed between models/windows or incomplete rows accepted';
 end loop;
 -- Telegram league profit must follow the window frozen in the actual signal, not current configuration.
 insert into public.sc_picks(bot,fid,market,entry_kick,price,book,prob,ev,seen,rules,profit)
 select b_ids[2],g.id,'1',g.kick,2.5,'BookA',0.6,50,g.kick-interval '1 hour',
   jsonb_build_object('model','table_poisson_v1','poisson_window',case g.id when 91001 then 5 when 91002 then 10 else 15 end),
   case g.id when 91001 then 1.5 when 91002 then -1 else 2 end
 from public.sc_games g where g.id in (91001,91002,91003);
 -- A subsequent change to the configured window cannot change the already-recorded signal's metrics.
 update public.sc_bots set poisson_window=15 where id=b_ids[2];
 assert (scanner.alert_league_profit(b_ids[2],'table_poisson_v1',777,'1',91201)#>>'{market,n}')::int=1;
 assert (scanner.alert_league_profit(b_ids[2],'table_poisson_v1',777,'1',91201)#>>'{market,profit}')::numeric=1.5;
 assert (scanner.alert_league_profit(b_ids[2],'table_poisson_v1',777,'X',91201)#>>'{league,n}')::int=0;
 -- Older models retain their prior behavior; no cross-model records are admitted.
 insert into public.sc_picks(bot,fid,market,entry_kick,price,book,prob,ev,seen,rules,profit)
 select b_ids[2],g.id,'O',g.kick,2.5,'BookA',0.6,50,g.kick-interval '1 hour',
   jsonb_build_object('model','geo_poisson_v1','poisson_window',case when g.id=91001 then 5 else 10 end),1
 from public.sc_games g where g.id in (91001,91002);
 assert (scanner.alert_league_profit(b_ids[2],'geo_poisson_v1',777,'O',91201)#>>'{market,n}')::int=2;
 -- Rollback guard requires no dependent configurations; synthetic teardown only. History remains.
 delete from scanner.alerts where bot=any(b_ids);
 delete from public.sc_picks where bot=any(b_ids);
 delete from public.sc_bots where id=any(b_ids);
end $$;
\ir ../docs/proposals/table-poisson-bots-rollback.sql
do $$begin
 assert not(public.sc_capacity()?'table_poisson_ready');
 assert strpos(pg_get_functiondef('scanner.alert_league_profit(uuid,text,integer,text,integer)'::regprocedure),'table_poisson_v1')=0;
 assert to_regprocedure('scanner.table_poisson_stats(integer,integer,integer,timestamptz)') is null;
 assert to_regprocedure('scanner.table_poisson_all_stats(integer,integer,integer[],timestamptz)') is null;
 assert exists(select 1 from scanner.market_history where model='table_poisson_v1:w5');
 assert scanner.model_history_key('geo_poisson_v1',5)='geo_poisson_v1:w5';
end$$;
