-- Issue #133: independent model for bots and observed Backtesting. Requires #109/#111/#113.
-- Only apply after CI, independent review, capacity observation and owner authorization.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
-- Issue #133: helpers for the independent table Poisson engine.
-- Include in the transactional forward proposal; not a standalone deployment.
create or replace function scanner.table_poisson_all_stats(
 p_lid integer,p_season integer,p_wins integer[],p_cutoff timestamptz
) returns jsonb language sql stable set search_path='' as $$
 -- Read the canonical historical pool once, even when several windows are requested.
 with requested as materialized (
   select distinct w win from unnest(p_wins) w where w in (0,5,10,15)
 ), valid as (
   select 1 from public.sc_leagues l
   where l.id=p_lid and l.season=p_season and l.active and p_cutoff=now()
     and exists(select 1 from requested)
 ), active_teams as materialized (
   select distinct team from (
     select g.h team from public.sc_games g where g.lid=p_lid and g.season=p_season and g.h>0
     union all
     select g.a team from public.sc_games g where g.lid=p_lid and g.season=p_season and g.a>0
   ) t where exists(select 1 from valid)
 ), eligible as materialized (
   select f.* from valid cross join lateral scanner.window_training_games(p_lid,p_cutoff) f
 ), venue_games as materialized (
   select 'home' side,f.h team,f.season,f.hg gf,f.ag ga,row_number() over(partition by f.h order by f.kick desc,f.id desc) rn
   from eligible f join active_teams t on t.team=f.h
   union all
   select 'away',f.a,f.season,f.ag,f.hg,row_number() over(partition by f.a order by f.kick desc,f.id desc)
   from eligible f join active_teams t on t.team=f.a
 ), per_team as (
   select w.win,side,team,count(*)::int gp,sum(gf)::bigint gf,sum(ga)::bigint ga
   from venue_games cross join requested w
   where (w.win=0 and season=p_season) or (w.win>0 and rn<=w.win)
   group by w.win,side,team
 ), by_side as (
   select win,side,jsonb_build_object('summary',jsonb_build_object('gp',sum(gp),'gf',sum(gf),'ga',sum(ga)),
       'teams',jsonb_object_agg(team::text,jsonb_build_object('gp',gp,'gf',gf,'ga',ga))) payload
   from per_team group by win,side
 ), by_win as (
   select win,jsonb_object_agg(side,payload) payload from by_side group by win
 )
 select jsonb_object_agg(win::text,payload) from by_win
$$;
revoke all on function scanner.table_poisson_all_stats(integer,integer,integer[],timestamptz) from public,anon,authenticated;

create or replace function scanner.table_poisson_stats(
 p_lid integer,p_season integer,p_win integer,p_cutoff timestamptz
) returns jsonb language sql stable set search_path='' as $$
 select scanner.table_poisson_all_stats(p_lid,p_season,array[p_win],p_cutoff)->p_win::text
$$;
revoke all on function scanner.table_poisson_stats(integer,integer,integer,timestamptz) from public,anon,authenticated;

create or replace function scanner.table_poisson_markets(x float8,y float8)
returns jsonb language plpgsql immutable strict set search_path='' as $$
declare
 ph float8; pa float8; hc float8:=0; ac float8:=0;
 hwin float8:=0; draw float8:=0; awin float8:=0; mass float8;
 total float8; low1 float8; low2 float8; low3 float8; yesp float8;
begin
 if not (x between 0 and 100 and y between 0 and 100 and x+y<=100) then return null; end if;
 ph:=exp(-x); pa:=exp(-y); total:=x+y;
 -- Extend well beyond 0..8, using cumulative marginal recurrence (bounded support).
 for i in 0..512 loop
   hwin:=hwin+ph*ac; awin:=awin+pa*hc; draw:=draw+ph*pa;
   hc:=hc+ph; ac:=ac+pa;
   exit when i>=8 and hc>=1-1e-14 and ac>=1-1e-14;
   ph:=ph*x/(i+1); pa:=pa*y/(i+1);
 end loop;
 mass:=hwin+draw+awin;
 if mass<1-1e-12 or mass>1+1e-12 then return null; end if;
 low1:=least(1::float8,exp(-total)*(1+total)); low2:=least(1::float8,low1+exp(-total)*total^2/2);
 low3:=least(1::float8,low2+exp(-total)*total^3/6);
 yesp:=(1-exp(-x))*(1-exp(-y));
 return jsonb_build_object('1',hwin/mass,'X',draw/mass,'2',awin/mass,'O',1-low2,'U',low2,'Y',yesp,'N',1-yesp,
  'O15',1-low1,'U15',low1,'O35',1-low3,'U35',low3);
