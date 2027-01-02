-- #148, disposable PG17. Compare the complete JSONB payload before/after and after rollback.
\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts=on;
\ir fixtures/backtest-lazy-predecessor.sql

select set_config('test.uid','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
select set_config('test.access','on',true);

insert into public.sc_games
select i, 1+i%2, '2026-01-12 15:00:00+00'::timestamptz + i*interval '1 minute',
  'Synthetic local '||i,'Synthetic visit '||i, i%4, i%3, 'FT'
from generate_series(1,64) i;

insert into scanner.odds_checks(fid,kickoff,finished,error,provider_checked,provider_updated_at,book_prices,model_snapshot,quotes,minutes_before,requested,target)
select id,kick,kick - m*interval '1 minute',null,kick - m*interval '1 minute',kick - m*interval '1 minute',
  jsonb_build_object('A',jsonb_build_object('O',case when m=60 then 2 else 1.9 end,'U',1.8,'Y',case when m=60 then 2.1 else 2 end,'N',1.7)),
  '{"home_n":4,"away_n":4}', '[]',m,kick - m*interval '1 minute',kick - m*interval '1 minute'
from public.sc_games cross join unnest(array[60,5]) m;
insert into scanner.bt_results
select id,kick,hg,ag,kick+interval '2 hours','provider' from public.sc_games;

-- Four actual windows, two selections, one pure-frequency model, mixed local/archive
-- and overlapping copies. Some snapshots absent, others nested with exact decimals.
create temp table all_history as
select g.id fid,g.lid,g.kick,g.kick-interval '1 hour' observed,g.kick-interval '1 hour' seen,
  1 slot,m.market,0.63::numeric prob,1.8::numeric lo,2.1::numeric hi,2 cnt,'A'::text book,
  case m.market when 'O' then 2::numeric else 2.1::numeric end price,true in_window,
  greatest(w.form_window,4)::bigint home_n,greatest(w.form_window,4)::bigint away_n,
  case when g.id%9=0 then null else jsonb_build_object('version',2,'allow',case when g.id%2=0 then 'yes' else 'no' end,
     'nested',jsonb_build_object('x',7,'other',jsonb_build_array(null,1.250,'value','áéí')), 'raw',repeat('a',5000)) end frequency_snapshot,
  scanner.model_history_key(w.model,w.form_window) model
from public.sc_games g
cross join (values ('cmp_poisson_v1',0),('cmp_poisson_v1',5),('cmp_poisson_v1',10),('cmp_poisson_v1',15),('frequency_pure_v1',0)) w(model,form_window)
cross join (values ('O'),('Y')) m(market);

insert into scanner.market_history
select * from all_history where fid%2=0 or fid%11=0;
insert into scanner.r2_blocks
select date_trunc('hour',observed),model,kick,jsonb_agg(to_jsonb(h) order by observed,fid,market)::text
from all_history h where fid%2=1 or fid%11=0 group by 1,2,3;

-- Contrasts not eligible for results: wrong schedule slot, stale seen, post-kick
-- and wrong window. Same matching keys are retained for exact archive coverage.
insert into scanner.r2_blocks(t,model,kick,payload)
select date_trunc('hour',observed)-interval '1 hour',model,kick,
jsonb_build_array(to_jsonb(h)||jsonb_build_object('seen',observed-interval '7 hours'),
 to_jsonb(h)||jsonb_build_object('observed',kick),
 to_jsonb(h)||jsonb_build_object('slot',99),
 to_jsonb(h)||jsonb_build_object('home_n',0,'away_n',0))::text
from all_history h where fid=3 and market='O';

insert into public.sc_bots(id,owner,model,leagues,markets,poisson_window,frequency_rules)
select ('bbbbbbbb-bbbb-4bbb-8bbb-'||lpad(i::text,12,'0'))::uuid,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 model,array[1,2],array['O','Y'],w,case when rules then '{"O":{"rule":"synthetic"} }'::jsonb else '{}'::jsonb end
from (values (1,'cmp_poisson_v1',0,false),(2,'cmp_poisson_v1',5,false),
 (3,'cmp_poisson_v1',10,false),(4,'cmp_poisson_v1',15,false),
 (5,'cmp_poisson_v1',0,true),(6,'cmp_poisson_v1',5,true),
 (7,'cmp_poisson_v1',10,true),(8,'cmp_poisson_v1',15,true),(9,'frequency_pure_v1',0,false)) v(i,model,w,rules);

create temp table cases as
select id, h.house, p.page, a.access
from public.sc_bots b cross join (values (''::text),('A'::text)) h(house)
cross join (values(0),(1),(2)) p(page)
cross join (values ('on'),('off')) a(access)
where a.access='on' or (b.frequency_rules='{}'::jsonb and b.model<>'frequency_pure_v1');

create temp table before_output(id uuid,house text,page integer,access text,value jsonb);
do $$ declare c record; v jsonb;
begin
 for c in select * from cases loop
  perform set_config('test.access',c.access,true);
  v:=public.sc_backtest_prices(c.id,'2026-01-12','2026-01-12',c.house,c.page);
  insert into before_output values(c.id,c.house,c.page,c.access,v);
 end loop;
 assert exists(select from before_output where (value->>'total')::integer>=100 and jsonb_array_length(value->'rows')=50 and page=1),'multiple pages actually exercised';
 assert exists(select from before_output where (value->>'clv_n')::integer>0),'CLV actually exercised';
 assert exists(select from before_output where (value->>'total')::integer<128 and (value->>'total')::integer>0),'frequency/pure snapshots actually exercised';
 assert exists(select from before_output where access='on' and jsonb_path_exists(value,'$.rows[*].frequency_snapshot.nested')),'page snapshots actually exercised';
 assert exists(select from before_output where access='off' and not jsonb_path_exists(value,'$.rows[*].frequency_snapshot.nested')),'permission branch actually exercised';
end $$;
create temp table before_rpc as
select pg_get_functiondef(oid) def,proacl,proconfig,proowner,prosecdef,provolatile
from pg_proc where oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure;

\ir ../docs/proposals/backtest-lazy-frequency.sql
-- Applying the exact artifact twice is an idempotent no-op.
\ir ../docs/proposals/backtest-lazy-frequency.sql

do $$ declare c record; v jsonb;
begin
 assert not has_function_privilege('anon','scanner.r2_history_for_kicks_raw(text,text[],timestamptz[],boolean)','execute');
 assert not has_function_privilege('authenticated','scanner.r2_history_for_kicks_raw(text,text[],timestamptz[],boolean)','execute');
 assert not exists(select 1 from before_rpc b,pg_proc p where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure and
   (b.proacl is distinct from p.proacl or b.proconfig is distinct from p.proconfig or b.proowner is distinct from p.proowner or b.prosecdef is distinct from p.prosecdef or b.provolatile is distinct from p.provolatile));
 for c in select * from before_output loop
  perform set_config('test.access',c.access,true);
  v:=public.sc_backtest_prices(c.id,'2026-01-12','2026-01-12',c.house,c.page);
  assert v is not distinct from c.value, format('Full result differs for synthetic bot %s page %s house %s access %s',c.id,c.page,c.house,c.access);
 end loop;
 perform set_config('test.uid','cccccccc-cccc-4ccc-8ccc-cccccccccccc',true);
 begin
  perform public.sc_backtest_prices((select id from public.sc_bots limit 1),'2026-01-12','2026-01-12','',0);
  raise exception 'Cross-account backtest unexpectedly allowed';
 exception when raise_exception then
  if sqlerrm<>'Bot no disponible' then raise; end if;
 end;
 perform set_config('test.uid','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
end $$;

-- Compare the original and lazy readers over a synthetic corpus, including
-- duplicate kicks, missing snapshots and excluded temporal rows. Casting the
-- lazy snapshot to JSONB must reproduce the old reader byte-for-byte as JSONB.
do $$ declare k timestamptz[]; a jsonb; b jsonb; t0 timestamptz; eager_ms numeric; lazy_ms numeric;
begin
 select array_agg(kick) into k from public.sc_games;
 t0:=clock_timestamp();
 select jsonb_agg(to_jsonb(r) order by to_jsonb(r)::text) into a
 from scanner.r2_history_for_kicks('cmp_poisson_v1',array['O','Y'],k||k,true) r;
 eager_ms:=extract(epoch from clock_timestamp()-t0)*1000;
 t0:=clock_timestamp();
 select jsonb_agg(to_jsonb(r) order by to_jsonb(r)::text) into b
 from scanner.r2_history_for_kicks_raw('cmp_poisson_v1',array['O','Y'],k||k,true) r;
 lazy_ms:=extract(epoch from clock_timestamp()-t0)*1000;
 assert a is not distinct from b, 'reader multisets differ';
 assert not exists(select from scanner.r2_history_for_kicks_raw('cmp_poisson_v1',array['O','Y'],k,false) where frequency_snapshot is not null);
 assert not exists(select from scanner.r2_history_for_kicks_raw('cmp_poisson_v1',array['O','Y'],'{}'::timestamptz[],true));
 raise notice 'Synthetic exact-normalization timing only: eager % ms, lazy % ms; not a production benchmark',round(eager_ms,2),round(lazy_ms,2);
end $$;

-- #148 follow-up: change only the RPC's timeout, after the lazy-reader patch.
-- Compare every other catalog field (including implementation, ACL and owner).
create temp table before_timeout as
select to_jsonb(p) - 'proconfig' invariant, p.proconfig
from pg_proc p where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure;
\ir ../docs/proposals/backtest-timeout-one-minute.sql
\ir ../docs/proposals/backtest-timeout-one-minute.sql

do $$ declare c record; v jsonb;
begin
 assert exists(select from before_timeout b, pg_proc p
   where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure
   and b.invariant=to_jsonb(p)-'proconfig'
   and 'statement_timeout=25s'=any(b.proconfig)
   and p.proconfig=array_replace(b.proconfig,'statement_timeout=25s','statement_timeout=60s')),
   'only the function timeout may change';
 assert not has_function_privilege('anon','public.sc_backtest_prices(uuid,date,date,text,integer)','execute');
 for c in select distinct on (id) * from before_output where access='on' and house='A' and page=1 order by id loop
  perform set_config('test.access',c.access,true);
  v:=public.sc_backtest_prices(c.id,'2026-01-12','2026-01-12',c.house,c.page);
  assert v is not distinct from c.value,'timeout adjustment changed the result';
 end loop;
end $$;
\ir ../docs/proposals/backtest-timeout-one-minute-rollback.sql
do $$ begin
 assert exists(select from before_timeout b, pg_proc p
   where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure
   and b.invariant=to_jsonb(p)-'proconfig' and p.proconfig=b.proconfig),
   'timeout rollback must restore exact catalog fields';
end $$;

\ir ../docs/proposals/backtest-lazy-frequency-rollback.sql
do $$ declare c record; v jsonb;
begin
 assert to_regprocedure('scanner.r2_history_for_kicks_raw(text,text[],timestamptz[],boolean)') is null;
 assert not exists(select 1 from before_rpc b,pg_proc p where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure and
   (b.def is distinct from pg_get_functiondef(p.oid) or b.proacl is distinct from p.proacl or b.proconfig is distinct from p.proconfig or b.proowner is distinct from p.proowner or b.prosecdef is distinct from p.prosecdef or b.provolatile is distinct from p.provolatile));
 for c in select * from before_output loop
  perform set_config('test.access',c.access,true);
  v:=public.sc_backtest_prices(c.id,'2026-01-12','2026-01-12',c.house,c.page);
  assert v is not distinct from c.value,'rollback changed complete result';
 end loop;
end $$;
-- #151: exercise the *actual* scope migration on the disposable fixture.
-- Only scanner/access dependencies unrelated to this RPC are placeholder
-- functions; their patch markers are comments, and they are never invoked.
drop function scanner.bt_scope_status(public.sc_bots);
create function scanner.scan() returns void language plpgsql as $scope_fixture$
begin
 /* and market=any(b.markets)
where (b.scan_mode='continuous48' */
 return;
end $scope_fixture$;
create function scanner.bot_access_ok(b public.sc_bots) returns boolean language plpgsql as $scope_fixture$
begin
 /* and (cardinality(b.muted_leagues)=0 or scanner.has_access(b.owner,'league_mutes')) */
 return true;
end $scope_fixture$;
create table scanner.alerts(bot uuid,fid integer,market text,state text);
-- The fixture has a mirrored scope-output stanza; remove it before replaying
-- the original migration, which installs the actual stanza and scope RPC.
do $scope_fixture$ declare ddl text:=pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
 marker text:=$old$if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;
$old$;
begin
 assert (length(ddl)-length(replace(ddl,marker,'')))/length(marker)=1, 'fixture marker must match once';
 execute replace(ddl,marker,'');
end $scope_fixture$;
\ir ../supabase/migrations/20261222181803_backtest_league_market_scope.sql
-- Reproduce the deployed predecessor limits (not a production benchmark).
\ir ../docs/proposals/backtest-timeout-one-minute.sql
alter function public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)
 set statement_timeout to '30s';
create temp table before_scope_timeout as
select to_jsonb(p)-'proconfig' invariant,p.proconfig
from pg_proc p where p.oid='public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)'::regprocedure;
create temp table before_scope_backtest as
select to_jsonb(p) invariant from pg_proc p where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure;
select set_config('test.uid','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
select set_config('test.access','on',true);
create temp table scope_check as
select id,to_jsonb(b) base,public.sc_backtest_prices(id,'2026-01-12','2026-01-12','A',0) report
from public.sc_bots b where model='cmp_poisson_v1' and poisson_window=0 and frequency_rules='{}'::jsonb;
create temp table scope_pick as
select c.id,c.base,c.report,jsonb_build_array(jsonb_build_object('lid',s.lid,'market',s.market)) selected
from scope_check c cross join lateral (
 select (v->>1)::int lid,v->>2 market
 from jsonb_array_elements(c.report->'series') v group by 1,2
 having sum((v->>3)::numeric)>0 order by 1,2 limit 1
) s;
do $scope_fixture$ declare c record; saved jsonb; reset jsonb;
begin
 select * into strict c from scope_pick;
 assert c.report->'league_scope'->>'revision'='0','expected empty scope';
 saved:=public.sc_bt_league_scope(c.id,'apply','2026-01-12','2026-01-12','A',c.report->>'league_snapshot',c.report->'league_scope'->>'signature',0,c.selected,1,0);
 assert saved->>'revision'='1' and saved->'selection' is not null,'baseline must save';
 perform set_config('test.scope_saved',(saved-'revision'-'updated_at')::text,true);
 reset:=public.sc_bt_league_scope(c.id,'reset',expected_revision=>1);
 assert reset->>'revision'='2' and reset->'selection'='null'::jsonb;
end $scope_fixture$;
\ir ../docs/proposals/league-scope-timeout-one-minute.sql
\ir ../docs/proposals/league-scope-timeout-one-minute.sql
do $scope_fixture$ declare c record; saved jsonb; current_status jsonb;
begin
 assert exists(select from before_scope_timeout b,pg_proc p where p.oid='public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)'::regprocedure
   and b.invariant=to_jsonb(p)-'proconfig' and 'statement_timeout=30s'=any(b.proconfig)
   and p.proconfig=array_replace(b.proconfig,'statement_timeout=30s','statement_timeout=60s')),
   'only scope RPC timeout may change';
 assert exists(select from before_scope_backtest b,pg_proc p where p.oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure and b.invariant=to_jsonb(p));
 assert not has_function_privilege('anon','public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)','execute');
 assert has_function_privilege('authenticated','public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)','execute');
 select * into strict c from scope_pick;
 -- Neither another account nor a stale report may save anything.
 perform set_config('test.uid','cccccccc-cccc-4ccc-8ccc-cccccccccccc',true);
 begin
  perform public.sc_bt_league_scope(c.id,'get');
  raise exception 'cross-account access allowed';
 exception when insufficient_privilege then null; end;
 perform set_config('test.uid','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
 begin
  perform public.sc_bt_league_scope(c.id,'apply','2026-01-12','2026-01-12','A','stale',c.report->'league_scope'->>'signature',2,c.selected,1,0);
  raise exception 'stale snapshot allowed';
 exception when raise_exception then
  if sqlerrm<>'Los datos del backtesting cambiaron. Ejecuta de nuevo la simulación.' then raise; end if;
 end;
 current_status:=public.sc_bt_league_scope(c.id,'get');
 assert current_status->>'revision'='2' and current_status->'selection'='null'::jsonb;
 saved:=public.sc_bt_league_scope(c.id,'apply','2026-01-12','2026-01-12','A',c.report->>'league_snapshot',c.report->'league_scope'->>'signature',2,c.selected,1,0);
 assert saved->>'revision'='3' and saved-'revision'-'updated_at'=current_setting('test.scope_saved')::jsonb,'saved selection and evidence must match baseline';
 assert (select to_jsonb(b)=c.base from public.sc_bots b where b.id=c.id),'base bot must not change';
end $scope_fixture$;
\ir ../docs/proposals/league-scope-timeout-one-minute-rollback.sql
do $scope_fixture$ begin
 assert exists(select from before_scope_timeout b,pg_proc p where p.oid='public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)'::regprocedure
   and b.invariant=to_jsonb(p)-'proconfig' and p.proconfig=b.proconfig),'rollback must exactly restore catalog';
end $scope_fixture$;

rollback;
\echo PASS #151: scope timeout, exact catalog/ACL/save parity, stale snapshot, owner isolation, rollback
\echo PASS #148: exact full JSONB parity, archive/local overlap, four windows, frequency rules, pagination, CLV, ACL, isolation, scoped timeout, rollback
