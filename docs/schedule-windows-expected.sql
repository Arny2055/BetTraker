-- Read-only coverage diagnostic for EXPECTED capture windows against current calendar (public.sc_games).
-- Parameterizes observation cohort (cohort_start, cohort_end, eligible_lids) and retention_cutoff so
-- historical pre-installation catalog fixtures are NEVER misclassified as operational failures.
-- Evaluates the 7 central policy windows (2880, 1440, 720, 360, 180, 60, 5); additional intermediate
-- policy windows are explicitly outside this query's scope.
-- Preserves #36 temporal guard: finished >= kick or provider_updated_at >= kick -> source_verification_needed_post_kick.
-- Checks numeric price sanity (> 1.0 and < 1000.0) on supported market keys instead of generic numbers.
-- Zero writes, zero extra provider calls, preserves all historical rows verbatim. Issue #28.
-- Do NOT commit live query outputs into the public repository.

with params as (
  select
    now() as as_of,
    (now() - interval '14 days') as cohort_start,
    (now() + interval '48 hours') as cohort_end,
    (now() - interval '15 days') as retention_cutoff,
    null::integer[] as eligible_lids
),
policy_windows(minutes_before, effective_from) as (
  values
    (2880, '2026-12-01T00:00:00Z'::timestamptz),
    (1440, '2026-12-01T00:00:00Z'::timestamptz),
    (720,  '2026-12-01T00:00:00Z'::timestamptz),
    (360,  '2026-12-01T00:00:00Z'::timestamptz),
    (180,  '2026-12-01T00:00:00Z'::timestamptz),
    (60,   '2026-12-01T00:00:00Z'::timestamptz),
    (5,    '2026-12-01T00:00:00Z'::timestamptz)
),
supported_keys(k) as (
  values
    ('1'), ('X'), ('2'),
    ('O1.5'), ('U1.5'), ('O2.5'), ('U2.5'), ('O3.5'), ('U3.5'),
    ('BTTS_Y'), ('BTTS_N'),
    ('home'), ('draw'), ('away'), ('over'), ('under'), ('yes'), ('no')
),
games_scoped as (
  select
    g.id as fid,
    g.lid,
    g.kick,
    g.status,
    case
      when g.kick is null then 'no_kickoff'
      when coalesce(g.status, '') in ('PST', 'SUSP', 'CANC', 'ABD', 'INT') then 'suspended_or_postponed'
      when p.eligible_lids is not null and not (g.lid = any(p.eligible_lids)) then 'outside_eligible_leagues'
      when g.kick < p.cohort_start then 'historical_pre_cohort'
      when g.kick < p.retention_cutoff then 'archived_or_outside_retention'
      else 'in_cohort'
    end as game_scope
  from public.sc_games g
  cross join params p
),
expected as (
  select
    g.fid,
    g.kick,
    w.minutes_before,
    (g.kick - make_interval(mins => w.minutes_before)) as expected_target
  from games_scoped g
  cross join policy_windows w
  cross join params p
  where g.game_scope = 'in_cohort'
    and g.kick <= p.cohort_end
    and (g.kick - make_interval(mins => w.minutes_before)) >= w.effective_from
    and (g.kick - make_interval(mins => w.minutes_before)) <= p.as_of
),
quote_validity as (
  select
    c.fid,
    c.kickoff,
    c.minutes_before,
    (c.quotes is not null and jsonb_typeof(c.quotes) not in ('array', 'object', 'null')) as is_malformed_json,
    (
      c.quotes is null
      or jsonb_typeof(c.quotes) = 'null'
      or (jsonb_typeof(c.quotes) = 'array' and jsonb_array_length(c.quotes) = 0)
      or (jsonb_typeof(c.quotes) = 'object' and c.quotes = '{}'::jsonb)
    ) as is_empty_json,
    (
      c.quotes is not null
      and (
        (jsonb_typeof(c.quotes) = 'object' and exists (
          select 1 from jsonb_each(c.quotes) e
          join supported_keys sk on sk.k = e.key
          where jsonb_typeof(e.value) = 'number'
            and (e.value::text)::numeric > 1.0
            and (e.value::text)::numeric < 1000.0
        ))
        or (jsonb_typeof(c.quotes) = 'array' and exists (
          select 1 from jsonb_array_elements(c.quotes) el
          join supported_keys sk on sk.k = coalesce(el->>'market', el->>'selection', el->>'key')
          where jsonb_typeof(el) = 'object'
            and (
              (jsonb_typeof(el->'price') = 'number' and (el->>'price')::numeric > 1.0 and (el->>'price')::numeric < 1000.0)
              or (jsonb_typeof(el->'odd') = 'number' and (el->>'odd')::numeric > 1.0 and (el->>'odd')::numeric < 1000.0)
            )
        ))
      )
    ) as has_supported_numeric_price,
    (
      c.quotes is not null
      and (
        (jsonb_typeof(c.quotes) = 'object' and exists (
          select 1 from jsonb_each(c.quotes) e
          where jsonb_typeof(e.value) = 'number'
            and (e.value::text)::numeric > 1.0
            and (e.value::text)::numeric < 1000.0
        ))
        or (jsonb_typeof(c.quotes) = 'array' and exists (
          select 1 from jsonb_array_elements(c.quotes) el
          where jsonb_typeof(el) = 'object'
            and (
              (jsonb_typeof(el->'price') = 'number' and (el->>'price')::numeric > 1.0 and (el->>'price')::numeric < 1000.0)
              or (jsonb_typeof(el->'odd') = 'number' and (el->>'odd')::numeric > 1.0 and (el->>'odd')::numeric < 1000.0)
            )
        ))
      )
    ) as has_any_numeric_price
  from scanner.odds_checks c
),
expected_classified as (
  select
    e.fid,
    e.minutes_before,
    case
      when c.fid is null and p.as_of >= e.kick
        then 'expected_missing_after_kick'
      when c.fid is null
        then 'expected_missing_no_row'
      -- Preserve #36 temporal guard: finished >= kick OR provider_updated_at >= kick NEVER counts as prospective!
      when c.finished is not null and c.error is null
           and (c.finished >= e.kick or coalesce(c.provider_updated_at >= e.kick, false))
        then 'source_verification_needed_post_kick'
      when c.finished is null and p.as_of >= e.kick
        then 'present_overdue_unfinished_after_kick'
      when c.finished is null and c.retry_at is not null and c.retry_at > p.as_of
        then 'present_pending_retry'
      when c.finished is null and (c.target <= p.as_of or coalesce(c.retry_at <= p.as_of, false))
        then 'present_stale_due'
      when c.finished is null
        then 'present_future_not_due'
      when c.error is not null
        then 'present_error'
      when q.is_malformed_json
        then 'invalid_quotes_payload'
      when q.is_empty_json and c.provider_checked is true
        then 'present_empty_verified'
      when q.is_empty_json
        then 'present_empty_unverified'
      when q.has_supported_numeric_price is true
           and c.provider_checked is true
           and c.provider_updated_at is not null
           and c.provider_updated_at < e.kick
        then 'present_valid_supported_market_verified'
      when q.has_supported_numeric_price is true
        then 'present_valid_supported_market_unverified'
      when q.has_any_numeric_price is true
        then 'present_numeric_unsupported_key_only'
      else 'present_shape_only_no_valid_numeric_quote'
    end as coverage_state
  from expected e
  cross join params p
  left join scanner.odds_checks c
    on c.fid = e.fid
   and c.kickoff = e.kick
   and c.minutes_before = e.minutes_before
  left join quote_validity q
    on q.fid = c.fid
   and q.kickoff = c.kickoff
   and q.minutes_before = c.minutes_before
),
superseded as (
  select c.fid
  from scanner.odds_checks c
  join public.sc_games g on g.id = c.fid
  where c.kickoff is distinct from g.kick
)
select coverage_state, count(*) as windows_n, count(distinct fid) as fixtures_n
from expected_classified
group by coverage_state
union all
select 'excluded_' || game_scope as coverage_state, 0 as windows_n, count(*) as fixtures_n
from games_scoped
where game_scope in ('historical_pre_cohort', 'archived_or_outside_retention', 'outside_eligible_leagues', 'suspended_or_postponed')
group by game_scope
union all
select 'superseded_excluded_from_backlog' as coverage_state, count(*), count(distinct fid)
from superseded
order by coverage_state;
