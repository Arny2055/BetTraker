-- Ejecutar únicamente en entorno de pruebas compatible y con capturas históricas recientes; siempre rollback.
-- No se generan avisos ni se persisten observaciones sintéticas.
begin;

do $$
declare h jsonb; a double precision; b double precision; p double precision; n int; m int; c int; l int;
declare ctx jsonb; item jsonb; ts timestamptz; q jsonb;
begin
 select fit#>'{dynamic,beta}' into h from scanner.live_research_fits where version='dixon_robinson_minute_v1';
 h:=scanner.live_btts_intensities(1.5,1.0,75,1,0,h);
 a:=1-exp(-(h->>'home')::float8);b:=1-exp(-(h->>'away')::float8);
 if abs(scanner.live_btts_probability(a,b,1,0)-b)>1e-10 or abs(scanner.live_btts_probability(a,b,0,1)-a)>1e-10
 or abs(scanner.live_btts_probability(a,b,0,0)-a*b)>1e-10 or scanner.live_btts_probability(a,b,1,1)<>1 then raise exception 'BTTS conditional probability failed';end if;
 select fit#>'{dynamic,beta}' into h from scanner.live_research_fits where version='dixon_robinson_minute_v1';
 p:=scanner.live_research_p_goal(1.5,1.0,75,1,0,'FT',h);
 h:=scanner.live_btts_intensities(1.5,1.0,75,1,0,h);
 if abs(p-(1-exp(-((h->>'home')::float8+(h->>'away')::float8))))>1e-10 then raise exception 'Dixon intensities inconsistent';end if;
 ts:=clock_timestamp();ctx:=jsonb_build_object('status','2H','minute',75,'hg',1,'ag',0,'fid',123,'lid',1,'season',2026,'h',4,'a',5);
 item:=jsonb_build_object('fixture',jsonb_build_object('id',123,'status',jsonb_build_object('elapsed',75,'long','Second Half')),
 'league',jsonb_build_object('id',1,'season',2026),'teams',jsonb_build_object('home',jsonb_build_object('id',4,'goals',1),'away',jsonb_build_object('id',5,'goals',0)),
 'status',jsonb_build_object('stopped',false,'blocked',false,'finished',false),'update',to_char(ts at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS')||'Z',
 'odds',jsonb_build_array(jsonb_build_object('id',69,'name','Both Teams to Score','values',jsonb_build_array(jsonb_build_object('value','Yes','odd','3.2','main',null,'handicap',null,'suspended',false)))));
 q:=scanner.live_btts_offer(item,ctx,ts,ts+interval '1 second');
 if q is null or (q->>'price')::numeric<>3.2 then raise exception 'BTTS offer failed';end if;
 if scanner.live_btts_offer(jsonb_set(item,'{status,blocked}','true'),ctx,ts,ts+interval '1 second') is not null
 or scanner.live_btts_offer(item,ctx||'{"ag":1}'::jsonb,ts,ts+interval '1 second') is not null
 or scanner.live_btts_offer(item,ctx,ts+interval '2 minutes',ts+interval '2 minutes 1 second') is not null then raise exception 'quote safeguards failed';end if;
 update scanner.live_btts_state set started_at=clock_timestamp()-interval '4 days' where singleton;
 n:=scanner.live_btts_tick();select count(*),count(price),count(p_cox) into m,c,l from scanner.live_btts_observations;
 if n<0 or m=0 or c=0 then raise exception 'historical replay dry-run failed: worker %, rows %, prices %, stats %, err %',n,m,c,l,(select last_error from scanner.live_btts_state);end if;
 if exists(select 1 from scanner.live_btts_observations where hg>0 and ag>0 or p_dixon<0 or p_dixon>1 or stats_at>captured_at) then raise exception 'invalid observed rows';end if;
 if scanner.live_btts_tick()<0 then raise exception 'second run failed';end if;
 if (select count(*) from scanner.live_btts_observations)<>m and n<100 then raise exception 'duplicate observations';end if;
 if has_table_privilege('authenticated','scanner.live_btts_observations','select') or has_function_privilege('anon','public.sc_live_btts_status()','execute') then raise exception 'permissions failed';end if;
end $$;

rollback;
