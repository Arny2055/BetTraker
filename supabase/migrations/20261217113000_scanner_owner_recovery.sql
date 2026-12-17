-- Pin the original owner's existing Telegram pairing. Relinking cannot grant recovery.
create table scanner.owner_recovery (
 singleton boolean primary key default true check(singleton),
 account_id uuid not null references scanner.telegram_links(account_id) on delete cascade,
 chat_id bigint not null check(chat_id>0),
 linked_at timestamptz not null,
 email_digest bytea not null,
 code_digest bytea,
 issued_at timestamptz,
 last_message bigint not null default 0
);
revoke all on scanner.owner_recovery from public, anon, authenticated;
insert into scanner.owner_recovery(account_id,chat_id,linked_at,email_digest)
select distinct l.account_id,l.chat_id,l.linked_at,sha256(convert_to(lower(u.email),'UTF8'))
from scanner.telegram_source s join scanner.telegram_links l using(account_id)
join auth.users u on u.id=l.account_id where u.email_confirmed_at is not null and u.deleted_at is null;
create function public.sc_owner_issue(recipient bigint, message_no bigint) returns text
language plpgsql security definer set search_path='' as $$
declare v text:=replace(gen_random_uuid()::text,'-','');
begin
 update scanner.owner_recovery r set code_digest=sha256(convert_to(v,'UTF8')),issued_at=now(),last_message=message_no
 from scanner.telegram_links l,auth.users u
 where r.account_id=l.account_id and r.chat_id=l.chat_id and r.linked_at=l.linked_at
 and u.id=r.account_id and u.deleted_at is null and u.email_confirmed_at is not null
 and r.email_digest=sha256(convert_to(lower(u.email),'UTF8'))
 and r.chat_id=recipient and message_no>r.last_message
 and (r.issued_at is null or r.issued_at<=now()-interval '30 seconds');
 if found then return v; end if;
 return null;
end $$;
create function public.sc_owner_consume(proof text) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid;
begin
 if proof is null or proof !~ '^[0-9a-f]{32}$' then return null; end if;
 update scanner.owner_recovery r set code_digest=null
 from scanner.telegram_links l,auth.users u
 where r.account_id=l.account_id and r.chat_id=l.chat_id and r.linked_at=l.linked_at
 and u.id=r.account_id and u.deleted_at is null and u.email_confirmed_at is not null
 and (u.banned_until is null or u.banned_until<=now())
 and r.email_digest=sha256(convert_to(lower(u.email),'UTF8'))
 and r.code_digest=sha256(convert_to(proof,'UTF8')) and r.issued_at>now()-interval '10 minutes'
 returning r.account_id into target;
 return target;
end $$;
revoke all on function public.sc_owner_issue(bigint,bigint),public.sc_owner_consume(text) from public,anon,authenticated;
grant execute on function public.sc_owner_issue(bigint,bigint),public.sc_owner_consume(text) to service_role;