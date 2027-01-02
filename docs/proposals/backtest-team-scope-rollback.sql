-- Issue #154: Idempotent rollback for Backtesting profitable teams filter (Fase A).
-- Removes only the team-scope extension; preserves scanner.bt_league_scope, sc_bots, sc_picks,
-- existing permissions, and all historical records intact.

begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

create function pg_temp.ts_unpatch(sig regprocedure, patched_text text, original_text text) returns void
language plpgsql set search_path = '' as $$
declare d text;
begin
  if to_regprocedure(sig::text) is null then
    return;
  end if;
  d := pg_get_functiondef(sig);
  if position(patched_text in d) = 0 then
    return;
  end if;
  if (length(d) - length(replace(d, patched_text, ''))) / length(patched_text) <> 1 then
    raise exception 'Unexpected function version while rolling back %', sig;
  end if;
  execute replace(d, patched_text, original_text);
end $$;

-- 1. Restore canonical enforcement functions.
select pg_temp.ts_unpatch(
  'public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)',
  $new$update scanner.alerts a set state='expired' from public.sc_games g where a.bot=target and a.state='queued' and g.id=a.fid and not scanner.bt_team_scope_match(b,g.lid,a.market,g.h,g.a);
 get diagnostics paused_team_alerts=row_count;
 paused_alerts:=paused_alerts+paused_team_alerts;
 return scanner.bt_scope_status(b)||jsonb_build_object('expired_unsent',paused_alerts);$new$,
  $old$return scanner.bt_scope_status(b)||jsonb_build_object('expired_unsent',paused_alerts);$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)',
  $new$paused_alerts int:=0; paused_team_alerts int:=0;$new$,
  $old$paused_alerts int:=0;$old$
);

select pg_temp.ts_unpatch(
  'public.sc_telegram(text,text,bigint,bigint,integer)',
  $new$update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and not scanner.bt_team_scope_match(b,g.lid,a.market,g.h,g.a);$new$,
  $old$update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);$old$
);

select pg_temp.ts_unpatch(
  'scanner.filter_league_queue()',
  $new$(g.lid=any(b.muted_leagues) or scanner.yield_silent(b,g.lid,new.model) or not scanner.bt_team_scope_match(b,g.lid,new.market,g.h,g.a))$new$,
  $old$(g.lid=any(b.muted_leagues) or scanner.yield_silent(b,g.lid,new.model))$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bot_possibles(uuid)',
  $new$and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and scanner.bt_team_scope_match(b, r.lid, r.market, r.h, r.a)$new$,
  $old$and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bot_possibles(uuid)',
  $new$select g.id, g.lid, g.h, g.a, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot$new$,
  $old$select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bot_possibles(uuid)',
  $new$select g.id, g.lid, g.h, g.a, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot$new$,
  $old$select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bot_possibles(uuid)',
  $new$select id,lid,h,a,home,away,kick,hn,an,model_probs from boards_window$new$,
  $old$select id,lid,home,away,kick,hn,an,model_probs from boards_window$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bot_possibles(uuid)',
  $new$select g.id, g.lid, g.h, g.a, g.home, g.away, g.kick,
      case when b.model='table_poisson_v1'$new$,
  $old$select g.id, g.lid, g.home, g.away, g.kick,
      case when b.model='table_poisson_v1'$old$
);

select pg_temp.ts_unpatch(
  'public.sc_bot_possibles(uuid)',
  $new$select g.id, g.lid, g.h, g.a, g.home, g.away, g.kick, g.hn, g.an,$new$,
  $old$select g.id, g.lid, g.home, g.away, g.kick, g.hn, g.an,$old$
);

select pg_temp.ts_unpatch(
  'scanner.scan_poisson_windows(timestamp with time zone)',
  $new$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and scanner.bt_team_scope_match(b, r.lid, r.market, src.h, src.a)$new$,
  $old$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))$old$
);

select pg_temp.ts_unpatch(
  'scanner.scan()',
  $new$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))
and scanner.bt_team_scope_match(b,r.lid,r.market,src.h,src.a)$new$,
  $old$where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))$old$
);

