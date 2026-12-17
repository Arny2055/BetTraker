create function scanner.browser_id() returns text language sql stable set search_path='' as $$
select case when k ~ '^[a-f0-9]{64}$' then encode(sha256(convert_to(k,'UTF8')),'hex') end
from (select nullif(current_setting('request.headers',true),'')::jsonb->>'x-betags-device' k) s
$$;
revoke all on function scanner.browser_id from public;
grant execute on function scanner.browser_id to anon,authenticated;
alter table public.sc_bots alter column owner drop not null,
add column browser_id text default scanner.browser_id(),
add constraint sc_identity check ((owner is null) <> (browser_id is null));
create index sc_browser on public.sc_bots(browser_id) where browser_id is not null;
create index sc_owner on public.sc_bots(owner);
grant select on public.sc_form,public.sc_board,public.sc_games,public.sc_prices,public.sc_leagues to anon;
create policy guests on public.sc_games for select to anon using(true);
create policy guests on public.sc_prices for select to anon using(true);
create policy guests on public.sc_leagues for select to anon using(true);
revoke all on public.sc_bots,public.sc_picks from anon;
grant select on public.sc_bots,public.sc_picks to anon;
grant insert(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,active),
update(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,active) on public.sc_bots to anon;
create policy guest_bots on public.sc_bots for all to anon
using(owner is null and browser_id=(select scanner.browser_id()))
with check(owner is null and browser_id=(select scanner.browser_id()) and cardinality(leagues)<=100 and cardinality(markets)<=7 and abs(emin)<=1000000 and abs(emax)<=1000000 and omax<=100000);
create policy guest_picks on public.sc_picks for select to anon using(bot in (select id from public.sc_bots));
create function scanner.check_guest_limit() returns trigger language plpgsql security definer set search_path='' as $$
begin
if new.browser_id is not null then
perform pg_advisory_xact_lock(hashtextextended(new.browser_id,1));
if (select count(*) from public.sc_bots where browser_id=new.browser_id)>=50 then raise exception 'Límite de 50 bots por navegador';end if;
end if;return new;
end$$;
revoke all on function scanner.check_guest_limit from public;
create trigger sc_limit before insert on public.sc_bots for each row execute function scanner.check_guest_limit();
notify pgrst,'reload schema';