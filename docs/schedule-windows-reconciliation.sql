-- Read-only reconciliation of scheduled capture windows (scanner.odds_checks) against current calendar (public.sc_games).
-- Preserves all historical rows verbatim. Never mutates or recalculates signals. Issue #28.
-- Do NOT commit live query outputs into the public repository.

with classified as (
  select
    c.fid,
    c.minutes_before,
    case
      when c.kickoff = g.kick
           and c.finished is not null
           and c.error is null
           and (c.finished >= g.kick or coalesce(c.provider_at >= g.kick, false))
        then 'source_verification_needed'
      when c.kickoff is distinct from g.kick
        then 'superseded_rescheduled'
      when g.status in ('PST', 'SUSP', 'CANC', 'ABD', 'INT')
        then 'suspended_or_postponed'
      when c.finished is not null
           and (
             c.error is not null
             or c.quotes is null
             or (jsonb_typeof(c.quotes) = 'array' and jsonb_array_length(c.quotes) = 0)
             or (jsonb_typeof(c.quotes) = 'object' and c.quotes = '{}'::jsonb)
           )
        then 'missing_coverage'
      when c.finished is null
           and (c.target <= now() or coalesce(c.retry_at <= now(), false))
        then 'capture_pending'
      else 'active_valid'
    end as window_state
  from scanner.odds_checks c
  join public.sc_games g on g.id = c.fid
)
select
  window_state,
  count(*) as windows_n,
  count(distinct fid) as fixtures_n
from classified
group by window_state
order by window_state;
