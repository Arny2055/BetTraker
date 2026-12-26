-- PROPOSAL ONLY (Issue #34 · T10 Etapa 2) — NOT placed in supabase/migrations/
-- Do NOT apply to production without explicit review and owner authorization.
-- Builds on existing match_stat_due() restrictions (already guards active viewer window & FT <4h, failures <3).
-- Adds:
--   1. Durable aggregate columns on scanner.match_stat_calls (missing_count, no_coverage_count, error_category).
--   2. Category-specific bounded retry counters & terminal states on scanner.match_stat_jobs
--      ('terminal_no_coverage', 'terminal_missing') while preserving last valid payload on transient errors.
--   3. Reactivation on new evidence (e.g. match transitions to FT/AET/PEN after pre-FT terminal state).
--   4. Backward-compatible optional parameters on public.sc_match_stats_finish (existing v7 callers keep working).

alter table scanner.match_stat_calls
  add column if not exists missing_count integer not null default 0 check (missing_count >= 0),
  add column if not exists no_coverage_count integer not null default 0 check (no_coverage_count >= 0),
  add column if not exists error_category text check (error_category in ('rate_limited', 'provider_error', 'missing', 'no_coverage', 'ok'));

alter table scanner.match_stat_jobs
  drop constraint if exists match_stat_jobs_state_check;
alter table scanner.match_stat_jobs
  add constraint match_stat_jobs_state_check
  check (state in ('waiting', 'ready', 'unavailable', 'retry', 'terminal_no_coverage', 'terminal_missing'));

alter table scanner.match_stat_jobs
  add column if not exists no_coverage_attempts integer not null default 0 check (no_coverage_attempts >= 0),
  add column if not exists missing_attempts integer not null default 0 check (missing_attempts >= 0),
  add column if not exists terminal_status_at_freeze text,
  add column if not exists last_error_category text;

-- Update due selection: keep existing interactive vs autonomous bounds and allow reactivation
-- only when a terminal_no_coverage/terminal_missing pre-FT job now has terminal scoreboard status (FT/AET/PEN).
create or replace function scanner.match_stat_due()
returns table(fid integer, kind text, due_at timestamptz, status text, elapsed integer, h integer, a integer)
language sql stable security definer set search_path='' as $$
  select j.fid, j.kind, j.next_at, g.status, g.elapsed, g.h, g.a
  from scanner.match_stat_jobs j
  join public.sc_games g on g.id = j.fid
  where not j.final
    and (
      (
        j.state not in ('terminal_no_coverage', 'terminal_missing')
        and j.next_at <= now()
      )
      or (
        j.state in ('terminal_no_coverage', 'terminal_missing')
        and g.status in ('FT', 'AET', 'PEN')
        and coalesce(j.terminal_status_at_freeze, '') not in ('FT', 'AET', 'PEN')
        and j.requested_at >= now() - interval '50 seconds'
      )
    )
    and coalesce(j.lease_until, '-infinity') <= now()
    and g.kick between now() - interval '180 days' and now() + interval '10 min'
    and (
      (g.status in ('1H', 'HT', '2H', 'ET', 'BT', 'P', 'LIVE') and j.requested_at >= now() - interval '50 seconds')
      or (
        g.status in ('FT', 'AET', 'PEN')
        and (
          j.requested_at >= now() - interval '50 seconds'
          or (j.attempt_at is not null and g.kick >= now() - interval '4 hours' and j.failures < 3 and j.state not in ('terminal_no_coverage', 'terminal_missing'))
        )
      )
    )
  order by j.next_at, j.requested_at desc, j.fid, j.kind
$$;
revoke all on function scanner.match_stat_due() from public, anon, authenticated;

drop function if exists public.sc_match_stats_finish(text, uuid, jsonb, text, integer);

-- Backward-compatible sc_match_stats_finish with optional category counts (defaults preserve v7 compatibility).
create or replace function public.sc_match_stats_finish(
  p_token text,
  p_claim uuid,
  p_items jsonb,
  p_error text,
  p_remaining integer,
  p_missing_fids integer[] default null,
  p_no_coverage_fids integer[] default null
) returns integer
language plpgsql security definer set search_path='' as $$
declare
  c scanner.match_stat_calls%rowtype;
  saved integer := 0;
  v_missing integer := 0;
  v_no_cov integer := 0;
  job scanner.match_stat_jobs%rowtype;
  item jsonb;
  has_data boolean;
  is_final boolean;
  is_missing boolean;
  is_no_cov boolean;
  next_nc integer;
  next_ms integer;
  next_state text;
  next_due timestamptz;
  current_status text;
  current_kick timestamptz;
  t timestamptz := clock_timestamp();
  v_err_cat text;
begin
  if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then
    raise exception 'Denied' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(712193);
  select * into c from scanner.match_stat_calls where id = p_claim and finished_at is null for update;
  if not found then return 0; end if;
  if jsonb_typeof(p_items) is distinct from 'array' then p_items := '[]'::jsonb; end if;

  for job in select * from scanner.match_stat_jobs where lease = p_claim and kind = c.kind for update loop
    select x into item from jsonb_array_elements(p_items) x where x->>'fid' = job.fid::text limit 1;
    select g.status, g.kick into current_status, current_kick from public.sc_games g where g.id = job.fid;
    has_data := p_error is null and coalesce(jsonb_typeof(item->'payload') = 'object' and item->'payload' <> '{}'::jsonb, false);
    is_missing := (not has_data) and p_error is null and coalesce(job.fid = any(p_missing_fids), false);
    is_no_cov := (not has_data) and p_error is null and (not is_missing) and (coalesce(job.fid = any(p_no_coverage_fids), false) or (p_missing_fids is null and p_no_coverage_fids is null));

    is_final := has_data
      and coalesce(item->>'status' in ('FT','AET','PEN'), false)
      and current_status in ('FT','AET','PEN')
      and (current_kick < t - interval '150 minutes' or coalesce(job.provider_status in ('FT','AET','PEN') and job.fetched_at <= t - interval '50 seconds', false));

    if has_data then
      saved := saved + 1;
      next_nc := 0;
      next_ms := 0;
      next_state := 'ready';
      next_due := case when is_final then 'infinity'::timestamptz else greatest(job.attempt_at + interval '60 seconds', t) end;
      v_err_cat := null;
    elsif p_error is not null then
      -- Transient error: exponential backoff capped at 30m; NEVER marks terminal_no_coverage; preserves prior payload.
      next_nc := job.no_coverage_attempts;
      next_ms := job.missing_attempts;
      next_state := 'retry';
      next_due := t + least(interval '30 minutes', interval '3 minutes' * power(2, least(job.failures, 4)));
      v_err_cat := case when p_error = 'rate_limited' then 'rate_limited' else 'provider_error' end;
    elsif is_missing then
      next_ms := job.missing_attempts + 1;
      next_nc := job.no_coverage_attempts;
      v_missing := v_missing + 1;
      v_err_cat := 'missing';
      if job.payload is not null then
        next_state := 'retry';
        next_due := t + interval '10 minutes';
      elsif next_ms >= 3 then
        next_state := 'terminal_missing';
        next_due := 'infinity'::timestamptz;
      else
        next_state := 'unavailable';
        next_due := t + make_interval(mins => case when next_ms = 1 then 5 else 15 end);
      end if;
    else
      -- Explicit or default no_coverage: bounded 3 attempts (3m -> 10m -> terminal_no_coverage).
      next_nc := job.no_coverage_attempts + 1;
      next_ms := job.missing_attempts;
      v_no_cov := v_no_cov + 1;
      v_err_cat := 'no_coverage';
      if job.payload is not null then
        next_state := 'retry';
        next_due := t + interval '10 minutes';
      elsif next_nc >= 3 then
        next_state := 'terminal_no_coverage';
        next_due := 'infinity'::timestamptz;
      else
        next_state := 'unavailable';
        next_due := t + make_interval(mins => case when next_nc = 1 then 3 else 10 end);
      end if;
    end if;

    update scanner.match_stat_jobs set
      lease = null,
      lease_until = null,
      payload = case when has_data then item->'payload' else payload end,
      fetched_at = case when has_data then t else fetched_at end,
      provider_status = case when has_data then item->>'status' else provider_status end,
      elapsed = case when has_data and (item->>'elapsed') ~ '^[0-9]{1,3}$' then (item->>'elapsed')::integer when has_data then null else elapsed end,
      final = is_final,
      state = next_state,
      failures = case when has_data then 0 when p_error is not null then failures + 1 else failures end,
      no_coverage_attempts = next_nc,
      missing_attempts = next_ms,
      terminal_status_at_freeze = case when next_state in ('terminal_no_coverage', 'terminal_missing') then current_status else null end,
      last_error_category = v_err_cat,
      next_at = next_due
    where fid = job.fid and kind = job.kind;
  end loop;

  update scanner.match_stat_calls set
    finished_at = t,
    remaining = case when p_remaining between 0 and 1000000 then p_remaining end,
    missing_count = v_missing,
    no_coverage_count = v_no_cov,
    error_category = case
      when p_error = 'rate_limited' then 'rate_limited'
      when p_error is not null then 'provider_error'
      when saved > 0 then 'ok'
      when v_missing > 0 and v_no_cov = 0 then 'missing'
      else 'no_coverage'
    end,
    outcome = coalesce(p_error, case when saved > 0 then 'ok' when v_missing > 0 and v_no_cov = 0 then 'missing' else 'no_data' end)
  where id = p_claim;
  return saved;
end $$;
revoke all on function public.sc_match_stats_finish(text, uuid, jsonb, text, integer, integer[], integer[]) from public, anon, authenticated;
grant execute on function public.sc_match_stats_finish(text, uuid, jsonb, text, integer, integer[], integer[]) to service_role;
