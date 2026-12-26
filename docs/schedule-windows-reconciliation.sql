-- Read-only reconciliation of scheduled capture windows (scanner.odds_checks) against current calendar (public.sc_games).
-- Uses actual schema columns: provider_checked (boolean) and provider_updated_at (timestamptz).
-- Uses LEFT JOIN so rows without a catalog match are never silently dropped.
-- Distinguishes verified empty captures, unverified empty captures, invalid JSON payloads,
-- and unfinished past-kick requests (never mislabeled as capture_pending).
-- Preserves all historical rows verbatim. Never mutates or recalculates signals. Issue #28.
-- Do NOT commit live query outputs into the public repository.

with params as (
  select now() as as_of
),
classified as (
  select
    c.fid,
    c.minutes_before,
    case
      when g.id is null
        then 'orphan_no_catalog_game'
      when c.kickoff = g.kick
           and c.finished is not null
           and c.error is null
           and (c.finished >= g.kick or coalesce(c.provider_updated_at >= g.kick, false))
        then 'source_verification_needed'
      when c.kickoff is distinct from g.kick
        then 'superseded_rescheduled'
      when g.status in ('PST', 'SUSP', 'CANC', 'ABD', 'INT')
        then 'suspended_or_postponed'
      when c.finished is null
           and c.requested is null
           and p.as_of >= g.kick
        then 'overdue_unrequested_after_kick'
      when c.finished is null
           and c.requested is not null
           and p.as_of >= g.kick
        then 'overdue_requested_unfinished_after_kick'
      when c.finished is not null
           and c.error is not null
        then 'operational_error_or_unrun'
      when c.finished is not null
           and c.quotes is not null
           and jsonb_typeof(c.quotes) not in ('array', 'object', 'null')
        then 'invalid_quotes_payload'
      when c.finished is not null
           and (
             c.quotes is null
             or jsonb_typeof(c.quotes) = 'null'
             or (jsonb_typeof(c.quotes) = 'array' and jsonb_array_length(c.quotes) = 0)
             or (jsonb_typeof(c.quotes) = 'object' and c.quotes = '{}'::jsonb)
           )
           and c.provider_checked is true
        then 'no_price_verified_empty'
      when c.finished is not null
           and (
             c.quotes is null
             or jsonb_typeof(c.quotes) = 'null'
             or (jsonb_typeof(c.quotes) = 'array' and jsonb_array_length(c.quotes) = 0)
             or (jsonb_typeof(c.quotes) = 'object' and c.quotes = '{}'::jsonb)
           )
        then 'no_price_unverified'
      when c.finished is null
           and (c.target <= p.as_of or coalesce(c.retry_at <= p.as_of, false))
        then 'capture_pending'
      when c.finished is null
        then 'future_not_due'
      when c.provider_checked is true
           and c.provider_updated_at is not null
           and c.provider_updated_at < g.kick
        then 'captured_with_verified_origin'
      else 'captured_unverified_origin'
    end as window_state
  from scanner.odds_checks c
  cross join params p
  left join public.sc_games g on g.id = c.fid
)
select
  window_state,
  count(*) as windows_n,
  count(distinct fid) as fixtures_n
from classified
group by window_state
order by window_state;
