-- Issue #133: reverse only when no configured bot depends on the model.
-- Never delete or silently convert a bot; retain market_history and recorded picks.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
do $$begin
 if exists(select 1 from public.sc_bots where model='table_poisson_v1') then
  raise exception 'Rollback blocked: preserve configured table Poisson bots; obtain owner-approved transition first';
 end if;
end$$;
do $patch$
declare r record; ddl text; fn regprocedure;
begin
 for r in select * from (values
  ($sig$scanner.alert_league_profit(uuid,text,integer,text,integer)$sig$, $before$ where p.bot=p_bot and p.rules->>'model'=p_model and g.lid=p_lid and p.fid<>p_fid
 and (p_model <> 'table_poisson_v1' or exists (
   select 1 from public.sc_picks origin join public.sc_games og on og.id=origin.fid and og.kick=origin.entry_kick
   where origin.bot=p_bot and origin.fid=p_fid and origin.market=p_market
     and origin.rules->>'model'=p_model
     and origin.rules->>'poisson_window' in ('0','5','10','15')
     and origin.rules->>'poisson_window'=p.rules->>'poisson_window'
 ))$before$, $after$ where p.bot=p_bot and p.rules->>'model'=p_model and g.lid=p_lid and p.fid<>p_fid$after$, 1, false),
  ($sig$scanner.freeze_model()$sig$, $before$sb.deleted_at is null and sb.model<>'table_poisson_v1' and sb.poisson_window in (5, 10, 15)$before$, $after$sb.deleted_at is null and sb.poisson_window in (5, 10, 15)$after$, 2, false),
  ($sig$public.sc_backtest_prices(uuid,date,date,text,integer)$sig$, $before$(b.model<>'table_poisson_v1' and b.poisson_window=0 and h.home_n is null and h.away_n is null$before$, $after$(b.poisson_window=0 and h.home_n is null and h.away_n is null$after$, 1, false),
  ($sig$scanner.run_copilot_lab()$sig$, $before$and b0.deleted_at is null and b0.model<>'table_poisson_v1'$before$, $after$and b0.deleted_at is null$after$, 1, true),
  ($sig$scanner.copilot_v2_variants(public.sc_bots)$sig$, $before$ if b.model='table_poisson_v1' then return; end if;
 return query select 'baseline'::text,j;$before$, $after$ return query select 'baseline'::text,j;$after$, 1, true),
  ($sig$public.sc_capacity()$sig$, $before$select jsonb_build_object('table_poisson_ready',true,$before$, $after$select jsonb_build_object($after$, 1, false),
  ($sig$scanner.freeze_model()$sig$, $before$  -- Independent model; leave legacy snapshots and Consensus untouched.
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
end$before$, $after$  return new;
end$after$, 1, false),
  ($sig$scanner.freeze_model()$sig$, $before$  g_row record;
  tp jsonb;
  table_wins integer[];
  table_stats jsonb;
begin$before$, $after$  g_row record;
begin$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$from boards_window where ((b.poisson_window=0 and hn>=4 and an>=4) or (b.poisson_window>0 and hn=b.poisson_window and an=b.poisson_window)) and model_probs is not null$before$, $after$from boards_window where hn = b.poisson_window and an = b.poisson_window and model_probs is not null$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$    left join lateral scanner.poisson_window_fixture(g.lid,g.season,g.h,g.a,g.kick,
      case when b.model='table_poisson_v1' then 0 else b.poisson_window end,as_of) wf on true
    left join table_inputs t on t.lid=g.lid and t.season=g.season
    left join lateral (select scanner.table_poisson_prediction(t.stats,g.h,g.a,b.poisson_window) result where b.model='table_poisson_v1') tp on true
    where (b.poisson_window in (5,10,15) or b.model='table_poisson_v1')$before$, $after$    cross join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick, b.poisson_window, as_of) wf
    where b.poisson_window in (5, 10, 15)$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$        when 'force_poisson_v1' then wf.force_probs
        when 'table_poisson_v1' then tp.result->'probabilities'$before$, $after$        when 'force_poisson_v1' then wf.force_probs$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$case when b.model='table_poisson_v1' then (tp.result->>'away_n')::int when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.away_n else wf.maher_away_n end as an,$before$, $after$case when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.away_n else wf.maher_away_n end as an,$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$case when b.model='table_poisson_v1' then (tp.result->>'home_n')::int when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.home_n else wf.maher_home_n end as hn,$before$, $after$case when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.home_n else wf.maher_home_n end as hn,$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$  table_inputs as materialized (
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
      case when b.model='table_poisson_v1' then (tp.result->>'away_n')::int else wf.away_n end as raw_an,$before$, $after$  boards_window as materialized (
    select g.id, g.lid, g.home, g.away, g.kick,
      wf.home_n as raw_hn,wf.away_n as raw_an,$after$, 1, false),
  ($sig$public.sc_bot_possibles(uuid)$sig$, $before$    where b.poisson_window = 0 and b.model <> 'table_poisson_v1'
      and g.status$before$, $after$    where b.poisson_window = 0
      and g.status$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$             when r.engine = 'table_poisson_v1' then jsonb_build_object('table_poisson',src.table_result,'model_observed_at',p_as_of)
             when r.engine = 'consensus_v1' then$before$, $after$             when r.engine = 'consensus_v1' then$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$((g.win=0 and m.hn>=4 and m.an>=4) or (g.win>0 and m.hn=g.win and m.an=g.win))$before$, $after$m.hn = g.win and m.an = g.win$after$, 2, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$      ('force_poisson_v1',       g.force_probs,     g.home_n,       g.away_n),
      ('table_poisson_v1',       g.table_result->'probabilities',(g.table_result->>'home_n')::int,(g.table_result->>'away_n')::int),$before$, $after$      ('force_poisson_v1',       g.force_probs,     g.home_n,       g.away_n),$after$, 2, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$    left join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick,
      case when exists (select 1 from public.sc_bots old_bot where old_bot.deleted_at is null and old_bot.poisson_window=w.win and old_bot.model<>'table_poisson_v1' and g.lid=any(old_bot.leagues)) then w.win else 0 end, p_as_of) wf on true
    left join table_inputs t on t.lid=g.lid and t.season=g.season and t.win=w.win
    where g.status = 'NS'
      and (wf.home_n is not null or t.stats is not null)$before$, $after$    cross join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick, w.win, p_as_of) wf
    where g.status = 'NS'$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$  table_leagues as materialized (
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
      case when t.stats is not null then scanner.table_poisson_prediction(t.stats,g.h,g.a,w.win) end as table_result$before$, $after$  fixtures as materialized (
    select g.id, g.lid, g.season, g.h, g.a, g.kick, w.win, wf.*$after$, 1, false),
  ($sig$scanner.scan_poisson_windows(timestamptz)$sig$, $before$(b.poisson_window in (5, 10, 15) or b.model = 'table_poisson_v1')$before$, $after$b.poisson_window in (5, 10, 15)$after$, 4, false),
  ($sig$scanner.model_history_key(text,integer)$sig$, $before$       'force_poisson_v1',
       'table_poisson_v1',$before$, $after$       'force_poisson_v1',$after$, 1, false)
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
do $constraints$
declare c text; ddl text; before_text text:=$m$'force_poisson_v1'::text, 'table_poisson_v1'::text$m$; after_text text:=$m$'force_poisson_v1'::text$m$;
begin
 for c in select unnest(array['sc_bots_model_check','sc_bots_poisson_window_check']) loop
  select pg_get_constraintdef(oid) into strict ddl from pg_constraint where conrelid='public.sc_bots'::regclass and conname=c and contype='c';
  if cardinality(string_to_array(ddl,before_text))<>2 then raise exception 'Unexpected constraint %',c; end if;
  execute format('alter table public.sc_bots drop constraint %I, add constraint %I %s',c,c,replace(ddl,before_text,after_text));
 end loop;
end $constraints$;

drop function scanner.table_poisson_prediction(jsonb,integer,integer,integer);
drop function scanner.table_poisson_markets(float8,float8);
drop function scanner.table_poisson_stats(integer,integer,integer,timestamptz);
drop function scanner.table_poisson_all_stats(integer,integer,integer[],timestamptz);
notify pgrst,'reload schema';
commit;
