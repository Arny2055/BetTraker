-- Issue #62: verified EV seed, stable strategy identity and minimum sample.
-- Existing v1 seeds are retained but not trusted; regenerate them via Backtesting.
-- Version the strategy, not the mutable bot row (name, active, timestamps, etc.).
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

-- Count each fixture/selection once; contradictory duplicate observations are excluded.
-- Only evidence available before the seed cut-off is admitted.
create or replace function scanner.ev_seed_buckets(series jsonb, cutoff timestamptz)
returns jsonb language sql immutable set search_path = '' as $$
  with raw as (
    select distinct v->>0 as fid, v->>2 as market,
      (v->>3)::numeric as net, (v->>5)::numeric as kick,
      (v->>6)::numeric as observed, (v->>7)::numeric as known,
      (v->9->>1)::numeric as ev
    from jsonb_array_elements(coalesce(series,'[]'::jsonb)) v
    where jsonb_typeof(v->0)='number' and jsonb_typeof(v->2)='string'
      and jsonb_typeof(v->3)='number' and jsonb_typeof(v->5)='number'
      and jsonb_typeof(v->6)='number' and jsonb_typeof(v->7)='number'
      and jsonb_typeof(v->9->1)='number'
  ), eligible as (
    select fid, market, min(ev) as ev, min(net) as net
    from raw
    group by fid, market
    having count(*)=1 and bool_and(net<>0 and observed<kick and known>kick
      and known<=extract(epoch from cutoff))
  ), agg as (
    select scanner.ev_bucket_key(ev) as key, count(*)::integer as n, sum(net) as net
    from eligible group by 1
  )
  select coalesce(jsonb_object_agg(key,jsonb_build_object('n',n,'net',net)),'{}'::jsonb)
  from agg where key is not null
$$;
revoke all on function scanner.ev_seed_buckets(jsonb,timestamptz) from public, anon, authenticated;

create or replace function scanner.ev_range_silent(b public.sc_bots, p_model text, p_ev numeric)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  cfg scanner.bot_ev_filter%rowtype;
  bucket text;
  bot_sig text;
  seed_valid boolean;
  seed_n integer := 0;
  seed_net numeric := 0;
  live_n integer := 0;
  live_net numeric := 0;
  total_n integer;
  total_net numeric;
  total_profit numeric;
begin
  select * into cfg from scanner.bot_ev_filter where bot = b.id;
  if not found or not cfg.enabled then
    return false;
  end if;

  bucket := scanner.ev_bucket_key(p_ev);
  if bucket is null then
    return true;
  end if;

  bot_sig := scanner.ev_rules_signature(to_jsonb(b));
  seed_valid := cfg.seed_cutoff is not null
    and cfg.seed_model is not distinct from p_model
    and cfg.seed_signature is not distinct from bot_sig
    and cfg.seed_house is not distinct from (to_jsonb(b)->>'bookmaker');

  if seed_valid and cfg.seed_buckets ? bucket then
    seed_n := coalesce((cfg.seed_buckets -> bucket ->> 'n')::integer, 0);
    seed_net := coalesce((cfg.seed_buckets -> bucket ->> 'net')::numeric, 0);
  end if;

  select count(*)::integer, coalesce(sum(p.profit), 0)::numeric
  into live_n, live_net
  from public.sc_picks p
  where p.bot = b.id
    and p.rules ->> 'model' = p_model
    and scanner.ev_rules_signature(p.rules) = bot_sig
    and p.created < p.entry_kick
    and exists (
      select 1 from public.sc_games g join scanner.bt_results t
        on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag
      where g.id=p.fid and g.kick=p.entry_kick and g.status in ('FT','AET','PEN')
        and t.known_at>g.kick and t.known_at<=now()
    )
    and p.eval_state = 'eligible'
    and p.profit is not null
    and p.profit <> 0
    and p.ev is not null
    and scanner.ev_bucket_key(p.ev) = bucket
    and (not seed_valid or p.entry_kick >= cfg.seed_cutoff);

  total_n := seed_n + live_n;
  total_net := seed_net + live_net;
  total_profit := total_net * coalesce(b.stake, 1);

  return not (total_n >= greatest(30,cfg.min_sample) and total_net > 0 and total_profit >= cfg.min_profit);
end
$$;
revoke all on function scanner.ev_range_silent(public.sc_bots, text, numeric) from public, anon, authenticated;

create or replace function scanner.bot_ev_filter_status(b public.sc_bots)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  cfg scanner.bot_ev_filter%rowtype;
  has_cfg boolean := false;
  bot_sig text := scanner.ev_rules_signature(to_jsonb(b));
  v_enabled boolean := false;
  v_min_sample integer := 30;
  v_min_profit numeric := 5;
  v_revision bigint := 0;
  v_seed_valid boolean := false;
  v_seed_buckets jsonb := '{}'::jsonb;
  v_seed_cutoff timestamptz := null;
  v_buckets jsonb;
