begin;

select pg_advisory_xact_lock(712092);
select pg_advisory_xact_lock(712093);

alter table scanner.band_config
  add column if not exists seed_model text,
  add column if not exists seed_first_day date,
  add column if not exists seed_last_day date,
  add column if not exists seed_house text,
  add column if not exists updated_at timestamptz not null default now();

update scanner.band_config c
set seed_model = coalesce(c.seed_model, b.model),
    seed_house = coalesce(c.seed_house, nullif(to_jsonb(b)->>'bookmaker', ''))
from public.sc_bots b
where b.id = c.bot
  and c.cutoff is not null
  and c.sig is not distinct from scanner.ev_rules_signature(to_jsonb(b));

create or replace function scanner.band_seed(rows_in jsonb, d text, lim timestamptz)
returns jsonb language sql immutable set search_path = '' as $$
  with raw as (
    select distinct x->>0 as fid, x->>2 as m,
      (x->>3)::numeric as net,
      scanner.band_key(
        d,
        case when jsonb_typeof(x->4) = 'number' then (x->>4)::numeric end,
        case when jsonb_typeof(x->9->0) = 'number' then (x->9->>0)::numeric end
      ) as k,
      (x->>5)::numeric as kick,
      (x->>6)::numeric as obs,
      (x->>7)::numeric as known
    from jsonb_array_elements(coalesce(rows_in, '[]'::jsonb)) x
    where jsonb_typeof(x->0) in ('number', 'string')
      and jsonb_typeof(x->2) = 'string'
      and jsonb_typeof(x->3) = 'number'
      and jsonb_typeof(x->5) = 'number'
      and jsonb_typeof(x->6) = 'number'
      and jsonb_typeof(x->7) = 'number'
  ), eligible as (
    select fid, m, min(k) as k, min(net) as net
    from raw
    group by fid, m
    having count(*) = 1
       and bool_and(k is not null and net <> 0 and obs < kick and kick < known and known < extract(epoch from lim))
  ), agg as (
    select k, count(*)::bigint as n, sum(net) as net
    from eligible
    group by k
  )
  select coalesce(jsonb_agg(to_jsonb(agg) order by k), '[]'::jsonb) from agg
$$;

create or replace function scanner.band_stats(b public.sc_bots, c scanner.band_config)
returns table(m text, k int, bt bigint, live bigint, n bigint, profit numeric, y numeric, ok boolean)
language sql stable set search_path = '' as $$
  with cfg as (
    select scanner.ev_rules_signature(to_jsonb(b)) as sig,
      (c.cutoff is not null
       and c.sig is not distinct from scanner.ev_rules_signature(to_jsonb(b))
       and (c.seed_model is null or c.seed_model is not distinct from b.model)
       and (c.seed_house is null or c.seed_house is not distinct from nullif(to_jsonb(b)->>'bookmaker', ''))
      ) as seed_ok
  ),
  src as (
    select s.k, s.n as bt, 0::bigint as live, s.net
    from cfg,
    jsonb_to_recordset(coalesce(c.seed, '[]'::jsonb)) s(k int, n bigint, net numeric)
    where cfg.seed_ok and s.k is not null
    union all
    select scanner.band_key(c.dim, p.prob, p.price) as k, 0::bigint as bt, 1::bigint as live, p.profit as net
    from public.sc_picks p cross join cfg
    where p.bot = b.id
      and p.rules ->> 'model' = b.model
      and scanner.ev_rules_signature(p.rules) = cfg.sig
      and p.created < p.entry_kick
      and p.eval_state = 'eligible'
      and p.profit is not null
      and p.profit <> 0
      and (not cfg.seed_ok or p.entry_kick >= c.cutoff)
      and exists (
        select 1 from public.sc_games g
        join scanner.bt_results t on t.fid = g.id and t.kick = g.kick and t.hg = g.hg and t.ag = g.ag
        where g.id = p.fid and g.kick = p.entry_kick
          and g.status in ('FT', 'AET', 'PEN')
          and t.known_at > g.kick and t.known_at <= now()
      )
  ),
  agg as (
    select k, sum(bt)::bigint as bt, sum(live)::bigint as live, sum(bt + live)::bigint as n, sum(net) as net
    from src
    where k is not null
    group by k
    having sum(bt + live) > 0
  )
  select '*'::text as m, k, bt, live, n,
    round(net * coalesce(b.stake, 1), 4) as profit,
    round(100 * net / n, 2) as y,
    (n >= greatest(30, coalesce(c.sample, 30)) and net > 0 and net * coalesce(b.stake, 1) >= coalesce(c.floor_profit, 5)) as ok
  from agg
  order by k
