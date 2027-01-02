-- #148: preserve frozen JSON while deferring expensive JSONB conversion.
-- No new tables/columns/indexes. The existing helper remains intact for other callers.
-- Backtest local snapshots are converted to JSON for UNION ALL; rule evaluation
-- explicitly uses JSONB, and to_jsonb(p) normalizes the selected page to the original
-- JSONB wire representation. No changes to coverage, odds, ordering, result totals,
-- permissions, timeout, archive guard, or the first qualifying signal.
create or replace function scanner.r2_history_for_kicks_raw(
  p_model text,
  p_markets text[],
  p_kicks timestamptz[],
  p_include_freq boolean default false
) returns table(
  fid integer,
  lid integer,
  kick timestamptz,
  observed timestamptz,
  seen timestamptz,
  slot integer,
  market text,
  prob numeric,
  lo numeric,
  hi numeric,
  cnt integer,
  book text,
  price numeric,
  in_window boolean,
  home_n bigint,
  away_n bigint,
  frequency_snapshot json
)
language plpgsql
stable
set search_path = ''
as $$
begin
  if to_regclass('scanner.r2_blocks') is null or coalesce(cardinality(p_kicks), 0) = 0 then
    return;
  end if;

  if coalesce(p_include_freq, false) then
    return query execute $q$
      select h.fid, h.lid, rb.kick, h.observed, h.seen, h.slot, h.market, h.prob,
             h.lo, h.hi, h.cnt, h.book, h.price, h.in_window, h.home_n, h.away_n,
             h.frequency_snapshot
      from scanner.r2_blocks rb
      cross join lateral json_to_recordset(rb.payload::json) as h(
        fid integer, lid integer, market text, price numeric, book text, seen timestamptz,
        prob numeric, lo numeric, hi numeric, cnt integer, observed timestamptz,
        slot integer, in_window boolean, home_n bigint, away_n bigint, frequency_snapshot json
      )
      where rb.model = $1
        and rb.kick = any($3)
        and h.market = any($2)
        and h.seen <= h.observed
        and h.seen > h.observed - interval '6 hours'
        and h.observed < rb.kick
    $q$ using p_model, p_markets, p_kicks;
  else
    return query execute $q$
      select h.fid, h.lid, rb.kick, h.observed, h.seen, h.slot, h.market, h.prob,
             h.lo, h.hi, h.cnt, h.book, h.price, h.in_window, h.home_n, h.away_n,
             null::json as frequency_snapshot
      from scanner.r2_blocks rb
      cross join lateral json_to_recordset(rb.payload::json) as h(
        fid integer, lid integer, market text, price numeric, book text, seen timestamptz,
        prob numeric, lo numeric, hi numeric, cnt integer, observed timestamptz,
        slot integer, in_window boolean, home_n bigint, away_n bigint
      )
      where rb.model = $1
        and rb.kick = any($3)
        and h.market = any($2)
        and h.seen <= h.observed
        and h.seen > h.observed - interval '6 hours'
        and h.observed < rb.kick
    $q$ using p_model, p_markets, p_kicks;
  end if;
end
$$;
revoke all on function scanner.r2_history_for_kicks_raw(text, text[], timestamptz[], boolean) from public, anon, authenticated;

do $patch$
declare
  ddl text := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
  old_fragments text[] := array[$frag$scanner.r2_history_for_kicks($frag$,
    $frag$h.home_n,h.away_n,h.frequency_snapshot,h.model$frag$,
    $frag$scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot)$frag$,
    $frag$h.frequency_snapshot->>'version'='2'$frag$];
  new_fragments text[] := array[$frag$scanner.r2_history_for_kicks_raw($frag$,
    $frag$h.home_n,h.away_n,h.frequency_snapshot::json as frequency_snapshot,h.model$frag$,
    $frag$scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot::jsonb)$frag$,
    $frag$(h.frequency_snapshot::jsonb)->>'version'='2'$frag$];
  i integer;
  old_count integer;
  new_count integer;
  changed_count integer := 0;
begin
  for i in 1..cardinality(old_fragments) loop
    old_count := (length(ddl)-length(replace(ddl,old_fragments[i],'')))/length(old_fragments[i]);
    new_count := (length(ddl)-length(replace(ddl,new_fragments[i],'')))/length(new_fragments[i]);
    if old_count = 1 and new_count = 0 then
      ddl := replace(ddl,old_fragments[i],new_fragments[i]);
      changed_count := changed_count + 1;
    elsif old_count <> 0 or new_count <> 1 then
      raise exception 'Unexpected backtest function predecessor at fragment %; refusing partial patch', i;
    end if;
  end loop;
  if changed_count not in (0,cardinality(old_fragments)) then
    raise exception 'Mixed backtest definition; refusing partial patch';
  end if;
  if changed_count > 0 then execute ddl; end if;
end $patch$;

notify pgrst, 'reload schema';
