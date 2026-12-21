do $patch$ declare ddl text:=pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$captured.finished=h.seen and captured.error is null)$old$,'')))/length($old$captured.finished=h.seen and captured.error is null)$old$)<>1 then raise exception 'Unexpected sc_backtest_prices version'; end if;
execute replace(ddl,$old$captured.finished=h.seen and captured.error is null)$old$,$new$captured.finished=h.seen and captured.error is null and scanner.odds_source_usable(captured.provider_checked,captured.provider_updated_at,captured.finished,h.observed))$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$c.finished<r.kick and c.error is null
left join lateral$old$,'')))/length($old$c.finished<r.kick and c.error is null
left join lateral$old$)<>1 then raise exception 'Unexpected sc_backtest_prices version'; end if;
execute replace(ddl,$old$c.finished<r.kick and c.error is null
left join lateral$old$,$new$c.finished<r.kick and c.error is null and scanner.odds_source_usable(c.provider_checked,c.provider_updated_at,c.finished,c.finished) and (c.provider_updated_at is null or c.provider_updated_at<=r.kick)
left join lateral$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$s.finished<p.kick and s.error is null and v.price>1$old$,'')))/length($old$s.finished<p.kick and s.error is null and v.price>1$old$)<>1 then raise exception 'Unexpected sc_backtest_prices version'; end if;
execute replace(ddl,$old$s.finished<p.kick and s.error is null and v.price>1$old$,$new$s.finished<p.kick and s.error is null and scanner.odds_source_usable(s.provider_checked,s.provider_updated_at,s.finished,s.finished) and v.price>1$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('public.sc_compare_frequency(uuid,date,date,text)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$captured.finished=h.seen and captured.error is null)$old$,'')))/length($old$captured.finished=h.seen and captured.error is null)$old$)<>1 then raise exception 'Unexpected sc_compare_frequency version'; end if;
execute replace(ddl,$old$captured.finished=h.seen and captured.error is null)$old$,$new$captured.finished=h.seen and captured.error is null and scanner.odds_source_usable(captured.provider_checked,captured.provider_updated_at,captured.finished,h.observed))$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('public.sc_compare_six(uuid,date,date,text)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$captured.finished=h.seen and captured.error is null)$old$,'')))/length($old$captured.finished=h.seen and captured.error is null)$old$)<>1 then raise exception 'Unexpected sc_compare_six version'; end if;
execute replace(ddl,$old$captured.finished=h.seen and captured.error is null)$old$,$new$captured.finished=h.seen and captured.error is null and scanner.odds_source_usable(captured.provider_checked,captured.provider_updated_at,captured.finished,h.observed))$new$); end $patch$;
