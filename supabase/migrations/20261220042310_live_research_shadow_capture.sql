alter table scanner.live_research_feed add column context jsonb;
create function scanner.live_research_p_goal(lh double precision,la double precision,m integer,hg integer,ag integer,period text,beta jsonb)
returns double precision language sql immutable set search_path='' as $$
 select case when lh>0 and la>0 and hg>=0 and ag>=0 and ((period='HT' and m between 0 and 44) or (period='FT' and m between 46 and 89)) and jsonb_typeof(beta)='array' and jsonb_array_length(beta) in (8,10) then
  1-exp(-(
    select sum((lh*exp(b+coalesce((beta->>8)::double precision,0)*least(2,greatest(ag-hg,0))+coalesce((beta->>9)::double precision,0)*least(2,greatest(hg-ag,0)))+
                la*exp(b+coalesce((beta->>8)::double precision,0)*least(2,greatest(hg-ag,0))+coalesce((beta->>9)::double precision,0)*least(2,greatest(ag-hg,0))))/90)
    from generate_series(m+1,case when period='HT' then 45 else 90 end) i
    cross join lateral (select (beta->>(case when i=45 then 6 when i=90 then 7 else (i-1)/15 end))::double precision b) z
  )) end
$$;
create function scanner.live_research_context() returns jsonb language sql stable set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('fid',g.id,'kick',g.kick,'lid',g.lid,'status',g.status,'minute',g.elapsed,'hg',g.hg,'ag',g.ag,'snapshot_at',s.finished,'lambda_h',s.lh,'lambda_a',s.la,'model',f.version,'p_dynamic',scanner.live_research_p_goal(s.lh,s.la,g.elapsed,g.hg,g.ag,case when g.status='1H' then 'HT' else 'FT' end,f.fit#>'{dynamic,beta}'),'p_time_only',scanner.live_research_p_goal(s.lh,s.la,g.elapsed,g.hg,g.ag,case when g.status='1H' then 'HT' else 'FT' end,f.fit#>'{time_only,beta}')) order by g.id),'[]'::jsonb)
 from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
 join scanner.live_research_fits f on f.version='dixon_robinson_minute_v1'
 cross join lateral (
  select c.finished,(c.model_snapshot->>'home_lambda')::double precision lh,(c.model_snapshot->>'away_lambda')::double precision la from scanner.odds_checks c
  where c.fid=g.id and c.kickoff=g.kick and c.finished<g.kick and c.error is null and (c.model_snapshot->>'home_n')::int>=4 and (c.model_snapshot->>'away_n')::int>=4 and (c.model_snapshot->>'home_lambda')::double precision>0 and (c.model_snapshot->>'away_lambda')::double precision>0
  order by c.finished desc limit 1
 ) s
 where ((g.status='1H' and g.elapsed between 30 and 40) or (g.status='2H' and g.elapsed between 70 and 80)) and g.lid in (39,140,135,78,61,40,94,88)
 and g.kick between now()-interval '4 hours' and now() and g.hg>=0 and g.ag>=0
 and exists(select from scanner.log z where z.path='fixtures?date='||(g.kick at time zone 'UTC')::date and z.ts>now()-interval '2 minutes' and z.info='ok')
$$;
create or replace function public.sc_live_research_feed_claim(p_token text,p_kind text) returns bigint language plpgsql security definer set search_path='' as $$
declare cid bigint; ctx jsonb;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 if p_kind not in ('catalog','odds') then raise exception 'Bad kind';end if;
 perform pg_advisory_xact_lock(712091);
 if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=45
 or (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')>=60
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 or exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null) then return null;end if;
 if p_kind='catalog' and exists(select 1 from scanner.live_research_feed where kind='catalog' and claimed_at>now()-interval '7 days') then return null;end if;
 if p_kind='odds' then
  if exists(select from scanner.live_research_feed where kind='odds' and claimed_at>now()-interval '55 seconds') then return null;end if;
  ctx:=scanner.live_research_context();if jsonb_array_length(ctx)=0 then return null;end if;
 end if;
 insert into scanner.log(path) values('research:live:'||p_kind) returning id into cid;
 insert into scanner.live_research_feed(id,kind,context) values(cid,p_kind,ctx);return cid;
end $$;
create function scanner.live_research_wake() returns void language plpgsql security definer set search_path='' as $$
begin
 if (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')>=60
 or (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or exists(select from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 or exists(select from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<1000 or outcome='rate_limited'))
 or jsonb_array_length(scanner.live_research_context())=0 then return;end if;
 perform net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-live-research',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:='{"kind":"odds"}',timeout_milliseconds:=35000);
end $$;
create function public.sc_live_research_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return jsonb_build_object('status','research','live_ready',false,'sample',(select count(*) from scanner.live_research_games where state='ready'),'invalid',(select count(*) from scanner.live_research_games where state='invalid'),'leagues',8,
  'fit',(select fit-'dynamic'-'time_only' from scanner.live_research_fits where version='dixon_robinson_minute_v1'),'validation',(select validation from scanner.live_research_fits where version='dixon_robinson_minute_v1'),
  'live_captures',(select count(*) from scanner.live_research_feed where kind='odds' and finished_at is not null and error is null),'recent_calls',(select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours'),'limit',60,
  'catalog',(select coalesce(jsonb_agg(x),'[]'::jsonb) from scanner.live_research_feed d cross join lateral jsonb_array_elements(d.payload->'response') x where d.kind='catalog' and x->>'id' in ('24','25','49','69')));
end $$;
revoke all on function scanner.live_research_p_goal(double precision,double precision,integer,integer,integer,text,jsonb),scanner.live_research_context(),scanner.live_research_wake() from public,anon,authenticated;
revoke all on function public.sc_live_research_status() from public,anon;
grant execute on function public.sc_live_research_status() to authenticated;
select cron.schedule('scanner-live-research-shadow','* * * * *','select scanner.live_research_wake()');
notify pgrst,'reload schema';
