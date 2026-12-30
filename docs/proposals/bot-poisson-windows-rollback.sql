-- Rollback for docs/proposals/bot-poisson-windows.sql (Issue #109).
-- Restores legacy signatures, function bodies, and removes rolling-window schema objects.
-- Existing season bots (poisson_window = 0) are preserved intact.

begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';

select pg_advisory_xact_lock(712092);
select pg_advisory_xact_lock(712093);

-- 1. Unpatch scanner.scan(), scanner.refresh_maher(), scanner.refresh_consensus(), public.sc_backtest_prices().
do $unpatch$
declare
  ddl text;
begin
  if to_regprocedure('scanner.scan()') is not null then
    ddl := pg_get_functiondef('scanner.scan()'::regprocedure);
    ddl := replace(
      ddl,
      'select * from public.sc_bots b where active and deleted_at is null and coalesce(b.poisson_window,0)=0 and scanner.bot_access_ok(b)',
      'select * from public.sc_bots b where active and deleted_at is null and scanner.bot_access_ok(b)'
    );
    ddl := replace(ddl, E'perform scanner.scan_poisson_windows();\n', '');
    execute ddl;
  end if;

  if to_regprocedure('scanner.refresh_maher(integer)') is not null then
    ddl := pg_get_functiondef('scanner.refresh_maher(integer)'::regprocedure);
    ddl := replace(ddl, 'perform scanner.refresh_poisson_windows(p_limit); ', '');
    execute ddl;
  end if;

  if to_regprocedure('scanner.refresh_consensus()') is not null then
    ddl := pg_get_functiondef('scanner.refresh_consensus()'::regprocedure);
    ddl := replace(ddl, 'num:=num+scanner.refresh_consensus_windows();', '');
    execute ddl;
  end if;

  if to_regprocedure('public.sc_backtest_prices(uuid,date,date,text,integer)') is not null then
    ddl := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
    ddl := replace(ddl, 'scanner.archive_start_for(scanner.model_history_key(b.model,b.poisson_window),house)', 'scanner.archive_start_for(b.model,house)');
    ddl := replace(ddl, 'scanner.r2_history_for_kicks(scanner.model_history_key(b.model,b.poisson_window),', 'scanner.r2_history_for_kicks(b.model,');
    ddl := replace(ddl, 'h.model=scanner.model_history_key(b.model,b.poisson_window)', 'h.model=b.model');
    ddl := replace(ddl, ',scanner.model_history_key(b.model,b.poisson_window) as model', ',b.model as model');
    ddl := replace(
      ddl,
      '((h.home_n>=scanner.model_min_samples(b.poisson_window) and h.away_n>=scanner.model_min_samples(b.poisson_window)) or (b.poisson_window=0 and h.home_n is null and h.away_n is null',
      '((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null'
    );
    ddl := replace(ddl, '''model'',b.model,''poisson_window'',b.poisson_window,', '''model'',b.model,');
    execute ddl;
  end if;
end $unpatch$;

-- 2. Restore legacy strategy signatures.
create or replace function scanner.ev_rules_signature(r jsonb)
returns text language sql immutable set search_path = '' as $$
  select 'v2:' || md5(jsonb_build_object(
    'model',r->'model','bookmaker',r->'bookmaker','leagues',r->'leagues',
    'markets',r->'markets','pmin',r->'pmin','pmax',r->'pmax',
    'omin',r->'omin','omax',r->'omax','emin',r->'emin','emax',r->'emax',
    'mode',r->'mode','scan_mode',r->'scan_mode','scan_hours',r->'scan_hours',
    'frequency_rules',coalesce(r->'frequency_rules','{}'::jsonb)
  )::text)
$$;
revoke all on function scanner.ev_rules_signature(jsonb) from public, anon, authenticated;

create or replace function scanner.copilot_strategy_signature(rules jsonb)
returns text language sql immutable set search_path = '' as $$
  select md5(jsonb_build_object(
    'leagues',rules->'leagues','markets',rules->'markets','pmin',rules->'pmin','pmax',rules->'pmax',
    'omin',rules->'omin','omax',rules->'omax','emin',rules->'emin','emax',rules->'emax',
    'mode',rules->'mode','scan_mode',rules->'scan_mode','scan_hours',rules->'scan_hours',
    'model',rules->'model','bookmaker',rules->'bookmaker','frequency_rules',coalesce(rules->'frequency_rules','{}'::jsonb)
  )::text)
$$;
revoke all on function scanner.copilot_strategy_signature(jsonb) from public, anon, authenticated;

-- 3. Restore scanner.freeze_model() without window snapshots.
create or replace function scanner.freeze_model()
returns trigger language plpgsql security definer set search_path = '' as $function$
begin
  if new.kickoff > now() then
    select b.probs, jsonb_build_object(
      'engine','geo_poisson_v1','at',now(),'data_policy','ft90-v1',
      'maher_source_signature',(select m.source_signature from scanner.maher_fits m where m.lid=b.lid and m.season=b.season),
      'home_lambda',b.x,'away_lambda',b.y,'home_n',b.hn,'away_n',b.an,'home',b.h,'away',b.a,'lid',b.lid,'season',b.season,
      'force_poisson_v1',jsonb_build_object('home_lambda',b.force_home,'away_lambda',b.force_away,'mu_home',b.mu_home,'mu_away',b.mu_away,'probabilities',b.force_probs),
      'maher_poisson_v1',jsonb_build_object('home_lambda',b.maher_home,'away_lambda',b.maher_away,'home_n',b.maher_home_n,'away_n',b.maher_away_n,'trained_at',b.maher_trained_at,'probabilities',b.maher_probs),
      'dixon_coles_poisson_v1',jsonb_build_object('home_lambda',b.dixon_home,'away_lambda',b.dixon_away,'home_n',b.dixon_home_n,'away_n',b.dixon_away_n,'rho',b.dixon_rho,'trained_at',b.dixon_trained_at,'source_maher_at',b.dixon_source_maher_at,'probabilities',b.dixon_probs),
      'cmp_poisson_v1',jsonb_build_object('home_mean',b.cmp_home,'away_mean',b.cmp_away,'home_n',b.cmp_home_n,'away_n',b.cmp_away_n,'nu',b.cmp_nu,'trained_at',b.cmp_trained_at,'source_maher_at',b.cmp_source_maher_at,'probabilities',b.cmp_probs),
      'consensus_v1',jsonb_build_object('probabilities',b.consensus_probs,'weights',b.consensus_weights,'trained_at',b.consensus_trained_at)
    )
    into new.probabilities, new.model_snapshot
    from public.sc_board b where b.id = new.fid and b.status = 'NS' and b.kick = new.kickoff;
  end if;
  return new;
end
$function$;

-- 4. Restore pre-109 scanner.yield_silent(), public.sc_bot_possibles(), and profit reporting RPCs
--    before dropping scanner.model_history_key and public.sc_bots.poisson_window.
create or replace function scanner.yield_silent(b public.sc_bots, l integer, m text)
returns boolean language sql stable set search_path = '' as $$
  select case when not b.auto_mute then false else
  (select case when count(*) < b.mute_sample then b.mute_wait else sum(p.profit) * 100 < b.mute_yield * count(*) end
   from public.sc_picks p join public.sc_games g on g.id = p.fid
   where p.bot = b.id and g.lid = l and p.rules->>'model' = m and p.eval_state = 'eligible' and p.profit <> 0) end
$$;
revoke all on function scanner.yield_silent(public.sc_bots, integer, text) from public, anon, authenticated;

create or replace function public.sc_bot_possibles(target uuid)
returns jsonb language plpgsql stable security definer
set search_path = ''
set statement_timeout = '10s'
as $$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots%rowtype;
  as_of timestamptz := now();
  local_day date := (as_of at time zone 'America/Mexico_City')::date;
  end_at timestamptz := (local_day + 3)::timestamp at time zone 'America/Mexico_City';
  has_band_cfg boolean := to_regclass('scanner.band_config') is not null
    and to_regprocedure('scanner.band_range_silent(public.sc_bots,text,text,numeric,numeric)') is not null;
  result jsonb;
begin
  if uid is null then raise insufficient_privilege; end if;
  select * into b from public.sc_bots x
  where x.id = target and x.owner = uid and x.deleted_at is null;
  if not found then raise insufficient_privilege; end if;
  if not b.active or not coalesce(scanner.bot_access_ok(b), false) then
    return jsonb_build_object('as_of', as_of, 'state', 'paused', 'rows', '[]'::jsonb);
  end if;

  with boards as materialized (
    select g.id, g.lid, g.home, g.away, g.kick, g.hn, g.an,
      case b.model
        when 'geo_poisson_v1' then g.probs
        when 'force_poisson_v1' then g.force_probs
        when 'maher_poisson_v1' then g.maher_probs
        when 'dixon_coles_poisson_v1' then g.dixon_probs
        when 'cmp_poisson_v1' then g.cmp_probs
        when 'consensus_v1' then g.consensus_probs
      end as model_probs
    from public.sc_board g
    where g.status = 'NS' and g.kick > as_of and g.kick < end_at
      and g.lid = any(b.leagues)
      and not (g.lid = any(b.muted_leagues))
      and (b.model in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn >= 4 and g.an >= 4))
      and (
        b.scan_mode = 'continuous48'
        or (b.scan_mode = 'window24' and g.kick >= as_of + interval '5 minutes')
        or (b.scan_mode = 'hours' and (
          exists (select 1 from unnest(scanner.scan_hours_slots(b.scan_hours)) s(minutes_before)
            where g.kick - make_interval(mins => s.minutes_before) >= as_of)
          or exists (select 1 from scanner.odds_checks c
            where c.fid = g.id and c.kickoff = g.kick and c.evaluated_at is null and c.error is null
              and c.minutes_before = any(scanner.scan_hours_slots(b.scan_hours))
              and c.target between as_of - interval '10 minutes' and as_of)
        ))
      )
  ), raw_quotes as materialized (
    select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot
    from boards g join public.sc_prices p on p.fid = g.id
    join lateral (
      select s.frequency_snapshot from scanner.odds_checks s
      where s.fid = g.id and s.kickoff = g.kick and s.finished = p.seen and s.error is null
        and scanner.odds_source_usable(s.provider_checked, s.provider_updated_at, s.finished, as_of)
        and scanner.book_price(s.book_prices, s.quotes, p.book, p.market) = p.price
      limit 1
    ) c on true
    where b.bookmaker is null and p.seen > as_of - interval '6 hours' and p.price > 1
      and p.market in ('1','X','2','O','U','Y','N')
    union all
    select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot
    from boards g cross join lateral (
      select s.finished, s.book_prices, s.frequency_snapshot, s.provider_checked, s.provider_updated_at
      from scanner.odds_checks s
      where s.fid = g.id and s.kickoff = g.kick and s.error is null
        and s.finished > as_of - interval '6 hours' and s.finished <= as_of
      order by s.finished desc, s.minutes_before asc limit 1
    ) c cross join lateral (
      select key as market, value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
      where key in ('1','X','2','O','U','Y','N') and value::numeric > 1
    ) p
    where b.bookmaker is not null
      and scanner.odds_source_usable(c.provider_checked, c.provider_updated_at, c.finished, as_of)
  ), modeled as (
    select q.*, case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end as family,
      case b.model
        when 'frequency_pure_v1' then case when q.frequency_snapshot is not null then '{}'::jsonb end
        when 'frequency_bayes_v1' then scanner.frequency_bayes_v1(q.frequency_snapshot)
        else q.model_probs
      end as pr
    from raw_quotes q
  ), ranked as (
    select q.*, min(price) over w as lo, max(price) over w as hi, count(*) over w as cnt,
      (pr->>market)::numeric as prob, 100 * (price * (pr->>market)::numeric - 1) as ev
    from modeled q where pr is not null
    window w as (partition by id, family)
  ), eligible as materialized (
    select r.* from ranked r
    left join scanner.bt_league_scope bt_scope on bt_scope.bot = b.id
    where r.market = any(b.markets)
      and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and (b.model = 'frequency_pure_v1' or (r.prob * 100 between b.pmin and b.pmax and r.ev between b.emin and b.emax))
      and r.price between b.omin and b.omax
      and scanner.frequency_pass_v2(b.frequency_rules, r.market, r.frequency_snapshot)
      and (b.mode = 'all' or (r.cnt = case when r.family = 1 then 3 else 2 end
        and ((b.mode in ('min','both') and r.price = r.lo) or (b.mode in ('max','both') and r.price = r.hi))))
      and not exists (select 1 from public.sc_picks p
        where p.bot = b.id and p.fid = r.id and p.market = r.market and p.entry_kick = r.kick)
  ), yield_gates as materialized (
    select k.lid, scanner.yield_silent(b, k.lid, b.model) as blocked
    from (select distinct lid from eligible) k
  ), ev_gates as materialized (
    select k.bucket, scanner.ev_range_silent(b, b.model, k.ev) as blocked
    from (select scanner.ev_bucket_key(ev) as bucket, min(ev) as ev from eligible group by 1) k
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'fid', r.id, 'lid', r.lid, 'home', r.home, 'away', r.away, 'kick', r.kick,
    'day', (r.kick at time zone 'America/Mexico_City')::date - local_day,
    'market', r.market, 'price', r.price, 'book', r.book, 'prob', r.prob, 'ev', r.ev, 'seen', r.seen
  ) order by r.kick, r.id, r.market), '[]'::jsonb)
  into result
  from eligible r join yield_gates y on y.lid = r.lid
  join ev_gates e on e.bucket is not distinct from scanner.ev_bucket_key(r.ev)
  where not y.blocked and not e.blocked
    and (
      not has_band_cfg
      or not exists (
        select 1 from scanner.band_config c
        where c.bot = b.id and c.enabled
          and scanner.band_range_silent(b, c.dim, b.model, r.prob, r.price)
      )
    );

  return jsonb_build_object('as_of', as_of, 'state', 'ok', 'rows', result);
