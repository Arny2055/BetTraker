-- Read-only actionable alert & real-cohort SLA diagnostic for capture windows (Issue #28).
-- Derives per-window enablement evidence directly from observed scanner.odds_checks (bounded by the
-- public capture policy migration floor 2026-12-17T00:00:00Z) and restricts eligible leagues to
-- leagues with real capture evidence (unless overridden in params).
-- Strictly separates:
--   - actionable_upcoming_* (g.kick > as_of, past 10m grace): ONLY actionable alerts; recapture_allowed=true
--   - historical_unrecoverable_* (g.kick <= as_of): post-mortem SLA miss ONLY; recapture_allowed=false
--   - source_verification_needed_post_kick: preserves #36 temporal guard; recapture_allowed=false
--   - excluded_pre_activation / excluded_ineligible_league / superseded_excluded_from_backlog: outside SLA
-- Zero writes, zero extra API calls, preserves all historical rows verbatim.
-- Do NOT commit live query outputs into the public repository.

with params as (
  select
    now() as as_of,
    '2026-12-17T00:00:00Z'::timestamptz as policy_floor,
    interval '10 minutes' as grace_period,
    interval '48 hours' as upcoming_horizon,
    null::integer[] as explicit_lids
),
central_windows(minutes_before) as (
  values (2880), (1440), (720), (360), (180), (60), (5)
),
window_activation as (
  select
    w.minutes_before,
    greatest(p.policy_floor, min(c.target)) as effective_from,
    (min(c.target) is not null) as has_activation_evidence
  from central_windows w
  cross join params p
  left join scanner.odds_checks c on c.minutes_before = w.minutes_before
  group by w.minutes_before, p.policy_floor
),
observed_lids as (
  select distinct g.lid
  from scanner.odds_checks c
  join public.sc_games g on g.id = c.fid
  where g.lid is not null
),
scoped_games as (
  select
    g.id as fid,
    g.lid,
    g.kick,
    g.status,
    case
      when g.kick is null then 'no_kickoff'
      when coalesce(g.status, '') in ('PST', 'SUSP', 'CANC', 'ABD', 'INT') then 'suspended_or_postponed'
      when p.explicit_lids is not null and not (g.lid = any(p.explicit_lids)) then 'ineligible_league'
      when p.explicit_lids is null and not exists (select 1 from observed_lids ol where ol.lid = g.lid) then 'ineligible_league'
      when g.kick > p.as_of + p.upcoming_horizon then 'beyond_upcoming_horizon'
      else 'eligible'
    end as game_scope
  from public.sc_games g
  cross join params p
),
expected as (
  select
    g.fid,
    g.lid,
    g.kick,
    wa.minutes_before,
    wa.has_activation_evidence,
    wa.effective_from,
    (g.kick - make_interval(mins => wa.minutes_before)) as expected_target
  from scoped_games g
  cross join window_activation wa
  cross join params p
  where g.game_scope = 'eligible'
    and (g.kick - make_interval(mins => wa.minutes_before)) <= p.as_of
),
classified as (
  select
    e.fid,
    e.minutes_before,
    case
      when not e.has_activation_evidence or e.expected_target < e.effective_from
        then 'excluded_pre_activation'
      when c.fid is not null and c.finished is not null and c.error is null
           and (c.finished >= e.kick or coalesce(c.provider_updated_at >= e.kick, false))
        then 'source_verification_needed_post_kick'
      -- Upcoming (match NOT started yet): actionable vs grace vs retry vs captured
      when e.kick > p.as_of and c.fid is null and e.expected_target <= p.as_of - p.grace_period
        then 'actionable_upcoming_missing'
      when e.kick > p.as_of and c.fid is null
        then 'upcoming_within_grace'
      when e.kick > p.as_of and c.finished is null and c.retry_at is not null and c.retry_at > p.as_of
        then 'actionable_pending_retry'
      when e.kick > p.as_of and c.finished is null and greatest(c.target, coalesce(c.retry_at, c.target)) <= p.as_of - p.grace_period
        then 'actionable_upcoming_overdue'
      when e.kick > p.as_of and c.finished is null
        then 'upcoming_within_grace'
      when e.kick > p.as_of and c.error is not null
        then 'actionable_upcoming_error'
      when e.kick > p.as_of
        then 'upcoming_captured_or_checked'
      -- Already kicked off (g.kick <= as_of): NEVER recapture!
      when c.fid is null
        then 'historical_unrecoverable_missing_after_kick'
      when c.finished is null
        then 'historical_unrecoverable_unfinished_after_kick'
      when c.error is not null
        then 'historical_unrecoverable_error_after_kick'
      else 'historical_captured_or_checked'
    end as alert_state
  from expected e
  cross join params p
  left join scanner.odds_checks c
    on c.fid = e.fid
   and c.kickoff = e.kick
   and c.minutes_before = e.minutes_before
),
superseded as (
  select c.fid
  from scanner.odds_checks c
  join public.sc_games g on g.id = c.fid
  where c.kickoff is distinct from g.kick
)
select
  alert_state,
  case
    when alert_state in ('actionable_upcoming_missing', 'actionable_upcoming_overdue', 'actionable_upcoming_error') then 'actionable'
    when alert_state in ('actionable_pending_retry', 'upcoming_within_grace') then 'monitor'
    when alert_state = 'source_verification_needed_post_kick' then 'integrity_audit'
    when alert_state like 'historical_unrecoverable_%' then 'postmortem_only'
    when alert_state like 'excluded_%' then 'excluded'
    else 'ok'
  end as alert_level,
  (alert_state in ('actionable_upcoming_missing', 'actionable_upcoming_overdue', 'actionable_upcoming_error')) as recapture_allowed,
  count(*) as windows_n,
  count(distinct fid) as fixtures_n
from classified
group by alert_state
union all
select 'excluded_' || game_scope, 'excluded', false, 0, count(*)
from scoped_games
where game_scope in ('ineligible_league', 'suspended_or_postponed')
group by game_scope
union all
select 'superseded_excluded_from_backlog', 'excluded', false, count(*), count(distinct fid)
from superseded
order by alert_state;