select pg_temp.ts_unpatch(
  'scanner.scan()',
  $new$select id,lid,h,a,kick,probs,$new$,
  $old$select id,lid,kick,probs,$old$
);

-- 2. Restore public.sc_backtest_prices.
select pg_temp.ts_unpatch(
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  $new$if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;
if can_team_scope then
 output:=output||jsonb_build_object('team_scope',scanner.bt_team_scope_status(b),'team_report',(
  with ls as (
   select selection,revision from scanner.bt_league_scope where bot=b.id
  ),
  raw_series as (
   select (v->>0)::int as fid,(v->>1)::int as lid,v->>2 as market,(v->>3)::numeric as profit,
     (v->>5)::double precision as kick_epoch
   from jsonb_array_elements(output->'series') v
  ),
  scoped as materialized (
   select rs.fid,rs.lid,rs.market,rs.profit,g.kick,rs.kick_epoch,g.season,g.h,g.a,g.home,g.away
   from raw_series rs
   join ls on ls.selection is not null
   left join public.sc_games g on g.id=rs.fid and g.lid=rs.lid and abs(extract(epoch from g.kick)-rs.kick_epoch)<1
   where rs.lid=any(b.leagues) and rs.market=any(b.markets)
     and coalesce((ls.selection->rs.market) @> to_jsonb(array[rs.lid]),false)
  ),
  resolved as materialized (
   select s.* from scoped s
   where s.h is not null and s.h>0 and s.a is not null and s.a>0 and s.h<>s.a
  ),
  sig_arr as (
   select coalesce(jsonb_agg(jsonb_build_array(s.fid,s.lid,s.market,s.h,s.a,s.profit,s.kick_epoch)
     order by s.kick_epoch,s.fid,s.market),'[]'::jsonb) as items
   from resolved s
  ),
  attributed as (
   select s.fid,s.lid,s.market,s.season,s.kick_epoch,s.profit,'home'::text as side,s.h as team_id,coalesce(nullif(btrim(s.home),''),'Equipo '||s.h::text) as team_name
   from resolved s
   union all
   select s.fid,s.lid,s.market,s.season,s.kick_epoch,s.profit,'away'::text as side,s.a as team_id,coalesce(nullif(btrim(s.away),''),'Equipo '||s.a::text) as team_name
   from resolved s
  ),
  grouped as (
   select
     a.lid,a.market,a.team_id,a.side,
     (array_agg(a.team_name order by a.kick_epoch desc,a.fid desc))[1] as team_name,
     coalesce((select jsonb_agg(distinct sv order by sv) from unnest(array_agg(a.season)) sv where sv is not null),'[]'::jsonb) as seasons,
     count(distinct a.fid)::int as matches,
     count(*)::int as signals,
     count(*) filter(where a.profit>0)::int as wins,
     count(*) filter(where a.profit<0)::int as losses,
     count(*) filter(where a.profit=0)::int as voids,
     coalesce(sum(a.profit),0)::numeric as net,
     coalesce(sum(a.profit),0)::numeric*b.stake as profit,
     round(100*coalesce(sum(a.profit),0)::numeric/nullif(count(*),0),4) as yield
   from attributed a
   group by a.lid,a.market,a.team_id,a.side
  )
  select jsonb_build_object(
   'has_league_scope',exists(select 1 from ls where selection is not null),
   'league_revision',coalesce((select revision from ls),0),
   'coverage',jsonb_build_object(
     'total_in_league_scope',(select count(*)::int from scoped),
     'resolved_signals',(select count(*)::int from resolved),
     'excluded_missing_id',(select count(*)::int from scoped)-(select count(*)::int from resolved),
     'seasons',coalesce((select jsonb_agg(distinct s.season order by s.season) from resolved s where s.season is not null),'[]'::jsonb)
   ),
   'groups',coalesce((select jsonb_agg(jsonb_build_object(
     'lid',g.lid,'market',g.market,'team_id',g.team_id,'side',g.side,'team_name',g.team_name,
     'seasons',g.seasons,'matches',g.matches,'signals',g.signals,'wins',g.wins,'losses',g.losses,'voids',g.voids,
     'net',g.net,'profit',g.profit,'yield',g.yield
   ) order by g.market,g.lid,g.yield desc,g.matches desc,g.team_id,g.side) from grouped g),'[]'::jsonb),
   'signals',(select items from sig_arr),
   'team_snapshot',md5((select items::text from sig_arr))
  )
 ));
end if;$new$,
  $old$if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;$old$
);

