create table scanner.account_payments(
 id uuid primary key, account_id uuid not null, paid_on date not null,
 amount numeric(12,2) not null check(amount>0 and amount<10000000000),
 currency text not null check(currency in ('MXN','USD','EUR')),
 valid_until date check(valid_until>=paid_on),
 recorded_at timestamptz not null default now(), voided_at timestamptz
);
create index account_payments_history on scanner.account_payments(account_id,paid_on desc);
alter table scanner.account_payments enable row level security;
revoke all on scanner.account_payments from public,anon,authenticated;
create function public.sc_owner_accounts() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if scanner.verified_account() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege; end if;
 return (select coalesce(jsonb_agg(jsonb_build_object(
 'id',u.id,'email',u.email,'created', (u.created_at at time zone 'America/Mexico_City')::date,
 'bots',(select count(*) from public.sc_bots b where b.owner=u.id and b.deleted_at is null),
 'payments',coalesce((select jsonb_agg(to_jsonb(p)-'account_id' order by p.paid_on desc,p.recorded_at desc) from scanner.account_payments p where p.account_id=u.id),'[]'::jsonb)
 ) order by u.created_at desc),'[]'::jsonb) from auth.users u where u.deleted_at is null and not u.is_anonymous);
end $$;
create function public.sc_owner_payment(target uuid, receipt uuid, paid date, total numeric, unit text, until_day date, cancel_entry boolean)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if scanner.verified_account() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege; end if;
 if not exists(select from auth.users where id=target and deleted_at is null and not is_anonymous) then raise exception 'Cuenta no disponible';end if;
 if cancel_entry then
 update scanner.account_payments set voided_at=coalesce(voided_at,now()) where account_id=target and id=receipt;
 if not found then raise exception 'Pago no encontrado'; end if;
 else
 if paid is null or not isfinite(paid) or paid>(now() at time zone 'America/Mexico_City')::date or total is null or total<>round(total,2) or (until_day is not null and (not isfinite(until_day) or until_day<paid)) then raise exception 'Revisa la fecha y el importe';end if;
 insert into scanner.account_payments(id,account_id,paid_on,amount,currency,valid_until)
 values(receipt,target,paid,total,unit,until_day) on conflict(id) do nothing;
 if not found and not exists(select from scanner.account_payments where id=receipt and account_id=target and paid_on=paid and amount=total and currency=unit and valid_until is not distinct from until_day and voided_at is null) then raise exception 'Actualiza el historial antes de guardar';end if;
 end if;
 return true;
end $$;
revoke all on function public.sc_owner_accounts(), public.sc_owner_payment(uuid,uuid,date,numeric,text,date,boolean) from public,anon,authenticated;
grant execute on function public.sc_owner_accounts(), public.sc_owner_payment(uuid,uuid,date,numeric,text,date,boolean) to authenticated;
CREATE OR REPLACE FUNCTION public.sc_capacity()
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
SELECT jsonb_build_object('manage_accounts',coalesce(scanner.verified_account()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false),'allow_consensus',coalesce(auth.uid()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false),'full',scanner.account_full(),'bot_limit',scanner.bot_cap(auth.uid()),
'allow_multi_selection',coalesce(auth.uid()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false))
$function$
;
notify pgrst,'reload schema';