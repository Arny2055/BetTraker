-- #56: exact archive coverage and frozen-frequency parity after #53.
-- No data updates, tables, indexes, grants or timeout changes.
-- Retain targeted/materialized R2 row unpacking from #53; exact coverage takes
-- precedence over independent minima. For a selected house, prefilter R2 blocks
-- by matching kickoff before unpacking and preserve the old join predicates.
create or replace function scanner.archive_start_for(p_model text, p_house text default null)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  mh_min timestamptz;
  r2_min timestamptz;
begin
  if p_house is null then
    select min(h.observed) into mh_min
    from scanner.market_history h where h.model = p_model;
    if to_regclass('scanner.r2_blocks') is not null then
      execute $q$
        select min(h.observed)
        from scanner.r2_blocks b
        cross join lateral json_to_recordset(b.payload::json) h(observed timestamptz)
        where b.model = $1
      $q$ into r2_min using p_model;
    end if;
  else
    select min(h.observed) into mh_min
    from scanner.market_history h
    join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
    where h.model=p_model and (s.book_prices->p_house) ? h.market;
    if to_regclass('scanner.r2_blocks') is not null then
      execute $q$
        select min(h.observed)
        from scanner.r2_blocks b
        cross join lateral json_to_recordset(b.payload::json) h(
          fid integer, seen timestamptz, observed timestamptz, market text
        )
        where b.model=$1
          and exists (select 1 from scanner.odds_checks s
            where s.kickoff=b.kick and s.book_prices ? $2)
          and exists (select 1 from scanner.odds_checks s
            where s.fid=h.fid and s.kickoff=b.kick and s.finished=h.seen
              and (s.book_prices->$2) ? h.market)
      $q$ into r2_min using p_model,p_house;
    end if;
  end if;
  return least(mh_min,r2_min);
end
$$;
revoke all on function scanner.archive_start_for(text, text) from public, anon, authenticated;

-- A permitted reader must see the frozen archived snapshot even without rules;
-- never substitute a later/other odds capture for a missing historical snapshot.
do $patch$
declare
  ddl text := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
  old_arg text := $old$b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb$old$;
  new_arg text := $new$can_frequency or b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb$new$;
  old_rows text := $old$to_jsonb(p)||case when can_frequency and p.frequency_snapshot is null then jsonb_build_object('frequency_snapshot',(select s.frequency_snapshot from scanner.odds_checks s where s.fid=p.fid and s.kickoff=p.kick and s.finished=p.seen and s.error is null limit 1)) else '{}'::jsonb end||jsonb_build_object('movement',$old$;
  new_rows text := $new$to_jsonb(p)||jsonb_build_object('movement',$new$;
begin
  if strpos(ddl,'scanner.archive_start_for(b.model,house)')=0 then
    raise exception 'Unexpected archive coverage predecessor; apply #53 first';
  end if;
  if strpos(ddl,'scanner.r2_history_for_kicks(')>0 then
    if strpos(ddl,new_arg)=0 then
      if (length(ddl)-length(replace(ddl,old_arg,'')))/length(old_arg)<>1
        or (length(ddl)-length(replace(ddl,old_rows,'')))/length(old_rows)<>1 then
        raise exception 'Unexpected R2 backtest predecessor';
      end if;
      execute replace(replace(ddl,old_arg,new_arg),old_rows,new_rows);
    elsif strpos(ddl,old_rows)>0 or strpos(ddl,new_rows)=0 then
      raise exception 'Inconsistent R2 backtest patch';
    end if;
  end if;
end $patch$;
notify pgrst, 'reload schema';