end
$$;
revoke all on function public.sc_bot_possibles(uuid) from public, anon, authenticated;
grant execute on function public.sc_bot_possibles(uuid) to authenticated;

do $$
begin
  if to_regprocedure('public.sc_ev_profit_by_model()') is not null then
    execute $fn$
      create or replace function public.sc_ev_profit_by_model()
      returns jsonb language plpgsql stable security definer
      set search_path = ''
      set statement_timeout = '10s'
      as $body$
      declare
        uid uuid := scanner.verified_account();
        result jsonb;
      begin
        if uid is null or not coalesce(scanner.has_access(uid,'ev_filter'),false) then
          raise insufficient_privilege;
        end if;
        with eligible_bots as materialized (
          select b.id, b.markets
          from public.sc_bots b join scanner.bot_ev_filter f on f.bot = b.id and f.enabled
          where b.owner = uid and b.deleted_at is null and b.active
            and b.model <> 'frequency_pure_v1' and coalesce(scanner.bot_access_ok(b), false)
            and cardinality(b.markets) > 0
        ), delivered as (
          select d.model, p.profit, p.eval_state
          from eligible_bots b
          join scanner.bot_ev_decisions d on d.bot = b.id and d.market = any(b.markets)
          join public.sc_picks p on (p.bot, p.fid, p.market, p.entry_kick) = (d.bot, d.fid, d.market, d.entry_kick)
            and p.rules->>'model' = d.model and p.price = d.price
            and p.book is not distinct from d.book and p.ev is not distinct from d.ev
            and p.seen is not distinct from d.seen
          where exists (
            select 1 from scanner.alerts a
            where (a.bot, a.fid, a.market, a.kick) = (d.bot, d.fid, d.market, d.entry_kick)
              and a.model = d.model and a.price = d.price
              and a.book is not distinct from d.book and a.ev is not distinct from d.ev
              and a.seen is not distinct from d.seen
              and a.state = 'sent' and a.sent_at is not null and a.message_id > 0
              and a.sent_at >= case when d.last_decision = 'pass' then d.last_decided_at
                when d.last_decision is null and d.decision = 'pass' then d.decided_at end
          )
        ), grouped as (
          select model, count(*) as sent,
            count(*) filter(where eval_state = 'eligible' and profit > 0) as wins,
            count(*) filter(where eval_state = 'eligible' and profit < 0) as losses,
            count(*) filter(where eval_state = 'eligible' and profit = 0) as voids,
            count(*) filter(where eval_state = 'eligible' and profit is null) as pending,
            count(*) filter(where eval_state is distinct from 'eligible') as excluded,
            coalesce(sum(profit) filter(where eval_state = 'eligible' and profit <> 0), 0) as profit
          from delivered group by model
        )
        select jsonb_build_object('as_of', now(), 'bot_count', (select count(*) from eligible_bots),
          'rows', coalesce((select jsonb_agg(to_jsonb(g) order by g.profit desc, g.model) from grouped g), '[]'::jsonb))
        into result;
        return result;
      end
      $body$;
    $fn$;
  end if;

  if to_regprocedure('public.sc_filter_combination_profit()') is not null then
    execute $fn$
      create or replace function public.sc_filter_combination_profit()
      returns jsonb language plpgsql stable security definer
      set search_path = ''
      set statement_timeout = '10s'
      as $body$
      declare
        uid uuid := scanner.verified_account();
        result jsonb;
      begin
        if uid is null or not coalesce(scanner.has_access(uid,'ev_filter'),false) then
          raise insufficient_privilege;
        end if;
        with eligible_bots as materialized (
          select b.id, b.markets
          from public.sc_bots b
          where b.owner = uid and b.active and b.deleted_at is null
            and coalesce(scanner.bot_access_ok(b), false) and cardinality(b.markets) > 0
            and ((b.model <> 'frequency_pure_v1' and exists (
              select 1 from scanner.bot_ev_filter f where f.bot = b.id and f.enabled
            )) or exists (
              select 1 from scanner.band_config f where f.bot = b.id and f.enabled
                and (f.dim = 'odds' or (f.dim = 'prob' and b.model <> 'frequency_pure_v1'))
            ))
        ), delivered as (
          select p.bot, p.fid, p.market, p.entry_kick, p.rules, p.created, p.seen,
            p.rules->>'model' as model, p.profit, p.eval_state, ack.sent_at
          from eligible_bots b
          join public.sc_picks p on p.bot = b.id and p.market = any(b.markets)
          cross join lateral (
            select max(a.sent_at) as sent_at from scanner.alerts a
            where (a.bot, a.fid, a.market, a.kick) = (p.bot, p.fid, p.market, p.entry_kick)
              and a.model = p.rules->>'model' and a.price = p.price
              and a.book is not distinct from p.book and a.prob is not distinct from p.prob
              and a.ev is not distinct from p.ev and a.seen is not distinct from p.seen
              and a.state = 'sent' and a.message_id > 0 and a.sent_at >= p.created
          ) ack
          where ack.sent_at is not null
        ), classified as materialized (
          select d.model, d.profit, d.eval_state,
            case when l.mask between 1 and 7 and l.passed = l.mask
              and l.model = d.model and l.sig = scanner.ev_rules_signature(d.rules)
              and d.seen <= l.observed_at and d.created <= l.observed_at
              and l.observed_at < d.entry_kick and l.observed_at <= d.sent_at
              then l.mask end as mask
          from delivered d
          left join scanner.band_log l on (l.bot, l.fid, l.market, l.kick) = (d.bot, d.fid, d.market, d.entry_kick)
        ), grouped as (
          select mask, model, count(*) as sent,
            count(*) filter(where eval_state = 'eligible' and profit > 0) as wins,
            count(*) filter(where eval_state = 'eligible' and profit < 0) as losses,
            count(*) filter(where eval_state = 'eligible' and profit = 0) as voids,
            count(*) filter(where eval_state = 'eligible' and profit is null) as pending,
            count(*) filter(where eval_state is distinct from 'eligible') as excluded,
            coalesce(sum(profit) filter(where eval_state = 'eligible' and profit <> 0), 0) as profit
          from classified where mask is not null group by mask, model
        )
        select jsonb_build_object('as_of', now(), 'bot_count', (select count(*) from eligible_bots),
          'verified_sent', (select count(*) from classified),
          'unclassified', (select count(*) from classified where mask is null),
          'rows', coalesce((select jsonb_agg(to_jsonb(g) order by g.mask, g.model) from grouped g), '[]'::jsonb))
        into result;
        return result;
      end
      $body$;
    $fn$;
  end if;
end $$;

-- 5. Drop rolling-window routines, table, indexes, and bot column.
drop function if exists scanner.scan_poisson_windows(timestamptz);
drop function if exists scanner.poisson_window_fixture(integer, integer, integer, integer, timestamptz, integer, timestamptz);
drop function if exists scanner.refresh_consensus_windows();
drop function if exists scanner.refresh_poisson_windows(integer);
drop function if exists scanner.fit_poisson_window(integer, integer, integer);
drop function if exists scanner.window_training_games(integer, timestamptz);
drop function if exists scanner.model_min_samples(integer);
drop function if exists scanner.model_history_key(text, integer);

drop table if exists scanner.poisson_window_fits;
drop index if exists public.sc_games_lid_ft_kick_idx;
drop index if exists scanner.prev_season_fixtures_lid_ft_kick_idx;

alter table public.sc_bots drop constraint if exists sc_bots_poisson_window_check;
alter table public.sc_bots drop column if exists poisson_window;

notify pgrst, 'reload schema';
commit;
