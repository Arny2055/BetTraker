-- Issue #34 · T10 Stage 2: bounded terminal retry policy, neutral 5-arg v7 compatibility,
-- durable aggregate call telemetry, payload-preserving fetch_frozen, and single FT reactivation.
-- Executed transactionally by Supabase migrations (and tested with psql --single-transaction).
--
-- Rollout order (coordinated two-phase compatible deployment):
--   Phase A: Apply this SQL (drops 5-arg finish, creates 7-arg finish with default NULLs).
--            Existing v7 worker (5-arg calls) keeps working WITHOUT misattributing unclassified
--            absences as 'no_coverage' or 'missing'.
--   Phase B: Update worker to pass explicit, disjoint p_missing_fids / p_no_coverage_fids arrays.
--
-- Fixes vs previous draft:
--   1. Neutral category 'unclassified_no_data' (state 'terminal_unclassified') when 5-arg callers
--      omit arrays or omit a claimed fixture without payload (no false attribution).
--   2. Strict validation of p_missing_fids / p_no_coverage_fids (disjoint, members of claim.ids, error 22023).
--   3. Total bounded retry budget across ALL non-data categories (including alternating categories
--      and jobs WITH a previously cached valid payload): preserves payload in state='ready' while
--      setting fetch_frozen=true and next_at='infinity' so polling stops without losing cached stats.
--   4. Bounded FT reactivation budget (at most 1 reactivation cycle, reactivation_attempts <= 1,
--      with its own max 2 attempts before permanent freeze).

alter table scanner.match_stat_calls
  add column if not exists missing_count integer not null default 0 check (missing_count >= 0),
  add column if not exists no_coverage_count integer not null default 0 check (no_coverage_count >= 0),
  add column if not exists unclassified_count integer not null default 0 check (unclassified_count >= 0),
  add column if not exists error_category text check (
    error_category in ('rate_limited', 'provider_error', 'missing', 'no_coverage', 'unclassified_no_data', 'mixed_no_data', 'ok')
  );

alter table scanner.match_stat_jobs
  drop constraint if exists match_stat_jobs_state_check;
alter table scanner.match_stat_jobs
  add constraint match_stat_jobs_state_check
  check (state in ('waiting', 'ready', 'unavailable', 'retry', 'terminal_no_coverage', 'terminal_missing', 'terminal_unclassified'));

alter table scanner.match_stat_jobs
  add column if not exists no_coverage_attempts integer not null default 0 check (no_coverage_attempts >= 0),
  add column if not exists missing_attempts integer not null default 0 check (missing_attempts >= 0),
  add column if not exists unclassified_attempts integer not null default 0 check (unclassified_attempts >= 0),
  add column if not exists no_data_total_attempts integer not null default 0 check (no_data_total_attempts >= 0),
  add column if not exists fetch_frozen boolean not null default false,
  add column if not exists terminal_status_at_freeze text,
  add column if not exists reactivation_count integer not null default 0 check (reactivation_count >= 0),
  add column if not exists last_error_category text;

create or replace function scanner.match_stat_due()
returns table(fid integer, kind text, due_at timestamptz, status text, elapsed integer, h integer, a integer)
language sql stable security definer set search_path='' as $$
  select j.fid, j.kind, j.next_at, g.status, g.elapsed, g.h, g.a
  from scanner.match_stat_jobs j
  join public.sc_games g on g.id = j.fid
  where not j.final
    and (
      (
        not j.fetch_frozen
        and j.state not in ('terminal_no_coverage', 'terminal_missing', 'terminal_unclassified')
        and j.next_at <= now()
      )
      or (
        j.fetch_frozen
        and j.reactivation_count = 0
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
          or (
            j.attempt_at is not null
            and g.kick >= now() - interval '4 hours'
            and j.failures < 3
            and not j.fetch_frozen
          )
        )
      )
    )
  order by j.next_at, j.requested_at desc, j.fid, j.kind
