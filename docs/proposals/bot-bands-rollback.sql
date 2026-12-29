begin;
do $patch$
declare fn regprocedure:='public.sc_telegram(text,text,bigint,bigint,integer)'::regprocedure;
 src text:=pg_get_functiondef(fn);
 gate text:=$gate$update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);
 perform scanner.copilot_block_prematch();$gate$;
begin
 if strpos(src,gate)=0 then raise exception 'Revisar versión antes de revertir'; end if;
 execute replace(src,gate,'perform scanner.copilot_block_prematch();');
end $patch$;
drop trigger record_band_decision on public.sc_picks;
drop function public.sc_bot_bands(uuid,text,text,boolean,int,numeric,bigint,date,date,text,text);
drop function scanner.band_capture(),scanner.band_block(public.sc_bots,scanner.alerts);
drop function scanner.band_stats(public.sc_bots,scanner.band_config);
drop function scanner.band_seed(jsonb,text,timestamptz);
drop function scanner.band_key(text,numeric,numeric);
-- Preserve data privately for reconciliation.
alter table scanner.band_log rename to band_log_archived;
alter table scanner.band_config rename to band_config_archived;
notify pgrst,'reload schema';
commit;
