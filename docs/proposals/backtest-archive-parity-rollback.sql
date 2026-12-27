-- Roll back #56 ONLY (restores #53 behavior, including its known coverage limitation).
-- Execute in a transaction following explicit owner authorization. No data writes.
create or replace function scanner.archive_start_for(p_model text, p_house text default null)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  mh_min timestamptz;
  r2_min timestamptz;
  model_min timestamptz;
  house_min timestamptz;
begin
  select min(observed) into mh_min
  from scanner.market_history
  where model = p_model;

  if to_regclass('scanner.r2_blocks') is not null then
    execute $q$
      select min(h.observed)
      from (
        select b.payload
        from scanner.r2_blocks b
        where b.model = $1
          and b.t = (select min(t) from scanner.r2_blocks where model = $1)
      ) b
      cross join lateral json_to_recordset(b.payload::json) as h(observed timestamptz)
    $q$ into r2_min using p_model;
  end if;

  model_min := least(mh_min, r2_min);
  if p_house is null then
    return model_min;
  end if;
  if model_min is null then
    return null;
  end if;

  select min(finished) into house_min
  from scanner.odds_checks
  where error is null
    and finished is not null
    and book_prices is not null
    and book_prices ? p_house;

  if house_min is null then
    return null;
  end if;
  return greatest(model_min, house_min);
end
$$;
revoke all on function scanner.archive_start_for(text, text) from public, anon, authenticated;


do $patch$
declare
  ddl text := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
  old_arg text := $old$can_frequency or b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb$old$;
  new_arg text := $new$b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb$new$;
  old_rows text := $old$to_jsonb(p)||jsonb_build_object('movement',$old$;
  new_rows text := $new$to_jsonb(p)||case when can_frequency and p.frequency_snapshot is null then jsonb_build_object('frequency_snapshot',(select s.frequency_snapshot from scanner.odds_checks s where s.fid=p.fid and s.kickoff=p.kick and s.finished=p.seen and s.error is null limit 1)) else '{}'::jsonb end||jsonb_build_object('movement',$new$;
begin
  if strpos(ddl,'scanner.r2_history_for_kicks(')>0 then
    if (length(ddl)-length(replace(ddl,old_arg,'')))/length(old_arg)<>1
      or (length(ddl)-length(replace(ddl,old_rows,'')))/length(old_rows)<>1 then
      raise exception 'Unexpected parity patch; rollback refused';
    end if;
    execute replace(replace(ddl,old_arg,new_arg),old_rows,new_rows);
  end if;
end $patch$;
notify pgrst, 'reload schema';
