-- Rollback proposal for 20261227050000_bot_ev_range_profit_filter.sql
-- Removes the EV-range Telegram gate, user RPC, helpers, and isolated table without touching sc_bots or sc_picks.

do $patch$
declare
  sig text := 'public.sc_telegram(text,text,bigint,bigint,integer)';
  ddl text;
  added text := $old$
 update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.ev_range_silent(b,a.model,a.ev);$old$;
begin
  if to_regprocedure(sig) is not null then
    ddl := pg_get_functiondef(sig::regprocedure);
    if strpos(ddl, added) > 0 then
      execute replace(ddl, added, '');
    end if;
  end if;
end $patch$;

drop function if exists public.sc_bot_ev_filter(uuid, text, boolean, integer, date, date, text, bigint);
drop function if exists scanner.bot_ev_filter_status(public.sc_bots);
drop function if exists scanner.ev_range_silent(public.sc_bots, text, numeric);
drop function if exists scanner.ev_bucket_key(numeric);
drop table if exists scanner.bot_ev_filter;

notify pgrst, 'reload schema';
