-- ROLLBACK for docs/proposals/match-stats-stage2.sql (Issue #34 Etapa 2 proposal).
-- Drops the 7-arg overload, note: re-apply 20261219190534_scanner_match_stats_final_null_guard.sql (5-arg) and match_stat_due() verbatim after rollback and original due/constraints.
drop function if exists public.sc_match_stats_finish(text, uuid, jsonb, text, integer, integer[], integer[]);

update scanner.match_stat_jobs
set state = 'unavailable', next_at = now() + interval '10 minutes'
where state in ('terminal_no_coverage', 'terminal_missing');

alter table scanner.match_stat_jobs
  drop constraint if exists match_stat_jobs_state_check;
alter table scanner.match_stat_jobs
  add constraint match_stat_jobs_state_check
  check (state in ('waiting', 'ready', 'unavailable', 'retry'));

alter table scanner.match_stat_jobs
  drop column if exists no_coverage_attempts,
  drop column if exists missing_attempts,
  drop column if exists terminal_status_at_freeze,
  drop column if exists last_error_category;

alter table scanner.match_stat_calls
  drop column if exists missing_count,
  drop column if exists no_coverage_count,
  drop column if exists error_category;