begin
  select * into cfg from scanner.bot_ev_filter where bot = b.id;
  if found then
    has_cfg := true;
    v_enabled := cfg.enabled;
    v_min_sample := greatest(30,cfg.min_sample);
    v_min_profit := cfg.min_profit;
    v_revision := cfg.revision;
    v_seed_valid := cfg.seed_cutoff is not null
      and cfg.seed_model is not distinct from b.model
      and cfg.seed_signature is not distinct from bot_sig
    and cfg.seed_house is not distinct from (to_jsonb(b)->>'bookmaker');
    if v_seed_valid then
      v_seed_buckets := cfg.seed_buckets;
      v_seed_cutoff := cfg.seed_cutoff;
    end if;
  end if;

  with defs(pos, key) as (
    values
      (1, 'lt_-30'), (2, '-30_-20'), (3, '-20_-15'), (4, '-15_-10'),
      (5, '-10_-5'), (6, '-5_-3'), (7, '-3_0'), (8, '0_3'),
      (9, '3_5'), (10, '5_10'), (11, '10_15'), (12, '15_20'),
      (13, '20_30'), (14, 'gte_30')
  ),
  live_agg as (
    select
      scanner.ev_bucket_key(p.ev) as key,
      count(*)::integer as n,
      coalesce(sum(p.profit), 0)::numeric as net
    from public.sc_picks p
    where p.bot = b.id
      and p.rules ->> 'model' = b.model
    and scanner.ev_rules_signature(p.rules) = bot_sig
    and p.created < p.entry_kick
    and exists (
      select 1 from public.sc_games g join scanner.bt_results t
        on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag
      where g.id=p.fid and g.kick=p.entry_kick and g.status in ('FT','AET','PEN')
        and t.known_at>g.kick and t.known_at<=now()
    )
      and p.eval_state = 'eligible'
      and p.profit is not null
      and p.profit <> 0
      and p.ev is not null
      and (not v_seed_valid or p.entry_kick >= v_seed_cutoff)
    group by 1
  ),
  combined as (
    select
      d.pos,
      d.key,
      coalesce((v_seed_buckets -> d.key ->> 'n')::integer, 0) as seed_n,
      coalesce((v_seed_buckets -> d.key ->> 'net')::numeric, 0) as seed_net,
      coalesce(l.n, 0) as live_n,
      coalesce(l.net, 0) as live_net
    from defs d
    left join live_agg l on l.key = d.key
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'key', c.key,
        'seed_n', c.seed_n,
        'live_n', c.live_n,
        'total_n', c.seed_n + c.live_n,
        'profit', round((c.seed_net + c.live_net) * b.stake, 4),
        'yield_pct', case when (c.seed_n + c.live_n) > 0 then round(100 * (c.seed_net + c.live_net) / (c.seed_n + c.live_n), 2) else null end,
        'active', (
          (c.seed_n + c.live_n) >= v_min_sample
          and (c.seed_net + c.live_net) > 0
          and ((c.seed_net + c.live_net) * b.stake) >= v_min_profit
        )
      )
      order by c.pos
    ) filter (where (c.seed_n + c.live_n) > 0),
    '[]'::jsonb
  )
  into v_buckets
  from combined c;

  return jsonb_build_object(
    'enabled', v_enabled,
    'min_sample', v_min_sample,
    'min_profit', v_min_profit,
    'revision', v_revision,
    'signature', bot_sig,
    'seed_valid', v_seed_valid,
    'seed_first_day', case when has_cfg then cfg.seed_first_day else null end,
    'seed_last_day', case when has_cfg then cfg.seed_last_day else null end,
    'seed_house', case when has_cfg then cfg.seed_house else null end,
    'seed_cutoff', case when has_cfg then cfg.seed_cutoff else null end,
    'updated_at', case when has_cfg then cfg.updated_at else null end,
    'buckets', v_buckets
  );
end
$$;
revoke all on function scanner.bot_ev_filter_status(public.sc_bots) from public, anon, authenticated;

create or replace function public.sc_bot_ev_filter(
  target uuid,
  operation text default 'get',
  enabled boolean default null,
  min_sample integer default 30,
  first_day date default null,
  last_day date default null,
  house text default null,
  expected_revision bigint default null,
  min_profit numeric default 5
) returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '30s'
as $$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots%rowtype;
  cur jsonb;
  bot_sig text;
  report jsonb;
  seed_map jsonb := '{}'::jsonb;
  v_cutoff timestamptz;
  v_house text;
  expired_unsent integer := 0;
