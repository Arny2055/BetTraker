-- #148 rollback. Apply only after checking the approved predecessor.
do $patch$
declare
  ddl text := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
  old_fragments text[] := array[$frag$scanner.r2_history_for_kicks_raw($frag$,
    $frag$h.home_n,h.away_n,h.frequency_snapshot::json as frequency_snapshot,h.model$frag$,
    $frag$scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot::jsonb)$frag$,
    $frag$(h.frequency_snapshot::jsonb)->>'version'='2'$frag$];
  new_fragments text[] := array[$frag$scanner.r2_history_for_kicks($frag$,
    $frag$h.home_n,h.away_n,h.frequency_snapshot,h.model$frag$,
    $frag$scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot)$frag$,
    $frag$h.frequency_snapshot->>'version'='2'$frag$];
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
drop function if exists scanner.r2_history_for_kicks_raw(text,text[],timestamptz[],boolean);
notify pgrst, 'reload schema';