end $$;
revoke all on function scanner.table_poisson_markets(float8,float8) from public,anon,authenticated;

create or replace function scanner.table_poisson_prediction(s jsonb,p_h integer,p_a integer,p_win integer)
returns jsonb language plpgsql immutable set search_path='' as $$
declare
 h jsonb:=s#>array['home','teams',p_h::text]; a jsonb:=s#>array['away','teams',p_a::text];
 hs jsonb:=s#>'{home,summary}'; av jsonb:=s#>'{away,summary}';
 hn int:=coalesce((h->>'gp')::int,0); an int:=coalesce((a->>'gp')::int,0);
 mh float8; ma float8; attack_h float8; defense_h float8; attack_a float8; defense_a float8; x float8; y float8;
 prior int:=case when p_win=0 then 0 else 2 end; probs jsonb;
 result_obj jsonb:=jsonb_build_object('home_n',hn,'away_n',an,'window',p_win,'prior',prior);
begin
 if p_win is null or p_win not in (0,5,10,15) or p_h is null or p_a is null or p_h<=0 or p_a<=0 or p_h=p_a then return null; end if;
 if (p_win=0 and (hn<4 or an<4)) or (p_win>0 and (hn<>p_win or an<>p_win)) then return result_obj; end if;
 mh:=(hs->>'gf')::float8/nullif((hs->>'gp')::float8,0);
 ma:=(av->>'gf')::float8/nullif((av->>'gp')::float8,0);
 if mh is null or ma is null or mh<=0 or ma<=0 then return result_obj; end if;
 attack_h:=((h->>'gf')::float8+prior*mh)/(hn+prior)/mh;
 defense_h:=((h->>'ga')::float8+prior*ma)/(hn+prior)/ma;
 attack_a:=((a->>'gf')::float8+prior*ma)/(an+prior)/ma;
 defense_a:=((a->>'ga')::float8+prior*mh)/(an+prior)/mh;
 x:=attack_h*defense_a*mh; y:=attack_a*defense_h*ma;
 probs:=scanner.table_poisson_markets(x,y);
 if probs is null then return result_obj; end if;
 return result_obj||jsonb_build_object('home_lambda',x,'away_lambda',y,'mu_home',mh,'mu_away',ma,'probabilities',probs-array['O15','U15','O35','U35']::text[],'extended_probabilities',probs,
   'data_policy','table-poisson-v1-current-cut','attack_home',attack_h,'defense_home',defense_h,'attack_away',attack_a,'defense_away',defense_a);
end $$;
revoke all on function scanner.table_poisson_prediction(jsonb,integer,integer,integer) from public,anon,authenticated;

do $constraints$
declare c text; ddl text; before_text text:=$m$'force_poisson_v1'::text$m$; after_text text:=$m$'force_poisson_v1'::text, 'table_poisson_v1'::text$m$;
begin
 for c in select unnest(array['sc_bots_model_check','sc_bots_poisson_window_check']) loop
  select pg_get_constraintdef(oid) into strict ddl from pg_constraint where conrelid='public.sc_bots'::regclass and conname=c and contype='c';
  if cardinality(string_to_array(ddl,before_text))<>2 or strpos(ddl,'''table_poisson_v1''')>0 then raise exception 'Unexpected constraint %',c; end if;
  execute format('alter table public.sc_bots drop constraint %I, add constraint %I %s',c,c,replace(ddl,before_text,after_text));
 end loop;
end $constraints$;

