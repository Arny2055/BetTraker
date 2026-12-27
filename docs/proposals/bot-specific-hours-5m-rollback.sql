-- Rollback proposal for 20261226234500_bot_specific_hours_5m.sql
-- Safe to run transactionally. Fails closed if any non-deleted bot still uses 0 (5 min)
-- unless cleaned up first (remove 0 from scan_hours or switch scan_mode before rollback).

select pg_advisory_xact_lock(712092);

do $guard$
begin
  if exists (select 1 from public.sc_bots where 0 = any(scan_hours)) then
    raise exception 'Cannot tighten valid_bot_schedule while bots still contain 0 (5 min) in scan_hours';
  end if;
end $guard$;

do $patch$
declare
  fn record;
  ddl text;
  old_clause text := $old$or (b.scan_mode='hours' and scanner.history_slot_match(b.scan_hours,h.slot,h.fid,h.kick,h.seen,h.observed)))$old$;
  new_clause text := $new$or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))$new$;
begin
  for fn in
    select p.oid, p.oid::regprocedure::text as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'public' and p.proname in ('sc_backtest_prices', 'sc_compare_six', 'sc_compare_frequency'))
       or (n.nspname = 'scanner' and p.proname in ('copilot_lab_backtest', 'copilot_v2_rows'))
    order by 2
  loop
    ddl := pg_get_functiondef(fn.oid);
    if strpos(ddl, old_clause) > 0 then
      execute replace(ddl, old_clause, new_clause);
    end if;
  end loop;
end $patch$;

do $patch$
declare
  ddl text := pg_get_functiondef('scanner.scan()'::regprocedure);
  old_fresh text := 'and c.minutes_before in (2880,1440,720,360,180,60,5)';
  new_fresh text := 'and c.minutes_before in (2880,1440,720,360,180,60)';
  old_match text := 'c.minutes_before=any(scanner.scan_hours_slots(b.scan_hours))';
  new_match text := 'c.minutes_before/60=any(b.scan_hours)';
begin
  if strpos(ddl, old_fresh) > 0 then
    ddl := replace(ddl, old_fresh, new_fresh);
  end if;
  if strpos(ddl, old_match) > 0 then
    ddl := replace(ddl, old_match, new_match);
  end if;
  execute ddl;
end $patch$;

drop function if exists scanner.history_slot_match(integer[], integer, integer, timestamptz, timestamptz, timestamptz);
drop function if exists scanner.scan_hours_slots(integer[]);

alter table public.sc_bots
  drop constraint valid_bot_schedule,
  add constraint valid_bot_schedule check (
    cardinality(scan_hours) <= 6
    and array_position(scan_hours, null) is null
    and scan_hours <@ array[48, 24, 12, 6, 3, 1]
    and (scan_mode = 'hours') = (cardinality(scan_hours) > 0)
  );

notify pgrst, 'reload schema';
