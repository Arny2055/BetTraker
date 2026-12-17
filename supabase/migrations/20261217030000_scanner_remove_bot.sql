alter table public.sc_bots add column deleted_at timestamptz,
add constraint removed_inactive check(deleted_at is null or active is false);
create policy hide_removed on public.sc_bots as restrictive for all to anon,authenticated
using(deleted_at is null) with check(deleted_at is null);
create or replace function scanner.check_guest_limit() returns trigger language plpgsql security definer set search_path='' as $$
begin
if new.browser_id is not null then
perform pg_advisory_xact_lock(hashtextextended(new.browser_id,1));
if (select count(*) from public.sc_bots where browser_id=new.browser_id and deleted_at is null)>=50 then raise exception 'Límite de 50 bots por navegador';end if;
end if;
return new;
end$$;
create function public.sc_remove_bot(target uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare device text:=scanner.browser_id();
begin
perform pg_advisory_xact_lock(712092);
perform pg_advisory_xact_lock(712093);
update public.sc_bots set deleted_at=now(),active=false
where id=target and deleted_at is null and
((owner is null and browser_id=device) or (owner is not null and owner=auth.uid()));
if not found then return false;end if;
update scanner.alerts set state='expired' where bot=target and state='queued';
return true;
end$$;
revoke all on function public.sc_remove_bot(uuid) from public;
grant execute on function public.sc_remove_bot(uuid) to anon,authenticated;
notify pgrst,'reload schema';