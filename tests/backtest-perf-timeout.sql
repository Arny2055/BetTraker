-- #53/#56 behavioral regression. PG17 disposable DB only.
begin;

-- The seeded replay lacks some production archive DDL; create the minimal
-- identical record layout for synthetic R2 data, rolled back below.
alter table scanner.market_history add column if not exists home_n bigint, add column if not exists away_n bigint;
alter table scanner.odds_checks add column if not exists book_prices jsonb;
create table if not exists scanner.r2_blocks(t timestamptz, model text, kick timestamptz, payload text);

do $$
declare
  k timestamptz := date_trunc('hour',now()) - interval '1 day';
  t1 timestamptz := k - interval '4 hours';
  t2 timestamptz := k - interval '3 hours';
  t3 timestamptz := k - interval '2 hours';
  m text := 'geo_poisson_v1';
  house text := 'synthetic-house-56';
  other_house text := 'synthetic-no-match-56';
  frozen jsonb := '{"version":2,"at":"2020-01-01T00:00:00Z"}';
  r jsonb;
  v timestamptz;
begin
  assert not has_function_privilege('anon','scanner.archive_start_for(text,text)','EXECUTE');
  assert not has_function_privilege('authenticated','scanner.archive_start_for(text,text)','EXECUTE');
  assert not has_function_privilege('anon','scanner.r2_history_for_kicks(text,text[],timestamptz[],boolean)','EXECUTE');
  assert not has_function_privilege('authenticated','scanner.r2_history_for_kicks(text,text[],timestamptz[],boolean)','EXECUTE');
  assert 'statement_timeout=25s'=any((select proconfig from pg_proc where oid='public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure)::text[]);

  insert into public.sc_leagues(id,name,country,season,rank,active,loaded)
  values(39,'Test League','Test',2026,1,true,now()) on conflict(id) do nothing;
  insert into public.sc_games(id,lid,season,kick,status,h,a,home,away,hg,ag)
  values (-9961,39,2026,k,'FT',-1,-2,'A','B',2,1),
         (-9962,39,2026,k,'FT',-1,-2,'C','D',2,1),
         (-9963,39,2026,k,'FT',-1,-2,'E','F',1,1);
  insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,frequency_snapshot,home_n,away_n)
  values (-9961,39,k,'O',2,'BookA',t1,0.6,1.8,2,2,t1,60,true,m,frozen,4,4),
         (-9962,39,k,'O',2,'BookA',t3,0.6,1.8,2,2,t3,60,true,m,null,4,4);
  insert into scanner.odds_checks(fid,kickoff,minutes_before,target,requested,finished,error,quotes,book_prices)
  values (-9961,k,60,t1,t1,t1,null,'[]',jsonb_build_object(house,jsonb_build_object('U',2),other_house,jsonb_build_object('Y',2))),
         (-9962,k,60,t3,t3,t3,null,'[]',jsonb_build_object(house,jsonb_build_object('O',2))),
         (-9963,k,60,t2,t2,t2,null,'[]',jsonb_build_object(house,jsonb_build_object('O',2)));
  -- Local model's first hour is NOT a matching bookmaker/market observation.
  assert scanner.archive_start_for(m,house)=t3, 'local exact matching';
  assert scanner.archive_start_for(m,other_house) is null, 'independent minima are not coverage';
  assert scanner.archive_start_for('no-such-model-56',house) is null;

  select to_jsonb(h) into r from scanner.market_history h where h.fid=-9961;
  -- Archived row with an earlier valid house capture; overlapping hot row,
  -- stale quote, post-kick observation, wrong market, other model and other kick.
  insert into scanner.r2_blocks(t,model,kick,payload) values
    (t1,m,k,jsonb_build_array(r,r||jsonb_build_object('fid',-9963,'seen',t2,'observed',t2),
      r||jsonb_build_object('fid',-9971,'seen',t1-interval '7 hours'),
      r||jsonb_build_object('fid',-9972,'observed',k),
      r||jsonb_build_object('fid',-9973,'market','U'))::text),
    (t1,'synthetic-other-model-56',k,jsonb_build_array(r)::text),
    (t1,m,k+interval '1 day',jsonb_build_array(r)::text);
  assert scanner.archive_start_for(m,house)=t2, 'archived exact matching';
  assert scanner.archive_start_for(m,other_house) is null;
  assert scanner.archive_start_for(m,null) is not distinct from (
    select min(observed) from (
      select h.observed from scanner.market_history h where h.model=m
      union all select h.observed from scanner.r2_blocks b cross join lateral
      json_to_recordset(b.payload::json) h(observed timestamptz) where b.model=m
    ) q), 'no-house exact union minimum';

  -- Compare complete row multisets (including overlapping rows), not just count.
  assert not exists (
    with expected as (
      select h.fid,h.lid,b.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.in_window,h.home_n,h.away_n,h.frequency_snapshot
      from scanner.r2_blocks b cross join lateral json_populate_recordset(null::scanner.market_history,b.payload::json) h
      where b.model=m and b.kick=k and h.market='O'
        and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<b.kick
    ), actual as (select * from scanner.r2_history_for_kicks(m,array['O'],array[k,k],true))
    (select * from expected except all select * from actual)
    union all (select * from actual except all select * from expected)
  ), 'R2 full row parity with reference, including repeated kicks';
  assert (select count(*) from scanner.r2_history_for_kicks(m,array['O'],array[k],true))=2;
  assert (select frequency_snapshot from scanner.r2_history_for_kicks(m,array['O'],array[k],true) where fid=-9961)=frozen;
  assert not exists(select 1 from scanner.r2_history_for_kicks(m,array['O'],array[k],false) where frequency_snapshot is not null);
  assert not exists(select 1 from scanner.r2_history_for_kicks(m,array['O'],'{}'::timestamptz[],true));
  assert (select count(*) from (
    select h.fid from scanner.market_history h where h.fid=-9961
    union all select x.fid from scanner.r2_history_for_kicks(m,array['O'],array[k],true) x where x.fid=-9961
  ) overlap_rows)=2, 'preserve UNION ALL overlap semantics';
end $$;

rollback;
