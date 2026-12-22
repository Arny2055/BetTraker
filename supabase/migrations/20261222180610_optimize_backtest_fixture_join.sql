-- Performance-only fix: permit primary-key fixture joins and skip absent frequency rules.
-- Preserves historical archive, permissions, all filter semantics, pagination, CLV and settlement.
do $patch$
declare ddl text:=pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
 old_games text:='with games as materialized (';
 new_games text:='with games as not materialized (';
 old_freq text:='and scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot)';
 new_freq text:=$replacement$and (not (coalesce(b.frequency_rules,'{}'::jsonb) ? h.market) or scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot))$replacement$;
begin
 if (length(ddl)-length(replace(ddl,old_games,'')))/length(old_games)<>1 or
    (length(ddl)-length(replace(ddl,old_freq,'')))/length(old_freq)<>1 then
  raise exception 'Unexpected historical backtest function; inspect definition before patching';
 end if;
 execute replace(replace(ddl,old_games,new_games),old_freq,new_freq);
end $patch$;
