do $test$
declare t timestamptz:='2026-12-20T04:30:00Z'; c jsonb; x jsonb; r jsonb; v jsonb; f jsonb;
begin
c:='{"fid":1,"lid":39,"season":2026,"h":10,"a":20,"hg":1,"ag":0,"minute":35,"status":"1H"}';
x:=jsonb_build_object('fixture',jsonb_build_object('id',1,'status',jsonb_build_object('elapsed',35,'long','First Half')),'league',jsonb_build_object('id',39,'season',2026),'teams',jsonb_build_object('home',jsonb_build_object('id',10,'goals',1),'away',jsonb_build_object('id',20,'goals',0)),'status','{"stopped":false,"blocked":false,"finished":false}'::jsonb,'update','2026-12-20T04:29:55+00:00','odds','[{"id":49,"name":"Over/Under (1st Half)","values":[{"value":"Over","handicap":"1.5","odd":"3.2","suspended":false,"main":true}]}]'::jsonb);
r:=scanner.live_paper_offer(x,c,t,t+interval '2 seconds');
if r is null or r->>'price'<>'3.2' or r->>'line'<>'1.5' then raise exception 'HT quote rejected: %',r;end if;
if scanner.live_paper_offer(jsonb_set(x,'{status,blocked}','true'),c,t,t+interval '2 seconds') is not null then raise exception 'blocked';end if;
if scanner.live_paper_offer(jsonb_set(x,'{odds,0,values,0,suspended}','true'),c,t,t+interval '2 seconds') is not null then raise exception 'suspended';end if;
if scanner.live_paper_offer(jsonb_set(x,'{update}','"2026-12-20T04:27:00+00:00"'),c,t,t+interval '2 seconds') is not null then raise exception 'stale';end if;
if scanner.live_paper_offer(jsonb_set(x,'{teams,home,goals}','2'),c,t,t+interval '2 seconds') is not null then raise exception 'wrong score';end if;
if scanner.live_paper_offer(jsonb_set(x,'{fixture,status,elapsed}','34'),c,t,t+interval '2 seconds') is not null then raise exception 'wrong minute';end if;
if scanner.live_paper_offer(jsonb_set(x,'{odds,0,values,0,handicap}','"2.5"'),c,t,t+interval '2 seconds') is not null then raise exception 'wrong line';end if;
if scanner.live_paper_offer(jsonb_set(x,'{odds,0,values,0,odd}','"NaN"'),c,t,t+interval '2 seconds') is not null then raise exception 'invalid price';end if;
c:=c||'{"minute":75,"status":"2H"}'::jsonb;x:=jsonb_set(jsonb_set(x,'{fixture,status}','{"elapsed":75,"long":"Second Half"}'),'{odds}','[{"id":25,"name":"Match Goals","values":[{"value":"Over 1.5","handicap":null,"odd":"2.1","suspended":false}]}]');
r:=scanner.live_paper_offer(x,c,t,t+interval '2 seconds');
if r is null or r->>'price'<>'2.1' then raise exception 'FT quote rejected: %',r;end if;
f:='{"fixture":{"id":1,"date":"2026-12-20T04:30:00Z","status":{"short":"FT"}},"league":{"id":39},"teams":{"home":{"id":10},"away":{"id":20}},"score":{"halftime":{"home":1,"away":0},"fulltime":{"home":2,"away":1}}}';
if scanner.live_paper_result(f,'HT',t,10,20,39,1,0,1.5)->>'state' is distinct from 'lost' then raise exception 'HT wrong';end if;
if scanner.live_paper_result(f,'FT',t,10,20,39,1,0,1.5)->>'state' is distinct from 'won' then raise exception 'FT wrong';end if;
if scanner.live_paper_result(jsonb_set(f,'{fixture,status,short}','"ABD"'),'FT',t,10,20,39,1,0,1.5)->>'state' is distinct from 'void' then raise exception 'ABD wrong';end if;
if scanner.live_paper_result(jsonb_set(f,'{score,halftime,home}','null'),'HT',t,10,20,39,1,0,1.5) is not null then raise exception 'missing HT';end if;
if scanner.live_paper_result(jsonb_set(f,'{fixture,status,short}','"2H"'),'HT',t,10,20,39,1,0,1.5) is not null then raise exception 'premature';end if;
end $test$;
select 'parser and settlement tests passed' result;