$$;

create or replace function scanner.band_range_silent(
  b public.sc_bots, p_dim text, p_model text, p_prob numeric, p_price numeric
) returns boolean
language plpgsql stable set search_path = '' as $$
declare
  c scanner.band_config%rowtype;
  v_bucket int;
begin
  select * into c from scanner.band_config where bot = b.id and dim = p_dim;
  if not found or not c.enabled then
    return false;
  end if;
  if scanner.has_access(b.owner, 'ev_filter') is not true or b.model is distinct from p_model then
    return true;
  end if;
  v_bucket := scanner.band_key(p_dim, p_prob, p_price);
  if v_bucket is null then
    return true;
  end if;
  return not exists (
    select 1 from scanner.band_stats(b, c) s
    where s.k = v_bucket and s.ok
  );
end $$;

create or replace function scanner.band_capture()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  b public.sc_bots;
  c scanner.band_config;
  bits int := 0;
  accepted int := 0;
  bitval int;
  rev jsonb := '{}';
  er bigint;
begin
  if not exists (select from scanner.band_config where bot = new.bot and enabled)
     and not exists (select from scanner.bot_ev_filter where bot = new.bot and enabled) then
    return new;
  end if;
  select * into strict b from public.sc_bots where id = new.bot;
  select revision into er from scanner.bot_ev_filter where bot = b.id and enabled;
  if found then
    bits := 1;
    rev := jsonb_build_object('ev', er);
    if not scanner.ev_range_silent(b, b.model, new.ev) then
      accepted := 1;
    end if;
  end if;
  for c in select * from scanner.band_config where bot = b.id and enabled loop
    bitval := case c.dim when 'prob' then 2 else 4 end;
    bits := bits | bitval;
    rev := rev || jsonb_build_object(c.dim, c.revision);
    if not scanner.band_range_silent(b, c.dim, b.model, new.prob, new.price) then
      accepted := accepted | bitval;
    end if;
  end loop;
  insert into scanner.band_log(bot, fid, market, kick, model, sig, mask, passed, muted, stake, revisions)
  values (b.id, new.fid, new.market, new.entry_kick, b.model, scanner.ev_rules_signature(new.rules),
          bits, accepted, b.telegram_muted, b.stake, rev)
  on conflict do nothing;
  return new;
exception when others then
  raise warning 'band_capture failed (%)', sqlstate;
  return new;
end $$;

create or replace function scanner.band_block(b public.sc_bots, a scanner.alerts)
returns boolean language plpgsql stable set search_path = '' as $$
declare
  c scanner.band_config;
begin
  if not exists (select from scanner.band_config where bot = b.id and enabled) then
    return false;
  end if;
  if scanner.has_access(b.owner, 'ev_filter') is not true or b.model is distinct from a.model then
    return true;
  end if;
  for c in select * from scanner.band_config where bot = b.id and enabled loop
    if scanner.band_range_silent(b, c.dim, a.model, a.prob, a.price) then
      return true;
    end if;
  end loop;
  return false;
end $$;

create or replace function public.sc_bot_bands(
  target uuid,
  dim_name text default null,
  op text default 'get',
  turn_on boolean default null,
  minimum int default 30,
  profit_min numeric default 5,
  expected bigint default null,
  first_day date default null,
  last_day date default null,
  house text default null,
  signature text default null
)
returns jsonb language plpgsql security definer set search_path = '' set statement_timeout = '30s' as $$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots;
  sig_now text;
  v_min int;
  v_profit numeric;
  v_house text;
  report jsonb;
  history jsonb;
  lim timestamptz;
  cfg jsonb;
  stats jsonb;
  expired_unsent int := 0;
