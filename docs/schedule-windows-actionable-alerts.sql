-- Read-only actionable alert & real-cohort SLA diagnostic for capture windows (Issue #28).
-- Fixes vs previous draft:
--   1. Per-window grace bounded strictly BEFORE kickoff (5m -> 2m grace, capped at kick - 1m)
--      so the 5-minute closing window CAN trigger actionable_upcoming_missing/overdue pre-kick.
--   2. Rejects already-started match statuses (1H/HT/2H/ET/BT/P/LIVE/FT/AET/PEN) even if
--      sc_games.kick is stale in the future -> already_started_stale_kickoff_no_recapture.
--   3. Separates configured active leagues (public.sc_leagues.active) from observed league x window
--      evidence: active leagues with zero captures are reported explicitly as
--      unknown_enablement_no_league_window_evidence (NEVER silently hidden).
--   4. Incorporates #42 numeric quote validity on supported keys + #36 post-kick temporal guard,
--      and distinguishes late prospective repair (never overwrite horizon / never fabricate CLV)
--      from forbidden retrospective reconstruction.
-- Zero writes, zero extra API calls, preserves all historical rows verbatim.
-- Do NOT commit live query outputs into the public repository.

with params as (
  select
    now() as as_of,
    '2026-12-17T00:00:00Z'::timestamptz as policy_floor,
    interval '48 hours' as upcoming_horizon,
    null::integer[] as explicit_lids
),
central_windows(minutes_before, grace_period) as (
  values
    (2880, interval '10 minutes'),
    (1440, interval '10 minutes'),
    (720,  interval '10 minutes'),
    (360,  interval '10 minutes'),
    (180,  interval '8 minutes'),
    (60,   interval '5 minutes'),
    (5,    interval '2 minutes')
),
supported_keys(k) as (
  values
    ('1'), ('X'), ('2'),
    ('O1.5'), ('U1.5'), ('O2.5'), ('U2.5'), ('O3.5'), ('U3.5'),
    ('BTTS_Y'), ('BTTS_N'),
    ('home'), ('draw'), ('away'), ('over'), ('under'), ('yes'), ('no')
),
league_window_activation as (
  select
    g.lid,
    c.minutes_before,
    greatest(p.policy_floor, min(c.target)) as effective_from
  from scanner.odds_checks c
  join public.sc_games g on g.id = c.fid
  cross join params p
  where g.lid is not null
  group by g.lid, c.minutes_before, p.policy_floor
),
scoped_games as (
  select
    g.id as fid,
    g.lid,
    g.kick,
    coalesce(g.status, 'NS') as status,
    case
      when g.kick is null then 'no_kickoff'
      when coalesce(g.status, '') in ('PST', 'SUSP', 'CANC', 'ABD', 'INT') then 'suspended_or_postponed'
      when p.explicit_lids is not null and not (g.lid = any(p.explicit_lids)) then 'inactive_league'
      when p.explicit_lids is null and coalesce(l.active, false) is not true then 'inactive_league'
      when g.kick > p.as_of + p.upcoming_horizon then 'beyond_upcoming_horizon'
      else 'active_catalog'
    end as game_scope
  from public.sc_games g
  left join public.sc_leagues l on l.id = g.lid
  cross join params p
),
expected as (
  select
    g.fid,
    g.lid,
    g.kick,
    g.status,
    w.minutes_before,
    w.grace_period,
    lwa.effective_from as lw_effective_from,
    (g.kick - make_interval(mins => w.minutes_before)) as expected_target,
    least((g.kick - make_interval(mins => w.minutes_before)) + w.grace_period, g.kick - interval '1 minute') as grace_deadline,
    (g.kick > p.as_of and g.status in ('NS', 'TBD')) as is_truly_upcoming,
    (g.kick > p.as_of and g.status not in ('NS', 'TBD')) as is_started_with_stale_kick
  from scoped_games g
  cross join central_windows w
  cross join params p
  left join league_window_activation lwa
    on lwa.lid = g.lid
   and lwa.minutes_before = w.minutes_before
  where g.game_scope = 'active_catalog'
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
    ) as has_supported_numeric_price
  from scanner.odds_checks c
),
classified as (
  select
    e.fid,
    e.minutes_before,
    case
      when e.lw_effective_from is null
        then 'unknown_enablement_no_league_window_evidence'
      when e.expected_target < e.lw_effective_from
        then 'excluded_pre_activation'
      when c.fid is not null and c.finished is not null and c.error is null
           and (c.finished >= e.kick or coalesce(c.provider_updated_at >= e.kick, false))
        then 'source_verification_needed_post_kick'
      when e.is_started_with_stale_kick
        then 'already_started_stale_kickoff_no_recapture'
      -- Truly upcoming (status NS/TBD AND kick > as_of): per-window grace strictly before kick!
      when e.is_truly_upcoming and c.fid is null and p.as_of >= e.grace_deadline
        then 'actionable_upcoming_missing'
      when e.is_truly_upcoming and c.fid is null
        then 'upcoming_within_grace'
      when e.is_truly_upcoming and c.finished is null and c.retry_at is not null and c.retry_at > p.as_of
        then 'actionable_pending_retry'
      when e.is_truly_upcoming and c.finished is null and greatest(e.grace_deadline, coalesce(c.retry_at, e.grace_deadline)) <= p.as_of
        then 'actionable_upcoming_overdue'
      when e.is_truly_upcoming and c.finished is null
        then 'upcoming_within_grace'
      when e.is_truly_upcoming and c.error is not null
        then 'actionable_upcoming_error'
      when e.is_truly_upcoming and q.is_malformed_json
        then 'upcoming_invalid_quotes_payload'
      when e.is_truly_upcoming and q.has_supported_numeric_price is true
           and c.provider_checked is true
           and c.provider_updated_at is not null
           and c.provider_updated_at < e.kick
        then 'upcoming_captured_valid_numeric_verified'
      when e.is_truly_upcoming and q.is_empty_json and c.provider_checked is true
        then 'upcoming_captured_empty_verified'
      when e.is_truly_upcoming
        then 'upcoming_captured_unverified_or_shape_only'
      -- Already kicked off (kick <= as_of): NEVER recapture!
      when c.fid is null
        then 'historical_unrecoverable_missing_after_kick'
      when c.finished is null
        then 'historical_unrecoverable_unfinished_after_kick'
      when c.error is not null
        then 'historical_unrecoverable_error_after_kick'
      when q.has_supported_numeric_price is true and c.provider_checked is true and c.provider_updated_at < e.kick
        then 'historical_captured_valid_numeric_verified'
      else 'historical_captured_other'
    end as alert_state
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
select
  alert_state,
  case
    when alert_state in ('actionable_upcoming_missing', 'actionable_upcoming_overdue', 'actionable_upcoming_error') then 'actionable'
    when alert_state in ('actionable_pending_retry', 'upcoming_within_grace') then 'monitor'
    when alert_state in ('source_verification_needed_post_kick', 'already_started_stale_kickoff_no_recapture', 'upcoming_invalid_quotes_payload') then 'integrity_audit'
    when alert_state = 'unknown_enablement_no_league_window_evidence' then 'unknown_enablement'
    when alert_state like 'historical_unrecoverable_%' then 'postmortem_only'
    when alert_state like 'excluded_%' then 'excluded'
    else 'ok'
  end as alert_level,
  (alert_state in ('actionable_upcoming_missing', 'actionable_upcoming_overdue', 'actionable_upcoming_error')) as recapture_allowed,
  case
    when alert_state in ('actionable_upcoming_missing', 'actionable_upcoming_overdue', 'actionable_upcoming_error')
      then 'late_prospective_repair_only'
    else 'forbidden_retrospective'
  end as recapture_mode,
  count(*) as windows_n,
  count(distinct fid) as fixtures_n
from classified
group by alert_state
union all
select 'excluded_' || game_scope, 'excluded', false, 'forbidden_retrospective', 0, count(*)
from scoped_games
where game_scope in ('inactive_league', 'suspended_or_postponed')
group by game_scope
union all
select 'superseded_excluded_from_backlog', 'excluded', false, 'forbidden_retrospective', count(*), count(distinct fid)
from superseded
order by alert_state;
