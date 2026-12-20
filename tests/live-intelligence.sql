begin;
do $test$
declare k timestamptz:=now()-interval '3 hours';t timestamptz:=k+interval '30 minutes'; c jsonb;x jsonb;o jsonb;r jsonb; n int;
begin
 c:=jsonb_build_object('fid',-987654321,'lid',39,'season',2026,'h',10,'a',20,'hg',1,'ag',0,'minute',30,'checkpoint',30,'status','1H','period','HT','kick',k,'snapshot_at',k-interval '1 hour','lambda_h',1.5,'lambda_a',1.1,'p_dynamic',0.3,'p_time_only',0.25,'model','dixon_robinson_minute_v1');
 x:=jsonb_build_object('fixture',jsonb_build_object('id',-987654321,'date',k,'status',jsonb_build_object('elapsed',30,'short','1H')),'league','{"id":39,"season":2026}'::jsonb,'teams','{"home":{"id":10},"away":{"id":20}}'::jsonb,'goals','{"home":1,"away":0}'::jsonb,'statistics','[{"team":{"id":10},"statistics":[{"type":"expected_goals","value":"0.4"},{"type":"Total Shots","value":4},{"type":"Shots on Goal","value":2},{"type":"Red Cards","value":0}]},{"team":{"id":20},"statistics":[{"type":"expected_goals","value":"0.2"},{"type":"Total Shots","value":2},{"type":"Shots on Goal","value":1}]}]'::jsonb,'events','[]'::jsonb);
 if not scanner.live_intelligence_stats_valid(x,c) then raise exception 'valid stats rejected';end if;
 if scanner.live_intelligence_stats_valid(jsonb_set(x,'{fixture,status,elapsed}','31'),c) or scanner.live_intelligence_stats_valid(jsonb_set(x,'{goals,away}','1'),c) or scanner.live_intelligence_stats_valid(jsonb_set(x,'{statistics}','[]'),c) then raise exception 'bad stats accepted';end if;
 if scanner.live_intelligence_measure(x->'statistics',20,'Red Cards') is not null then raise exception 'missing data changed to zero';end if;
 if scanner.live_intelligence_measure(x->'statistics',10,'Red Cards') is distinct from 0 then raise exception 'true zero lost';end if;
 insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,payload,context) values(-987654321,'stats',t,t+interval '2 seconds',jsonb_build_object('response',jsonb_build_array(x)),jsonb_build_array(c));
 if scanner.live_intelligence_ingest(-987654321)<>1 or scanner.live_intelligence_ingest(-987654321)<>0 then raise exception 'ingestion not idempotent';end if;
 c:=c||'{"minute":35,"checkpoint":35}'::jsonb;
 x:=jsonb_set(jsonb_set(x,'{fixture,status,elapsed}','35'),'{statistics,0,statistics,0,value}','"0.8"');
 insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,payload,context) values(-987654322,'stats',t+interval '5 minutes',t+interval '5 minutes 2 seconds',jsonb_build_object('response',jsonb_build_array(x)),jsonb_build_array(c));
 perform scanner.live_intelligence_ingest(-987654322);
 if (select delta_xg_h from scanner.live_intelligence_features where feed_id=-987654322) is distinct from 0.4 then raise exception 'incorrect delta';end if;
 if not exists(select 1 from scanner.live_intelligence_deltas where feed_id=-987654322 and window_minutes=5 and delta_xg_h=0.4) then raise exception 'incorrect pressure window';end if;
 o:=jsonb_build_object('fixture',jsonb_build_object('id',-987654321,'status',jsonb_build_object('elapsed',35,'long','First Half')),'league','{"id":39,"season":2026}'::jsonb,'teams','{"home":{"id":10,"goals":1},"away":{"id":20,"goals":0}}'::jsonb,'status','{"stopped":false,"blocked":false,"finished":false}'::jsonb,'update',t+interval '5 minutes 5 seconds','odds','[{"id":49,"name":"Over/Under (1st Half)","values":[{"value":"Over","handicap":"1.5","odd":"3.2","suspended":false,"main":true}]}]'::jsonb);
 insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,payload,context) values(-987654323,'odds',t+interval '5 minutes 6 seconds',t+interval '5 minutes 8 seconds',jsonb_build_object('response',jsonb_build_array(o)),jsonb_build_array(c));
 perform scanner.live_intelligence_ingest(-987654323);
 if not exists(select 1 from scanner.live_intelligence_quote_features where odds_feed=-987654323 and stats_feed=-987654322 and price=3.2 and stats_at<=provider_at) then raise exception 'prior feature match failed';end if;
 r:=jsonb_build_object('fixture',jsonb_build_object('id',-987654321,'date',k,'status','{"short":"FT"}'::jsonb),'league','{"id":39}'::jsonb,'teams','{"home":{"id":10},"away":{"id":20}}'::jsonb,'score','{"halftime":{"home":1,"away":1},"fulltime":{"home":2,"away":1}}'::jsonb);
 insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,payload,context) values(-987654324,'results',k+interval '2 hours',k+interval '2 hours 2 seconds',jsonb_build_object('response',jsonb_build_array(r)),jsonb_build_array(c));
 if scanner.live_intelligence_ingest(-987654324)<>3 or scanner.live_intelligence_ingest(-987654324)<>0 then raise exception 'settlement count';end if;
 if (select count(*) from scanner.live_intelligence_samples where fid=-987654321 and result_state='won')<>3 then raise exception 'settlement failed';end if;
end $test$;
rollback;
select 'Synthetic ingestion, idempotence, pressure, chronological join and official settlement passed; rolled back' result;
