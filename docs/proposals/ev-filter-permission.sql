-- Issue #67 — REVIEW ARTIFACT. Do not apply until promoted to a versioned migration and authorized.
-- Existing roles, identities and RPC grants retained. A new permission never implies other premium rights.
-- Run in a single transaction. Every replacement requires exactly one match; unexpected versions abort.
create function pg_temp.ev_patch(sig regprocedure, old_text text, new_text text) returns void
language plpgsql set search_path='' as $$
declare d text := pg_get_functiondef(sig);
begin
 if old_text='' or (length(d)-length(replace(d,old_text,'')))/length(old_text)<>1 then
   raise exception 'Unexpected function version: %',sig;
 end if;
 execute replace(d,old_text,new_text);
end $$;
do $$
declare account uuid;
begin
 for account in select distinct b.owner from public.sc_bots b join scanner.bot_ev_filter f on f.bot=b.id where f.enabled and b.deleted_at is null order by b.owner loop
   perform pg_advisory_xact_lock(hashtextextended(account::text,1));
 end loop;
 perform pg_advisory_xact_lock(712092);
 perform pg_advisory_xact_lock(712093);
end $$;
alter table scanner.account_access add column ev_filter boolean not null default false;
select pg_temp.ev_patch('scanner.has_access(uuid,text)', $old$'vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes'$old$, $new$'vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter'$new$);
select pg_temp.ev_patch('scanner.account_access_json(uuid)', $old$'league_mutes',scanner.has_access($1,'league_mutes'),'revision'$old$, $new$'league_mutes',scanner.has_access($1,'league_mutes'),'ev_filter',scanner.has_access($1,'ev_filter'),'revision'$new$);
select pg_temp.ev_patch('scanner.bot_access_ok(public.sc_bots)', $old$or (scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))$old$, $new$or (scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))
 and (scanner.has_access(b.owner,'ev_filter') or not exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled))$new$);
select pg_temp.ev_patch('public.sc_owner_permissions(uuid,bigint,jsonb)', $old$permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes']$old$, $new$permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']$new$);
select pg_temp.ev_patch('public.sc_owner_permissions(uuid,bigint,jsonb)', $old$foreach k in array array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes']$old$, $new$foreach k in array array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']$new$);
select pg_temp.ev_patch('public.sc_owner_permissions(uuid,bigint,jsonb)', $old$<>7 then raise exception 'Permisos inválidos'$old$, $new$<>8 then raise exception 'Permisos inválidos'$new$);
select pg_temp.ev_patch('public.sc_owner_permissions(uuid,bigint,jsonb)', $old$league_mutes,updated_by)$old$, $new$league_mutes,ev_filter,updated_by)$new$);
select pg_temp.ev_patch('public.sc_owner_permissions(uuid,bigint,jsonb)', $old$(permissions->>'league_mutes')::boolean,who)$old$, $new$(permissions->>'league_mutes')::boolean,(permissions->>'ev_filter')::boolean,who)$new$);
select pg_temp.ev_patch('public.sc_owner_permissions(uuid,bigint,jsonb)', $old$league_mutes=excluded.league_mutes,revision=$old$, $new$league_mutes=excluded.league_mutes,ev_filter=excluded.ev_filter,revision=$new$);
select pg_temp.ev_patch('public.sc_backtest_prices(uuid,date,date,text,integer)', $old$case when can_yield then extract(epoch from t.known_at) end$old$, $new$case when can_yield or scanner.has_access(b.owner,'ev_filter') then extract(epoch from t.known_at) end$new$);
select pg_temp.ev_patch('public.sc_backtest_prices(uuid,date,date,text,integer)', $old$case when can_yield then t.source end$old$, $new$case when can_yield or scanner.has_access(b.owner,'ev_filter') then t.source end$new$);
select pg_temp.ev_patch('public.sc_backtest_prices(uuid,date,date,text,integer)', $old$case when can_comparisons then jsonb_build_array(r.price,r.ev,r.book) end$old$, $new$case when can_comparisons or scanner.has_access(b.owner,'ev_filter') then jsonb_build_array(r.price,r.ev,r.book) end$new$);
select pg_temp.ev_patch('public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint,numeric)', $old$if uid is null then$old$, $new$if uid is null or not scanner.has_access(uid,'ev_filter') then$new$);
select pg_temp.ev_patch('public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint,numeric)', $old$for update;
  if not found then$old$, $new$for update;
  if not found or not scanner.has_access(uid,'ev_filter') then$new$);
select pg_temp.ev_patch('scanner.ev_range_silent(public.sc_bots,text,numeric)', $old$if not found or not cfg.enabled then
    return false;
  end if;$old$, $new$if not found or not cfg.enabled then
    return false;
  end if;
  if not scanner.has_access(b.owner,'ev_filter') then return true; end if;$new$);

-- Do not silently switch an existing bot to unfiltered alerts. Keep rules/seed/picks intact.
-- Same scanner locks and per-account locks as administration; never grant access automatically.
with paused as (
 update public.sc_bots b set active=false
 where b.active and b.deleted_at is null and not scanner.has_access(b.owner,'ev_filter')
 and exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled)
 returning b.id
)
update scanner.alerts a set state='expired' where a.bot in (select id from paused) and a.state='queued';
notify pgrst, 'reload schema';
drop function pg_temp.ev_patch(regprocedure,text,text);
