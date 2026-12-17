create table scanner.telegram_links(
 account_id uuid primary key references auth.users on delete cascade,
 chat_id bigint unique not null check(chat_id>0),
 linked_at timestamptz not null default now()
);
create table scanner.telegram_requests(
 account_id uuid primary key references auth.users on delete cascade,
 digest bytea unique not null, expires_at timestamptz not null
);
revoke all on scanner.telegram_links,scanner.telegram_requests from public,anon,authenticated;
create function public.sc_link(action text default 'status') returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=scanner.verified_account(); code text; recipient bigint; until_at timestamptz;
begin
if uid is null then raise exception 'Confirma tu correo para conectar Telegram';end if;
if action not in ('status','start','unlink','cancel') then raise exception 'Acción no válida';end if;
perform pg_advisory_xact_lock(712093);
select chat_id into recipient from scanner.telegram_links where account_id=uid;
if action in ('unlink','cancel') then
delete from scanner.telegram_requests where account_id=uid;
if action='unlink' then
delete from scanner.telegram_links where account_id=uid;
update scanner.alerts a set state='expired' from public.sc_bots b where a.bot=b.id and b.owner=uid and a.state='queued';
recipient:=null;
end if;
elsif action='start' and recipient is null then
code:=encode(extensions.gen_random_bytes(24),'hex');
until_at:=now()+interval '10 minutes';
insert into scanner.telegram_requests(account_id,digest,expires_at)
values(uid,sha256(convert_to(code,'UTF8')),until_at)
on conflict(account_id) do update set digest=excluded.digest,expires_at=excluded.expires_at;
return jsonb_build_object('linked',false,'code',code,'expires',until_at);
end if;
return jsonb_build_object('linked',recipient is not null,'suffix',right(recipient::text,4));
end$$;
revoke all on function public.sc_link(text) from public,anon;
grant execute on function public.sc_link(text) to authenticated;
create function public.sc_pair_telegram(code text,recipient bigint) returns text
language plpgsql security definer set search_path='' as $$
declare uid uuid;
begin
if recipient is null or recipient<=0 or code is null or code!~'^[a-f0-9]{48}$' then return 'invalid';end if;
perform pg_advisory_xact_lock(712093);
delete from scanner.telegram_requests where expires_at<=now();
delete from scanner.telegram_requests where digest=sha256(convert_to(code,'UTF8')) and expires_at>now() returning account_id into uid;
if uid is null or not exists(select from auth.users where id=uid and email_confirmed_at is not null and deleted_at is null) then return 'invalid';end if;
insert into scanner.telegram_links(account_id,chat_id) values(uid,recipient) on conflict do nothing;
if not found then return 'occupied';end if;
return 'linked';
end$$;
create function public.sc_migrate_telegram(recipient bigint) returns boolean
language plpgsql security definer set search_path='' as $$
begin
perform pg_advisory_xact_lock(712093);
if (select count(*) from scanner.telegram_source)<>1 then raise exception 'Ambiguous';end if;
insert into scanner.telegram_links(account_id,chat_id) select account_id,recipient from scanner.telegram_source on conflict do nothing;
return exists(select from scanner.telegram_links l join scanner.telegram_source s using(account_id) where l.chat_id=recipient);
end$$;
revoke all on function public.sc_pair_telegram(text,bigint),public.sc_migrate_telegram(bigint) from public,anon,authenticated;
grant execute on function public.sc_pair_telegram(text,bigint),public.sc_migrate_telegram(bigint) to service_role;
notify pgrst,'reload schema';