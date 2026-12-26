-- Add 5-minute pre-kickoff option (encoded as 0 in scan_hours) to specific-hour bots.
-- Preserves all existing bot rows, signatures (to_jsonb(b) / copilot_strategy_signature),
-- historical picks, market_history archive, CLV semantics, and API-Football call budget.
-- No new columns on public.sc_bots; zero additional API calls (minutes_before = 5 is already captured).

select pg_advisory_xact_lock(712092);

alter table public.sc_bots
  drop constraint valid_bot_schedule,
  add constraint valid_bot_schedule check (
    cardinality(scan_hours) <= 7
    and array_position(scan_hours, null) is null
    and scan_hours <@ array[48, 24, 12, 6, 3, 1, 0]
    and (scan_mode = 'hours') = (cardinality(scan_hours) > 0)
  );

create or replace function scanner.scan_hours_slots(hours integer[])
returns integer[]
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    array(
      select distinct case when x = 0 then 5 else x * 60 end
      from unnest(coalesce(hours, '{}'::integer[])) as x
      where x in (48, 24, 12, 6, 3, 1, 0)
      order by 1 desc
    ),
    '{}'::integer[]
  )
$$;
revoke all on function scanner.scan_hours_slots(integer[]) from public, anon, authenticated;

create or replace function scanner.history_slot_match(
  hours integer[],
  hist_slot integer,
  p_fid integer,
  p_kick timestamptz,
  p_seen timestamptz,
  p_observed timestamptz
) returns boolean
language sql
stable
set search_path = ''
as $$
  select (hist_slot is not null and hist_slot = any(scanner.scan_hours_slots(hours)))
    or (
      hist_slot is null
      and 0 = any(coalesce(hours, '{}'::integer[]))
      and exists (
        select 1
        from scanner.odds_checks c5
        where c5.fid = p_fid
          and c5.kickoff = p_kick
          and c5.minutes_before = 5
          and c5.finished = p_seen
          and c5.error is null
          and c5.evaluated_at is null
          and c5.target <= p_observed
          and c5.target >= p_observed - interval '10 minutes'
          and c5.requested >= c5.target
          and c5.finished >= c5.requested
      )
    )
$$;
revoke all on function scanner.history_slot_match(integer[], integer, integer, timestamptz, timestamptz, timestamptz) from public, anon, authenticated;

do $patch$
declare
  ddl text := pg_get_functiondef('scanner.scan()'::regprocedure);
  old_fresh text := 'and c.minutes_before in (2880,1440,720,360,180,60)';
  new_fresh text := 'and c.minutes_before in (2880,1440,720,360,180,60,5)';
  old_match text := 'c.minutes_before/60=any(b.scan_hours)';
  new_match text := 'c.minutes_before=any(scanner.scan_hours_slots(b.scan_hours))';
begin
  if strpos(ddl, new_fresh) = 0 then
    if (length(ddl) - length(replace(ddl, old_fresh, ''))) / length(old_fresh) <> 1 then
      raise exception 'Unexpected scanner.scan() fresh_checks definition';
    end if;
    ddl := replace(ddl, old_fresh, new_fresh);
  end if;
  if strpos(ddl, new_match) = 0 then
    if (length(ddl) - length(replace(ddl, old_match, ''))) / length(old_match) <> 1 then
      raise exception 'Unexpected scanner.scan() scan_hours match definition';
    end if;
    ddl := replace(ddl, old_match, new_match);
  end if;
  execute ddl;
end $patch$;

do $patch$
declare
  fn record;
  ddl text;
  old_clause text := $old$or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))$old$;
  new_clause text := $new$or (b.scan_mode='hours' and scanner.history_slot_match(b.scan_hours,h.slot,h.fid,h.kick,h.seen,h.observed)))$new$;
  patched_backtest boolean := false;
begin
  for fn in
    select p.oid, n.nspname, p.proname, p.oid::regprocedure::text as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'public' and p.proname in ('sc_backtest_prices', 'sc_compare_six', 'sc_compare_frequency'))
       or (n.nspname = 'scanner' and p.proname in ('copilot_lab_backtest', 'copilot_v2_rows'))
    order by 2, 3, 1
  loop
    ddl := pg_get_functiondef(fn.oid);
    if strpos(ddl, new_clause) = 0 then
      if (length(ddl) - length(replace(ddl, old_clause, ''))) / length(old_clause) <> 1 then
        raise exception 'Unexpected historical scan_hours definition in %', fn.sig;
      end if;
      execute replace(ddl, old_clause, new_clause);
    end if;
    if fn.nspname = 'public' and fn.proname = 'sc_backtest_prices' then
      patched_backtest := true;
    end if;
  end loop;
  if not patched_backtest then
    raise exception 'Required function public.sc_backtest_prices not found';
  end if;
end $patch$;

notify pgrst, 'reload schema';
