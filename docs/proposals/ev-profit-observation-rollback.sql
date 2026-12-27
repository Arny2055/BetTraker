-- Restore the original gate, preserve observation history for investigation.
begin;
do $patch$
declare sig text; marker text; ddl text; observed text := 'scanner.ev_gate_observed(b,a)';
begin
  for sig,marker in select * from (values
    ('public.sc_telegram(text,text,bigint,bigint,integer)','scanner.ev_range_silent(b,a.model,a.ev)'),
    ('public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint,numeric)','scanner.ev_range_silent(b, a.model, a.ev)')
  ) v(s,m) loop
    ddl := pg_get_functiondef(sig::regprocedure);
    if (length(ddl)-length(replace(ddl,observed,'')))/length(observed) <> 1 then
      raise exception 'Unexpected observed EV gate: %',sig;
    end if;
    execute replace(ddl,observed,marker);
  end loop;
end $patch$;
-- Keep the private evidence table; remove only the new API and helper.
drop function public.sc_bot_ev_profit(uuid,integer,text,timestamptz);
drop function scanner.ev_gate_observed(public.sc_bots,scanner.alerts);
notify pgrst,'reload schema';
commit;