begin
  if uid is null or scanner.has_access(uid, 'ev_filter') is not true then
    raise insufficient_privilege;
  end if;
  select * into b from public.sc_bots where id = target and owner = uid and deleted_at is null;
  if not found then
    raise insufficient_privilege;
  end if;
  sig_now := scanner.ev_rules_signature(to_jsonb(b));

  if op is distinct from 'get' then
    if op is null or op not in ('save', 'seed', 'clear')
       or dim_name is null or dim_name not in ('prob', 'odds')
       or (op = 'save' and turn_on is null)
       or signature is distinct from sig_now then
      raise exception 'Revisa los valores o vuelve a abrir el bot.';
    end if;

    v_min := case when op = 'clear' then coalesce(minimum, 30) else minimum end;
    v_profit := case when op = 'clear' then coalesce(profit_min, 5) else profit_min end;

    if v_min is null or v_min not between 30 and 5000 then
      raise exception 'La muestra mínima debe estar entre 30 y 5000 señales.';
    end if;
    if v_profit is null or v_profit < 0 or v_profit > 100000000 then
      raise exception 'El Profit mínimo debe ser mayor o igual a 0.';
    end if;

    if dim_name = 'prob' and b.model = 'frequency_pure_v1' and (op = 'seed' or coalesce(turn_on, false)) then
      raise exception 'El filtro por rangos de probabilidad no aplica a Frecuencia pura (no calcula probabilidad).';
    end if;

    if op = 'seed' then
      if first_day is null or last_day is null or first_day > last_day
         or last_day > (now() at time zone 'America/Mexico_City')::date then
        raise exception 'Revisa las fechas del backtesting.';
      end if;
      v_house := case when house is null then nullif(to_jsonb(b)->>'bookmaker', '') else nullif(house, '') end;
      if v_house is distinct from nullif(to_jsonb(b)->>'bookmaker', '') then
        raise exception 'El Backtesting debe utilizar la misma casa de apuestas del bot.';
      end if;
      lim := least(now(), (last_day + 1)::timestamp at time zone 'America/Mexico_City');
      report := public.sc_backtest_prices(target, first_day, last_day, house, 0);
      if not coalesce(report ? 'house', false)
         or nullif(report->>'house', '') is distinct from v_house
         or report->>'model' is distinct from b.model
         or jsonb_typeof(report->'series') is distinct from 'array' then
        raise exception 'El Backtesting no acredita la casa o modelo del bot.';
      end if;
      history := scanner.band_seed(report->'series', dim_name, lim);
      if history = '[]'::jsonb then
        raise exception 'No hay historial con resultados confirmados antes del corte. Revisa el periodo y los permisos de Backtesting.';
      end if;
    end if;

    perform pg_advisory_xact_lock(712092);
    perform pg_advisory_xact_lock(712093);

    select * into b from public.sc_bots where id = target and owner = uid and deleted_at is null for update;
    if not found or scanner.has_access(uid, 'ev_filter') is not true then
      raise insufficient_privilege;
    end if;
    if scanner.ev_rules_signature(to_jsonb(b)) is distinct from sig_now
       or expected is distinct from coalesce((select revision from scanner.band_config where bot = target and dim = dim_name), 0) then
      raise exception 'La configuración cambió. Actualiza el bot.';
    end if;

    if op = 'clear' then
      update scanner.band_config
      set seed = null,
          sig = null,
          cutoff = null,
          seed_model = null,
          seed_first_day = null,
          seed_last_day = null,
          seed_house = null,
          revision = revision + 1,
          updated_at = clock_timestamp()
      where bot = target and dim = dim_name;
    elsif op = 'seed' then
      insert into scanner.band_config as old(
        bot, dim, enabled, sample, floor_profit, sig, cutoff, seed,
        seed_model, seed_first_day, seed_last_day, seed_house, updated_at
      )
      values (
        target, dim_name, true, v_min, v_profit, sig_now, lim, history,
        b.model, first_day, last_day, v_house, clock_timestamp()
      )
      on conflict (bot, dim) do update set
        enabled = true,
        sample = excluded.sample,
        floor_profit = excluded.floor_profit,
        revision = old.revision + 1,
        sig = excluded.sig,
        cutoff = excluded.cutoff,
        seed = excluded.seed,
        seed_model = excluded.seed_model,
        seed_first_day = excluded.seed_first_day,
        seed_last_day = excluded.seed_last_day,
        seed_house = excluded.seed_house,
        updated_at = clock_timestamp();
    else
      insert into scanner.band_config as old(
        bot, dim, enabled, sample, floor_profit, updated_at
      )
      values (
        target, dim_name, turn_on, v_min, v_profit, clock_timestamp()
      )
      on conflict (bot, dim) do update set
        enabled = excluded.enabled,
        sample = excluded.sample,
        floor_profit = excluded.floor_profit,
        revision = old.revision + 1,
        updated_at = clock_timestamp();
    end if;

    update scanner.alerts a
    set state = 'expired'
    where a.bot = target and a.state = 'queued' and scanner.band_block(b, a);
    get diagnostics expired_unsent = row_count;
  end if;

  with dims as (
    select unnest(
      case when b.model = 'frequency_pure_v1' then array['odds'::text]
           else array['prob'::text, 'odds'::text] end
    ) as dim
  ),
  effective as (
    select
      d.dim,
      c.bot is not null as has_cfg,
      case
        when c.bot is not null then c
        else jsonb_populate_record(
          null::scanner.band_config,
          jsonb_build_object('bot', target, 'dim', d.dim, 'enabled', false, 'sample', 30, 'floor_profit', 5, 'revision', 0)
        )
      end as rec
    from dims d
    left join scanner.band_config c on c.bot = target and c.dim = d.dim
  )
  select jsonb_object_agg(
    e.dim,
    jsonb_build_object(
      'enabled', (e.rec).enabled,
      'revision', case when e.has_cfg then (e.rec).revision else 0 end,
      'minimum', greatest(30, (e.rec).sample),
      'profit_min', (e.rec).floor_profit,
      'cutoff', (e.rec).cutoff,
      'valid', (
        (e.rec).cutoff is not null
        and (e.rec).sig is not distinct from sig_now
        and ((e.rec).seed_model is null or (e.rec).seed_model is not distinct from b.model)
        and ((e.rec).seed_house is null or (e.rec).seed_house is not distinct from nullif(to_jsonb(b)->>'bookmaker', ''))
      ),
      'seed_valid', (
        (e.rec).cutoff is not null
        and (e.rec).sig is not distinct from sig_now
        and ((e.rec).seed_model is null or (e.rec).seed_model is not distinct from b.model)
        and ((e.rec).seed_house is null or (e.rec).seed_house is not distinct from nullif(to_jsonb(b)->>'bookmaker', ''))
      ),
      'seed_first_day', (e.rec).seed_first_day,
      'seed_last_day', (e.rec).seed_last_day,
      'seed_house', (e.rec).seed_house,
      'updated_at', case when e.has_cfg then (e.rec).updated_at else null end,
      'ranges', coalesce((select jsonb_agg(to_jsonb(s) order by s.k) from scanner.band_stats(b, e.rec) s), '[]'::jsonb)
    )
  )
  into cfg
  from effective e;

  with data as (
    select l.*, case when p.eval_state = 'eligible' and p.profit <> 0 and exists (
      select from public.sc_games g
      join scanner.bt_results t on t.fid = g.id and t.kick = g.kick and t.hg = g.hg and t.ag = g.ag
      where g.id = l.fid and g.kick = l.kick and g.status in ('FT', 'PEN', 'AET') and t.known_at > g.kick and t.known_at <= now()
    ) then p.profit * l.stake end as net
    from scanner.band_log l
    join public.sc_picks p on p.bot = l.bot and p.fid = l.fid and p.market = l.market and p.entry_kick = l.kick
    where l.bot = target and l.model = b.model and l.sig = sig_now
  ), summary as (
    select market, mask, subset,
      count(*) as total,
      count(*) filter (where (passed & subset) = subset) as approved,
      count(*) filter (where muted and (passed & subset) = subset) as muted_pass,
      count(net) filter (where (passed & subset) = subset) as settled,
      sum(net) filter (where (passed & subset) = subset) as profit,
      sum(net) filter (where (passed & subset) <> subset) as rejected_profit
    from data cross join generate_series(0, 7) subset
    where (mask & subset) = subset
    group by market, mask, subset
  )
  select jsonb_agg(to_jsonb(s) order by market, mask, subset) into stats from summary s;

  return jsonb_build_object(
    'signature', sig_now,
    'config', coalesce(cfg, '{}'::jsonb),
    'stats', coalesce(stats, '[]'::jsonb),
    'expired_unsent', expired_unsent
  );
end $$;

revoke all on function
  scanner.band_key(text, numeric, numeric),
  scanner.band_seed(jsonb, text, timestamptz),
  scanner.band_stats(public.sc_bots, scanner.band_config),
  scanner.band_range_silent(public.sc_bots, text, text, numeric, numeric),
  scanner.band_capture(),
  scanner.band_block(public.sc_bots, scanner.alerts),
  public.sc_bot_bands(uuid, text, text, boolean, int, numeric, bigint, date, date, text, text)
from public, anon, authenticated;

grant execute on function public.sc_bot_bands(uuid, text, text, boolean, int, numeric, bigint, date, date, text, text) to authenticated;

notify pgrst, 'reload schema';

commit;