select pg_temp.ts_unpatch(
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  $new$can_leagues:=scanner.has_access(b.owner,'league_profit');can_team_scope:=can_leagues and scanner.has_access(b.owner,'league_mutes') and scanner.has_access(b.owner,'team_scope');$new$,
  $old$can_leagues:=scanner.has_access(b.owner,'league_profit');$old$
);

select pg_temp.ts_unpatch(
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  $new$declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean; can_team_scope boolean;$new$,
  $old$declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean;$old$
);

-- 3. Restore access-control functions.
select pg_temp.ts_unpatch(
  'scanner.bot_access_ok(public.sc_bots)',
  $new$and (scanner.has_access(b.owner,'ev_filter') or not exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled))
 and (not exists(select 1 from scanner.bt_team_scope ts where ts.bot=b.id and ts.enabled)
      or (scanner.has_access(b.owner,'team_scope') and scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))$new$,
  $old$and (scanner.has_access(b.owner,'ev_filter') or not exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled))$old$
);

select pg_temp.ts_unpatch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $new$ev_filter=excluded.ev_filter,team_scope=excluded.team_scope,revision=$new$,
  $old$ev_filter=excluded.ev_filter,revision=$old$
);

select pg_temp.ts_unpatch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $new$(permissions->>'ev_filter')::boolean,coalesce((permissions->>'team_scope')::boolean,coalesce((select a.team_scope from scanner.account_access a where a.account_id=target),false)),who)$new$,
  $old$(permissions->>'ev_filter')::boolean,who)$old$
);

select pg_temp.ts_unpatch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $new$insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,ev_filter,team_scope,updated_by)$new$,
  $old$insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,ev_filter,updated_by)$old$
);

select pg_temp.ts_unpatch(
  'public.sc_owner_permissions(uuid,bigint,jsonb)',
  $new$if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']) or exists(select 1 from jsonb_object_keys(permissions) ok where ok<>all(array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter','team_scope'])) or (permissions ? 'team_scope' and jsonb_typeof(permissions->'team_scope') is distinct from 'boolean') then raise exception 'Permisos inválidos';end if;$new$,
  $old$if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']) or (select count(*) from jsonb_object_keys(permissions))<>8 then raise exception 'Permisos inválidos';end if;$old$
);

select pg_temp.ts_unpatch(
  'scanner.account_access_json(uuid)',
  $new$'ev_filter',scanner.has_access($1,'ev_filter'),'team_scope',scanner.has_access($1,'team_scope'),'revision'$new$,
  $old$'ev_filter',scanner.has_access($1,'ev_filter'),'revision'$old$
);

select pg_temp.ts_unpatch(
  'scanner.has_access(uuid,text)',
  $new$'vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter','team_scope'$new$,
  $old$'vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter'$old$
);

-- 4. Drop team-scope RPC, helpers, table, and permission column.
drop function if exists public.sc_bt_team_scope(uuid,text,date,date,text,text,text,text,bigint,bigint,text,jsonb,integer,numeric,numeric);
drop function if exists scanner.bt_team_scope_match(public.sc_bots,integer,text,integer,integer);
drop function if exists scanner.bt_team_scope_status(public.sc_bots);
drop function if exists scanner.bt_team_rules_signature(public.sc_bots);
drop table if exists scanner.bt_team_scope;
alter table scanner.account_access drop column if exists team_scope;

drop function pg_temp.ts_unpatch(regprocedure, text, text);
notify pgrst, 'reload schema';
commit;