begin
  if uid is null then
    raise insufficient_privilege;
  end if;

  select * into b
  from public.sc_bots
  where id = target and owner = uid and deleted_at is null;
  if not found then
    raise exception 'Bot no disponible' using errcode = '42501';
  end if;

  cur := scanner.bot_ev_filter_status(b);
  if operation = 'get' then
    return cur;
  end if;

  if operation not in ('toggle', 'seed_and_enable', 'clear_seed') then
    raise exception 'Acción no válida';
  end if;

  if expected_revision is null or expected_revision <> (cur ->> 'revision')::bigint then
    raise exception 'La configuración cambió. Actualiza el bot.';
  end if;

  if min_sample is null or min_sample not between 30 and 5000 then
    raise exception 'La muestra mínima debe estar entre 30 y 5000 señales.';
  end if;

  if min_profit is null or min_profit < 0 or min_profit > 100000000 then
    raise exception 'El Profit mínimo debe ser mayor o igual a 0.';
  end if;

  bot_sig := scanner.ev_rules_signature(to_jsonb(b));

  if operation = 'seed_and_enable' then
    if b.model = 'frequency_pure_v1' then
      raise exception 'El filtro por rangos de EV no aplica a Frecuencia pura (no calcula EV).';
    end if;
    if first_day is null or last_day is null or first_day > last_day
       or last_day >= (now() at time zone 'America/Mexico_City')::date + 1 then
      raise exception 'Revisa las fechas del backtesting.';
    end if;
    v_house := case when house is null then (to_jsonb(b)->>'bookmaker') else nullif(house, '') end;
    if v_house is distinct from (to_jsonb(b)->>'bookmaker') then
      raise exception 'El Backtesting debe utilizar la misma casa de apuestas del bot.';
    end if;
    v_cutoff := least(now(), (last_day + 1)::timestamp at time zone 'America/Mexico_City');

    report := public.sc_backtest_prices(target, first_day, last_day, house, 0);
    if not (report ? 'house') or (report->>'house') is distinct from v_house then
      raise exception 'El Backtesting no acredita la casa de apuestas del bot.';
    end if;

    seed_map := scanner.ev_seed_buckets(report->'series', v_cutoff);
    if seed_map = '{}'::jsonb then
      raise exception 'No hay historial con EV y resultados confirmados antes del corte. Revisa el periodo y los permisos de Backtesting.';
    end if;
  end if;

  perform pg_advisory_xact_lock(712092);
  perform pg_advisory_xact_lock(712093);

  select * into b
  from public.sc_bots
  where id = target and owner = uid and deleted_at is null
  for update;
  if not found then
    raise insufficient_privilege;
  end if;

  -- Revalidate after acquiring the scanner locks and the bot row lock.
  if scanner.ev_rules_signature(to_jsonb(b)) is distinct from bot_sig
     or expected_revision is distinct from coalesce((select f.revision from scanner.bot_ev_filter f where f.bot=target),0) then
    raise exception 'La configuración cambió. Actualiza el bot.';
  end if;

  if operation = 'toggle' then
    insert into scanner.bot_ev_filter(bot, enabled, min_sample, min_profit, updated_at)
    values (target, coalesce(enabled, true), min_sample, min_profit, clock_timestamp())
    on conflict (bot) do update set
      enabled = coalesce(excluded.enabled, scanner.bot_ev_filter.enabled),
      min_sample = excluded.min_sample,
      min_profit = excluded.min_profit,
      revision = scanner.bot_ev_filter.revision + 1,
      updated_at = clock_timestamp();
  elsif operation = 'seed_and_enable' then
    insert into scanner.bot_ev_filter(
      bot, enabled, min_sample, min_profit, seed_model, seed_signature, seed_cutoff,
      seed_first_day, seed_last_day, seed_house, seed_buckets, updated_at
    )
    values (
      target, true, min_sample, min_profit, b.model, bot_sig, v_cutoff,
      first_day, last_day, v_house, seed_map, clock_timestamp()
    )
    on conflict (bot) do update set
      enabled = true,
      min_sample = excluded.min_sample,
      min_profit = excluded.min_profit,
      seed_model = excluded.seed_model,
      seed_signature = excluded.seed_signature,
      seed_cutoff = excluded.seed_cutoff,
      seed_first_day = excluded.seed_first_day,
      seed_last_day = excluded.seed_last_day,
      seed_house = excluded.seed_house,
      seed_buckets = excluded.seed_buckets,
      revision = scanner.bot_ev_filter.revision + 1,
      updated_at = clock_timestamp();
  elsif operation = 'clear_seed' then
    update scanner.bot_ev_filter set
      seed_model = null,
      seed_signature = null,
      seed_cutoff = null,
      seed_first_day = null,
      seed_last_day = null,
      seed_house = null,
      seed_buckets = '{}'::jsonb,
      revision = revision + 1,
      updated_at = clock_timestamp()
    where bot = target;
  end if;

  if operation in ('toggle', 'seed_and_enable') then
    update scanner.alerts a
    set state = 'expired'
    where a.bot = target
      and a.state = 'queued'
      and scanner.ev_range_silent(b, a.model, a.ev);
    get diagnostics expired_unsent = row_count;
  end if;

  return scanner.bot_ev_filter_status(b) || jsonb_build_object('expired_unsent', expired_unsent);
end
$$;
revoke all on function public.sc_bot_ev_filter(uuid, text, boolean, integer, date, date, text, bigint, numeric) from public, anon;
grant execute on function public.sc_bot_ev_filter(uuid, text, boolean, integer, date, date, text, bigint, numeric) to authenticated;

notify pgrst, 'reload schema';
