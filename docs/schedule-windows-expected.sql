-- Read-only coverage diagnostic for EXPECTED capture windows against current calendar (public.sc_games).
-- Evaluates core policy windows (2880, 1440, 720, 360, 180, 60, 5) from the active capture constraint.
-- Joins strictly on (fid, current kickoff, minutes_before) so older rescheduled rows are excluded
-- from operational backlog and NEVER mask a missing window for the new kickoff.
-- Checks numeric quote validity (finite price > 1.0) instead of trusting JSON shape/presence alone.
-- Zero writes, zero extra provider calls, preserves all historical rows verbatim. Issue #28.
-- Do NOT commit live query outputs into the public repository.

with params as (
  select now() as as_of
),
policy_windows(minutes_before) as (
  values (2880), (1440), (720), (360), (180), (60), (5)
),
eligible_games as (
  select g.id as fid, g.kick, g.status
  from public.sc_games g
  where g.kick is not null
    and coalesce(g.status, '') not in ('PST', 'SUSP', 'CANC', 'ABD', 'INT')
),
expected as (
  select
    g.fid,
    g.kick,
    w.minutes_before,
    (g.kick - make_interval(mins => w.minutes_before)) as expected_target
  from eligible_games g
  cross join policy_windows w
  cross join params p
  where (g.kick - make_interval(mins => w.minutes_before)) <= p.as_of
),
quote_validity as (
  select
    c.fid,
    c.kickoff,
    c.minutes_before,
    (
      c.quotes is not null
      and jsonb_typeof(c.quotes) in ('array', 'object')
      and (
        (jsonb_typeof(c.quotes) = 'object' and exists (
          select 1 from jsonb_each(c.quotes) e
          where jsonb_typeof(e.value) = 'number'
            and (e.value::text)::numeric > 1.0
            and (e.value::text)::numeric < 10000.0
        ))
        or (jsonb_typeof(c.quotes) = 'array' and exists (
          select 1 from jsonb_array_elements(c.quotes) el
          where jsonb_typeof(el) = 'object'
            and (
              (jsonb_typeof(el->'price') = 'number' and (el->>'price')::numeric > 1.0 and (el->>'price')::numeric < 10000.0)
              or (jsonb_typeof(el->'odd') = 'number' and (el->>'odd')::numeric > 1.0 and (el->>'odd')::numeric < 10000.0)
              or (jsonb_typeof(el->'value') = 'number' and (el->>'value')::numeric > 1.0 and (el->>'value')::numeric < 10000.0)
            )
        ))
      )
    ) as has_numeric_quote,
    (
      c.quotes is null
      or jsonb_typeof(c.quotes) = 'null'
      or (jsonb_typeof(c.quotes) = 'array' and jsonb_array_length(c.quotes) = 0)
      or (jsonb_typeof(c.quotes) = 'object' and c.quotes = '{}'::jsonb)
    ) as is_empty_json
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
      when c.finished is null and c.retry_at is not null and c.retry_at > p.as_of
        then 'present_pending_retry'
      when c.finished is null and (c.target <= p.as_of or coalesce(c.retry_at <= p.as_of, false))
        then 'present_stale_due'
      when c.finished is null
        then 'present_future_not_due'
      when c.error is not null
        then 'present_error'
      when q.is_empty_json and c.provider_checked is true
        then 'present_empty_verified'
      when q.is_empty_json
        then 'present_empty_unverified'
      when q.has_numeric_quote is not true
        then 'present_shape_only_no_valid_numeric_quote'
      when c.provider_checked is true and c.provider_updated_at is not null and c.provider_updated_at < e.kick
        then 'present_valid_numeric_quote_verified'
      else 'present_valid_numeric_quote_unverified'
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
select 'superseded_excluded_from_backlog' as coverage_state, count(*), count(distinct fid)
from superseded
order by coverage_state;
