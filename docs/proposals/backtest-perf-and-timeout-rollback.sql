-- Full rollback of #53 AND its #56 parity follow-up, not of unrelated migrations.
-- Run only after confirming the three prior RPCs had no function-scoped timeout
-- and taking a schema-only backup. Aborts on unexpected function text; use a transaction.
-- This restores the pre-#53 archive/observation/row expressions before dropping helpers.
do $patch$
declare
  ddl text := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
  old_archive_all text := $old$case when house is null then (select min(observed) from scanner.history_all where model=b.model) else (select min(h.observed) from scanner.history_all h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end$old$;
  old_archive_mh text := $old$case when house is null then (select min(observed) from scanner.market_history where model=b.model) else (select min(h.observed) from scanner.market_history h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end$old$;
  new_archive text := 'scanner.archive_start_for(b.model,house)';
  old_obs_header text := $old$with games as not materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.history_all h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)$old$;
  new_obs_header text := $new$with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), game_kicks as materialized (
select coalesce(array_agg(distinct kick),'{}'::timestamptz[]) as kicks from games
), r2_rows as materialized (
select * from scanner.r2_history_for_kicks(b.model,b.markets,(select kicks from game_kicks),b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb)
), history_src as (
select h.fid,h.lid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.in_window,h.home_n,h.away_n,h.frequency_snapshot,h.model
from games g join scanner.market_history h on h.fid=g.id and h.kick=g.kick and h.lid=g.lid and h.model=b.model and h.market=any(b.markets)
where h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
union all
select r.fid,r.lid,r.kick,r.observed,r.seen,r.slot,r.market,r.prob,r.lo,r.hi,r.cnt,r.book,r.price,r.in_window,r.home_n,r.away_n,r.frequency_snapshot,b.model as model
from r2_rows r join games g on g.id=r.fid and g.lid=r.lid and g.kick=r.kick
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from history_src h
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)$new$;
  old_rows_freq text := $old$to_jsonb(p)||jsonb_build_object('movement',$old$;
  new_rows_freq text := $new$to_jsonb(p)||case when can_frequency and p.frequency_snapshot is null then jsonb_build_object('frequency_snapshot',(select s.frequency_snapshot from scanner.odds_checks s where s.fid=p.fid and s.kickoff=p.kick and s.finished=p.seen and s.error is null limit 1)) else '{}'::jsonb end||jsonb_build_object('movement',$new$;
  corrected_obs_header text := replace(new_obs_header,$arg$b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb$arg$,$arg$can_frequency or b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb$arg$);
  has_r2 boolean := strpos(ddl,'scanner.r2_history_for_kicks(')>0;
begin
  if (length(ddl)-length(replace(ddl,new_archive,'')))/length(new_archive)<>1 then
    raise exception 'Unexpected archive expression; rollback refused';
  end if;
  if has_r2 then
    if (length(ddl)-length(replace(ddl,corrected_obs_header,'')))/length(corrected_obs_header)=1 then
      ddl := replace(ddl,corrected_obs_header,old_obs_header);
      if strpos(ddl,new_rows_freq)>0 or strpos(ddl,old_rows_freq)=0 then
        raise exception 'Unexpected corrected rows expression; rollback refused';
      end if;
    elsif (length(ddl)-length(replace(ddl,new_obs_header,'')))/length(new_obs_header)=1 then
      ddl := replace(ddl,new_obs_header,old_obs_header);
      if (length(ddl)-length(replace(ddl,new_rows_freq,'')))/length(new_rows_freq)<>1 then
        raise exception 'Unexpected original rows expression; rollback refused';
      end if;
      ddl := replace(ddl,new_rows_freq,old_rows_freq);
    else
      raise exception 'Unexpected R2 observation expression; rollback refused';
    end if;
    ddl := replace(ddl,new_archive,old_archive_all);
  else
    -- The isolated historical replay does not install the R2 view.
    -- Refuse an ambiguous archive variant rather than guessing.
    if strpos(ddl,'from scanner.history_all h')>0 or to_regclass('scanner.history_all') is not null then
      raise exception 'Unexpected mixed history variant; rollback refused';
    end if;
    ddl := replace(ddl,new_archive,old_archive_mh);
  end if;
  execute ddl;
end $patch$;

drop function scanner.archive_start_for(text,text);
drop function scanner.r2_history_for_kicks(text,text[],timestamptz[],boolean);

do $timeouts$
declare
  sig text;
begin
  foreach sig in array array[
    'public.sc_backtest_prices(uuid,date,date,text,integer)',
    'public.sc_compare_six(uuid,date,date,text)',
    'public.sc_compare_frequency(uuid,date,date,text)'
  ] loop
    if to_regprocedure(sig) is not null then
      execute format('alter function %s reset statement_timeout', sig);
    end if;
  end loop;
end $timeouts$;

notify pgrst, 'reload schema';