do $patch$
declare r record; ddl text; fn regprocedure;
begin
 for r in select * from (values
  ($sig$scanner.alert_league_profit(uuid,text,integer,text,integer)$sig$, $before$ where p.bot=p_bot and p.rules->>'model'=p_model and g.lid=p_lid and p.fid<>p_fid$before$, $after$ where p.bot=p_bot and p.rules->>'model'=p_model and g.lid=p_lid and p.fid<>p_fid
 and (p_model <> 'table_poisson_v1' or exists (
   select 1 from public.sc_picks origin join public.sc_games og on og.id=origin.fid and og.kick=origin.entry_kick
   where origin.bot=p_bot and origin.fid=p_fid and origin.market=p_market
     and origin.rules->>'model'=p_model
     and origin.rules->>'poisson_window' in ('0','5','10','15')
     and origin.rules->>'poisson_window'=p.rules->>'poisson_window'
 ))$after$, 1, false),
  ($sig$scanner.model_history_key(text,integer)$sig$, $before$       'force_poisson_v1',$before$, $after$       'force_poisson_v1',
       'table_poisson_v1',$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$b.poisson_window in (5, 10, 15)$before$, $after$(b.poisson_window in (5, 10, 15) or b.model = 'table_poisson_v1')$after$, 4, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$  fixtures as materialized (
    select g.id, g.lid, g.season, g.h, g.a, g.kick, w.win, wf.*$before$, $after$  table_leagues as materialized (
    select l.id lid,l.season,array_agg(distinct b.poisson_window) wins
    from public.sc_bots b join public.sc_leagues l on l.id=any(b.leagues) and l.active
    where b.model='table_poisson_v1' and b.deleted_at is null and scanner.bot_access_ok(b)
      and exists (select 1 from public.sc_games g where g.lid=l.id and g.season=l.season
        and g.status='NS' and g.kick>p_as_of and g.kick<=p_as_of+interval '48 hours')
    group by l.id,l.season
  ),
  table_payloads as materialized (
    select lid,season,wins,scanner.table_poisson_all_stats(lid,season,wins,p_as_of) payload from table_leagues
  ),
  table_inputs as materialized (
    select p.lid,p.season,w.win,p.payload->w.win::text stats
    from table_payloads p cross join lateral unnest(p.wins) w(win)
  ),
  fixtures as materialized (
    select g.id, g.lid, g.season, g.h, g.a, g.kick, w.win, wf.*,
      case when t.stats is not null then scanner.table_poisson_prediction(t.stats,g.h,g.a,w.win) end as table_result$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$    cross join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick, w.win, p_as_of) wf
    where g.status = 'NS'$before$, $after$    left join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick,
      case when exists (select 1 from public.sc_bots old_bot where old_bot.deleted_at is null and old_bot.poisson_window=w.win and old_bot.model<>'table_poisson_v1' and g.lid=any(old_bot.leagues)) then w.win else 0 end, p_as_of) wf on true
    left join table_inputs t on t.lid=g.lid and t.season=g.season and t.win=w.win
    where g.status = 'NS'
      and (wf.home_n is not null or t.stats is not null)$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$      ('force_poisson_v1',       g.force_probs,     g.home_n,       g.away_n),$before$, $after$      ('force_poisson_v1',       g.force_probs,     g.home_n,       g.away_n),
      ('table_poisson_v1',       g.table_result->'probabilities',(g.table_result->>'home_n')::int,(g.table_result->>'away_n')::int),$after$, 2, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$m.hn = g.win and m.an = g.win$before$, $after$((g.win=0 and m.hn>=4 and m.an>=4) or (g.win>0 and m.hn=g.win and m.an=g.win))$after$, 2, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$             when r.engine = 'consensus_v1' then$before$, $after$             when r.engine = 'table_poisson_v1' then jsonb_build_object('table_poisson',src.table_result,'model_observed_at',p_as_of)
             when r.engine = 'consensus_v1' then$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$    where b.poisson_window = 0
      and g.status$before$, $after$    where b.poisson_window = 0 and b.model <> 'table_poisson_v1'
      and g.status$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$  boards_window as materialized (
    select g.id, g.lid, g.home, g.away, g.kick,
      wf.home_n as raw_hn,wf.away_n as raw_an,$before$, $after$  table_inputs as materialized (
    select l.id lid,l.season,scanner.table_poisson_stats(l.id,l.season,b.poisson_window,as_of) stats
    from public.sc_leagues l
    where b.model='table_poisson_v1' and l.active and l.id=any(b.leagues)
      and not(l.id=any(b.muted_leagues))
      and exists(select 1 from public.sc_games g where g.lid=l.id and g.season=l.season
        and g.status='NS' and g.kick>as_of and g.kick<end_at)
  ),
  boards_window as materialized (
    select g.id, g.lid, g.home, g.away, g.kick,
      case when b.model='table_poisson_v1' then (tp.result->>'home_n')::int else wf.home_n end as raw_hn,
      case when b.model='table_poisson_v1' then (tp.result->>'away_n')::int else wf.away_n end as raw_an,$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$case when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.home_n else wf.maher_home_n end as hn,$before$, $after$case when b.model='table_poisson_v1' then (tp.result->>'home_n')::int when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.home_n else wf.maher_home_n end as hn,$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$case when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.away_n else wf.maher_away_n end as an,$before$, $after$case when b.model='table_poisson_v1' then (tp.result->>'away_n')::int when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.away_n else wf.maher_away_n end as an,$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$        when 'force_poisson_v1' then wf.force_probs$before$, $after$        when 'force_poisson_v1' then wf.force_probs
        when 'table_poisson_v1' then tp.result->'probabilities'$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$    cross join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick, b.poisson_window, as_of) wf
    where b.poisson_window in (5, 10, 15)$before$, $after$    left join lateral scanner.poisson_window_fixture(g.lid,g.season,g.h,g.a,g.kick,
      case when b.model='table_poisson_v1' then 0 else b.poisson_window end,as_of) wf on true
    left join table_inputs t on t.lid=g.lid and t.season=g.season
    left join lateral (select scanner.table_poisson_prediction(t.stats,g.h,g.a,b.poisson_window) result where b.model='table_poisson_v1') tp on true
    where (b.poisson_window in (5,10,15) or b.model='table_poisson_v1')$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$from boards_window where hn = b.poisson_window and an = b.poisson_window and model_probs is not null$before$, $after$from boards_window where ((b.poisson_window=0 and hn>=4 and an>=4) or (b.poisson_window>0 and hn=b.poisson_window and an=b.poisson_window)) and model_probs is not null$after$, 1, false),
  ($sig$scanner.freeze_model()$sig$, $before$  g_row record;
begin$before$, $after$  g_row record;
  tp jsonb;
  table_wins integer[];
  table_stats jsonb;
begin$after$, 1, false),
  ($sig$scanner.freeze_model()$sig$, $before$  return new;
end$before$, $after$  -- Independent model; leave legacy snapshots and Consensus untouched.
  if new.kickoff>now() and new.model_snapshot is not null then
    select id,lid,season,h,a,kick into g_row from public.sc_games
      where id=new.fid and status='NS' and kick=new.kickoff;
    if found then
      select array_agg(distinct sb.poisson_window) into table_wins from public.sc_bots sb
      where sb.model='table_poisson_v1' and sb.deleted_at is null and scanner.bot_access_ok(sb)
        and g_row.lid=any(sb.leagues);
      if table_wins is not null then
      table_stats:=scanner.table_poisson_all_stats(g_row.lid,g_row.season,table_wins,now());
      foreach w in array table_wins loop
        tp:=scanner.table_poisson_prediction(table_stats->w::text,g_row.h,g_row.a,w);
        if tp->'probabilities' is not null then
          tp:=tp||jsonb_build_object('observed_at',now());
          if w=0 then
            new.model_snapshot:=new.model_snapshot||jsonb_build_object('table_poisson_v1',tp);
          else
            win_map:=coalesce(new.model_snapshot->'windows','{}'::jsonb);
            win_map:=win_map||jsonb_build_object('w'||w,coalesce(win_map->('w'||w),jsonb_build_object('window',w,'window_version','venue-window-v1'))||jsonb_build_object('table_poisson_v1',tp));
            new.model_snapshot:=new.model_snapshot||jsonb_build_object('windows',win_map);
          end if;
        end if;
      end loop;
      end if;
    end if;
  end if;
  return new;
end$after$, 1, false),
  ($sig$public.sc_capacity()$sig$, $before$select jsonb_build_object($before$, $after$select jsonb_build_object('table_poisson_ready',true,$after$, 1, false),
  ($sig$scanner.copilot_v2_variants(public.sc_bots)$sig$, $before$ return query select 'baseline'::text,j;$before$, $after$ if b.model='table_poisson_v1' then return; end if;
 return query select 'baseline'::text,j;$after$, 1, true),
  ($sig$scanner.run_copilot_lab()$sig$, $before$and b0.deleted_at is null$before$, $after$and b0.deleted_at is null and b0.model<>'table_poisson_v1'$after$, 1, true),
  ($sig$public.sc_backtest_prices(uuid,date,date,text,integer)$sig$, $before$(b.poisson_window=0 and h.home_n is null and h.away_n is null$before$, $after$(b.model<>'table_poisson_v1' and b.poisson_window=0 and h.home_n is null and h.away_n is null$after$, 1, false),
  ($sig$scanner.freeze_model()$sig$, $before$sb.deleted_at is null and sb.poisson_window in (5, 10, 15)$before$, $after$sb.deleted_at is null and sb.model<>'table_poisson_v1' and sb.poisson_window in (5, 10, 15)$after$, 2, false)
 ) as v(signature,before_sql,after_sql,expected,optional_fn)
 loop
  fn:=to_regprocedure(r.signature);
  if fn is null then
    if r.optional_fn then continue; end if;
    raise exception 'Missing required routine %',r.signature;
  end if;
  ddl:=pg_get_functiondef(fn);
  if cardinality(string_to_array(ddl,r.before_sql))<>r.expected+1 then
    raise exception 'Unexpected definition for %; aborting table Poisson patch',r.signature;
  end if;
  execute replace(ddl,r.before_sql,r.after_sql);
 end loop;
end $patch$;
notify pgrst,'reload schema';
commit;