$$;
revoke all on function scanner.match_stat_due() from public, anon, authenticated;

-- Drop old 5-arg overload so 5-arg v7 calls unambiguously bind to the 7-arg defaulted signature.
drop function if exists public.sc_match_stats_finish(text, uuid, jsonb, text, integer);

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
  v_unclass integer := 0;
  v_cats integer := 0;
  job scanner.match_stat_jobs%rowtype;
  item jsonb;
  has_data boolean;
  is_final boolean;
  is_missing boolean;
  is_no_cov boolean;
  next_nc integer;
  next_ms integer;
  next_un integer;
  next_tot integer;
  next_react integer;
  next_frozen boolean;
  next_state text;
  next_due timestamptz;
  budget_cap integer;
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

  -- Validate explicit category arrays: no overlap, must be members of claimed c.ids.
  if p_missing_fids is not null and exists (
    select 1 from unnest(p_missing_fids) x where x is null or not (x = any(c.ids))
  ) then
    raise exception 'p_missing_fids contains id outside claim' using errcode='22023';
  end if;
  if p_no_coverage_fids is not null and exists (
    select 1 from unnest(p_no_coverage_fids) x where x is null or not (x = any(c.ids))
  ) then
    raise exception 'p_no_coverage_fids contains id outside claim' using errcode='22023';
  end if;
  if p_missing_fids is not null and p_no_coverage_fids is not null and exists (
    select 1 from unnest(p_missing_fids) x where x = any(p_no_coverage_fids)
  ) then
    raise exception 'p_missing_fids and p_no_coverage_fids must be disjoint' using errcode='22023';
  end if;

  for job in select * from scanner.match_stat_jobs where lease = p_claim and kind = c.kind for update loop
    select x into item from jsonb_array_elements(p_items) x where x->>'fid' = job.fid::text limit 1;
    select g.status, g.kick into current_status, current_kick from public.sc_games g where g.id = job.fid;
    has_data := p_error is null and coalesce(jsonb_typeof(item->'payload') = 'object' and item->'payload' <> '{}'::jsonb, false);

    -- If a previously frozen pre-FT job was reactivated on FT, consume its single reactivation budget.
    if job.fetch_frozen and current_status in ('FT', 'AET', 'PEN') and coalesce(job.terminal_status_at_freeze, '') not in ('FT', 'AET', 'PEN') then
      next_react := job.reactivation_count + 1;
      budget_cap := 2; -- bounded post-FT reactivation budget
      job.no_data_total_attempts := 0;
      job.no_coverage_attempts := 0;
      job.missing_attempts := 0;
      job.unclassified_attempts := 0;
    else
      next_react := job.reactivation_count;
      budget_cap := case when job.reactivation_count > 0 then 2 else 3 end; -- keep 2-attempt cap throughout reactivation cycle
    end if;

    is_missing := (not has_data) and p_error is null and p_missing_fids is not null and (job.fid = any(p_missing_fids));
    is_no_cov := (not has_data) and p_error is null and p_no_coverage_fids is not null and (job.fid = any(p_no_coverage_fids));

    is_final := has_data
      and coalesce(item->>'status' in ('FT','AET','PEN'), false)
      and current_status in ('FT','AET','PEN')
      and (current_kick < t - interval '150 minutes' or coalesce(job.provider_status in ('FT','AET','PEN') and job.fetched_at <= t - interval '50 seconds', false));

    if has_data then
      saved := saved + 1;
      next_nc := 0; next_ms := 0; next_un := 0; next_tot := 0;
      next_frozen := is_final;
      next_state := 'ready';
      next_due := case when is_final then 'infinity'::timestamptz else greatest(job.attempt_at + interval '60 seconds', t) end;
      v_err_cat := null;
    elsif p_error is not null then
      -- Transient error: exponential backoff capped at 30m; preserves prior payload and category counts.
      next_nc := job.no_coverage_attempts;
      next_ms := job.missing_attempts;
      next_un := job.unclassified_attempts;
      next_tot := job.no_data_total_attempts;
      next_frozen := false;
      next_state := 'retry';
      next_due := t + least(interval '30 minutes', interval '3 minutes' * power(2, least(job.failures, 4)));
      v_err_cat := case when p_error = 'rate_limited' then 'rate_limited' else 'provider_error' end;
    else
      next_tot := job.no_data_total_attempts + 1;
      if is_missing then
        next_ms := job.missing_attempts + 1; next_nc := job.no_coverage_attempts; next_un := job.unclassified_attempts;
        v_missing := v_missing + 1;
        v_err_cat := 'missing';
      elsif is_no_cov then
        next_nc := job.no_coverage_attempts + 1; next_ms := job.missing_attempts; next_un := job.unclassified_attempts;
        v_no_cov := v_no_cov + 1;
        v_err_cat := 'no_coverage';
      else
        -- Neutral unclassified absence (5-arg v7 calls or IDs omitted from explicit arrays).
        next_un := job.unclassified_attempts + 1; next_ms := job.missing_attempts; next_nc := job.no_coverage_attempts;
        v_unclass := v_unclass + 1;
        v_err_cat := 'unclassified_no_data';
      end if;

      if next_tot >= budget_cap then
        next_frozen := true;
        next_due := 'infinity'::timestamptz;
        -- Preserve valid cached payload as 'ready' while stopping further polling via fetch_frozen=true.
        next_state := case
          when job.payload is not null then 'ready'
          when v_err_cat = 'missing' then 'terminal_missing'
          when v_err_cat = 'no_coverage' then 'terminal_no_coverage'
          else 'terminal_unclassified'
        end;
      else
        next_frozen := false;
        next_state := case when job.payload is not null then 'retry' else 'unavailable' end;
        next_due := t + make_interval(mins => case when next_tot = 1 then 3 else 10 end);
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
      fetch_frozen = next_frozen,
      state = next_state,
      failures = case when has_data then 0 when p_error is not null then failures + 1 else failures end,
      no_coverage_attempts = next_nc,
      missing_attempts = next_ms,
      unclassified_attempts = next_un,
      no_data_total_attempts = next_tot,
      reactivation_count = next_react,
      terminal_status_at_freeze = case when next_frozen and not is_final then current_status else null end,
      last_error_category = v_err_cat,
      next_at = next_due
    where fid = job.fid and kind = job.kind;
  end loop;

  v_cats := (case when v_missing > 0 then 1 else 0 end)
          + (case when v_no_cov > 0 then 1 else 0 end)
          + (case when v_unclass > 0 then 1 else 0 end);

  update scanner.match_stat_calls set
    finished_at = t,
    remaining = case when p_remaining between 0 and 1000000 then p_remaining end,
    missing_count = v_missing,
    no_coverage_count = v_no_cov,
    unclassified_count = v_unclass,
    error_category = case
      when p_error = 'rate_limited' then 'rate_limited'
      when p_error is not null then 'provider_error'
      when saved > 0 then 'ok'
      when v_cats > 1 then 'mixed_no_data'
      when v_missing > 0 then 'missing'
      when v_no_cov > 0 then 'no_coverage'
      else 'unclassified_no_data'
    end,
    outcome = coalesce(p_error, case when saved > 0 then 'ok' when v_cats > 1 then 'mixed_no_data' when v_missing > 0 then 'missing' else 'no_data' end)
  where id = p_claim;
  return saved;
end $$;
revoke all on function public.sc_match_stats_finish(text, uuid, jsonb, text, integer, integer[], integer[]) from public, anon, authenticated;
grant execute on function public.sc_match_stats_finish(text, uuid, jsonb, text, integer, integer[], integer[]) to service_role;

notify pgrst, 'reload schema';
