
do $test$
#variable_conflict use_variable
declare owner_id uuid:='725d430d-b52d-4c53-aa43-6779f411cf3d'; other_id uuid; token text; g public.sc_games%rowtype; fid int:=2147000001; t timestamptz:=now(); kick_at timestamptz:=now()-interval '20 minutes'; stats_id bigint:=-2147000001; odds_id bigint:=-2147000002; result_id bigint:=-2147000003; c jsonb; x jsonb; ss jsonb; n int; b scanner.live_paper_bots%rowtype; version_at timestamptz;
begin
 -- Exercise owner and non-owner RPC authorization, without exposing accounts.
 select id into other_id from auth.users where id<>owner_id and email_confirmed_at is not null and deleted_at is null and not is_anonymous limit 1;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 if jsonb_array_length(public.sc_live_paper_status_v3())<>6 or jsonb_array_length(public.sc_live_paper_status())<>2 then raise exception 'owner status failed';end if;
 select * into b from scanner.live_paper_bots where period='HT' and model='cox_live_pilot_v1';
 begin
  perform public.sc_live_paper_config_v3(b.model,55,b.period,false,b.min_ev,15,25,1.5,100,b.updated_at);
  if not exists(select from scanner.live_paper_bots where model=b.model and period=b.period and min_probability=55) then raise exception 'owner save failed';end if;
  raise exception using errcode='ZT001',message='rollback successful configuration test';
 exception when sqlstate 'ZT001' then null;
 end;
 if other_id is not null then
  perform set_config('request.jwt.claim.sub',other_id::text,true);
  begin
   perform public.sc_live_paper_status_v3();
   raise exception 'Non-owner status exposed';
  exception when raise_exception then if sqlerrm<>'Denied' then raise;end if;end;
  begin
   perform public.sc_live_paper_config_v3(b.model,0,b.period,true,b.min_ev,15,25,1.5,100,b.updated_at);
   raise exception 'Non-owner config allowed';
  exception when raise_exception then if sqlerrm<>'Denied' then raise;end if;end;
 end if;
 -- Fully rolled-back fixture / feed / paper bet test. No provider calls, no notification dispatch.
 perform set_config('betags.live_paper_push_wakeup','1',true);
 select decrypted_secret into token from vault.decrypted_secrets where name='scanner_token';
 select s.* into g from public.sc_games s join public.sc_leagues l on l.id=s.lid and l.active and l.season=s.season limit 1;
 if not found then raise exception 'No active fixture for test context';end if;
 if exists(select from public.sc_games where id=fid) or exists(select from scanner.live_research_feed where id in(stats_id,odds_id,result_id)) then raise exception 'Test identifier collision';end if;
 begin
  insert into public.sc_games(id,lid,season,kick,status,h,a,home,away,hg,ag,elapsed)
  values(fid,g.lid,g.season,kick_at,'1H',g.h,g.a,'Test Home','Test Away',0,0,20);
  update scanner.live_paper_bots set active=true,min_ev=0,min_probability=0,minute_min=20,minute_max=20,price_min=1.01,price_max=100,updated_at=t-interval '3 seconds' where period='HT';
  c:=jsonb_build_object('fid',fid,'lid',g.lid,'season',g.season,'kick',kick_at,'h',g.h,'a',g.a,'period','HT','status','1H','minute',20,'checkpoint',20,'hg',0,'ag',0,'lambda_h',1.5,'lambda_a',1.5,'p_dynamic',0.4,'p_time_only',0.35,'model','dixon_robinson_minute_v1','snapshot_at',kick_at-interval '1 hour');
  x:=jsonb_build_object('fixture',jsonb_build_object('id',fid,'status',jsonb_build_object('elapsed',20,'long','First Half')),'league',jsonb_build_object('id',g.lid,'season',g.season),'teams',jsonb_build_object('home',jsonb_build_object('id',g.h,'goals',0),'away',jsonb_build_object('id',g.a,'goals',0)),'status','{"stopped":false,"blocked":false,"finished":false}'::jsonb,'update',to_char(t-interval '2 seconds','YYYY-MM-DD"T"HH24:MI:SSOF'),'odds','[{"id":49,"name":"Over/Under (1st Half)","values":[{"value":"Over","handicap":"0.5","odd":"3.2","suspended":false,"main":true}]}]'::jsonb);
  x:=jsonb_set(x,'{update}',to_jsonb(to_char((t-interval '2 seconds') at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS')||'Z'));
  insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,context,payload) values(odds_id,'odds',t-interval '2 seconds',t-interval '1 second',jsonb_build_array(c),jsonb_build_object('response',jsonb_build_array(x)));
  n:=public.sc_live_paper_record(token,odds_id);
  if n<>1 then raise exception 'Expected only Dixon without stats, got %',n;end if;
  ss:=jsonb_build_array(jsonb_build_object('team',jsonb_build_object('id',g.h),'statistics','[{"type":"expected_goals","value":"1.2"},{"type":"Shots on Goal","value":3}]'::jsonb),jsonb_build_object('team',jsonb_build_object('id',g.a),'statistics','[{"type":"expected_goals","value":"0.8"},{"type":"Shots on Goal","value":2}]'::jsonb));
  insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,context,payload) values(stats_id,'stats',t-interval '20 seconds',t-interval '15 seconds',jsonb_build_array(c),'{}');
  insert into scanner.live_intelligence_samples(feed_id,kind,fid,lid,kick,home_id,away_id,period,checkpoint,minute,hg,ag,captured_at,snapshot_at,lambda_h,lambda_a,p_dynamic,p_time_only,model,stats,availability)
  values(stats_id,'stats',fid,g.lid,kick_at,g.h,g.a,'HT',20,20,0,0,t-interval '15 seconds',kick_at-interval '1 hour',1.5,1.5,.4,.35,'dixon_robinson_minute_v1',ss,'ok');
  n:=public.sc_live_paper_record(token,odds_id);
  if n<>2 then raise exception 'Expected two pilot picks with stats, got %',n;end if;
  if public.sc_live_paper_record(token,odds_id)<>0 then raise exception 'Duplicate pick';end if;
  if (select count(*) from scanner.live_paper_picks p where p.fid=fid and p.period='HT')<>3 then raise exception 'Expected 3 independent picks';end if;
  if (select count(*) from scanner.live_paper_picks p where p.fid=fid and p.model_context->>'stats_feed'=stats_id::text)<>2 then raise exception 'Missing exact stats context';end if;
  if (select probability from scanner.live_paper_picks p where p.fid=fid and p.model='cox_live_pilot_v1') <= .4 then raise exception 'Cox probability unchanged';end if;
  if abs((select probability from scanner.live_paper_picks p where p.fid=fid and p.model='consensus_live_pilot_v1')-(select (probability+.4)/2 from scanner.live_paper_picks p where p.fid=fid and p.model='cox_live_pilot_v1'))>1e-10 then raise exception 'Consensus incorrect';end if;
  x:=jsonb_build_object('fixture',jsonb_build_object('id',fid,'date',kick_at,'status',jsonb_build_object('short','FT')),'league',jsonb_build_object('id',g.lid),'teams',jsonb_build_object('home',jsonb_build_object('id',g.h),'away',jsonb_build_object('id',g.a)),'score','{"halftime":{"home":1,"away":0},"fulltime":{"home":1,"away":1}}'::jsonb);
  insert into scanner.live_research_feed(id,kind,claimed_at,finished_at,context,payload) values(result_id,'results',t,t,jsonb_build_array(jsonb_build_object('fid',fid)),jsonb_build_object('response',jsonb_build_array(x)));
  n:=public.sc_live_paper_settle(token,result_id);
  if n<>3 or (select count(*) from scanner.live_paper_picks p where p.fid=fid and p.result_state='won' and p.profit=2.2)<>3 then raise exception 'Model-separated settlement failed, %',n;end if;
  raise exception using errcode='ZT001',message='rollback successful integration test';
 exception when sqlstate 'ZT001' then null;
 end;
 if exists(select from public.sc_games where id=fid) or exists(select from scanner.live_paper_picks p where p.fid=fid) or exists(select from scanner.live_research_feed where id in(stats_id,odds_id,result_id)) then raise exception 'Test rows retained';end if;
end $test$;
