create table public.betags_v25_admin_audit(id bigint generated always as identity primary key,actor uuid not null, target uuid, action text not null, details jsonb not null default '{}'::jsonb, created_at timestamptz not null default clock_timestamp());
alter table public.betags_v25_admin_audit enable row level security;
revoke all on public.betags_v25_admin_audit from public,anon,authenticated,service_role;
create or replace function public.betags_v25_login_access() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); m text; a boolean; lim integer;
begin
 if u is null then return jsonb_build_object('estado','NO_AUTORIZADO'); end if;
 select state,bot_limit into m,lim from public.betags_v25_members where user_id=u;
 select exists(select 1 from public.betags_v25_admins where user_id=u) into a;
 if m='SUSPENDED' then return jsonb_build_object('estado','SUSPENDIDO','admin',false); end if;
 if exists(select 1 from public.betags_v1_readers where user_id=u) then return jsonb_build_object('estado','ACTIVO','admin',a,'bot_limit',case when a then 30 else coalesce(lim,7) end); end if;
 if m='PENDING' and exists(select 1 from auth.users where id=u and email_confirmed_at is not null) then return jsonb_build_object('estado','PORTAL_PREPARACION','admin',false,'bot_limit',lim); end if;
 return jsonb_build_object('estado','PENDIENTE_AUTORIZACION','admin',false);
end $$;
create or replace function public.betags_v25_admin_set_member(p_user uuid,p_state text,p_bot_limit integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); prior text; prior_limit integer; n integer;
begin
 if u is null or not exists(select 1 from public.betags_v25_admins where user_id=u) then raise exception 'No autorizado' using errcode='42501'; end if;
 if p_user is null or p_state is null or p_state not in ('PENDING','SUSPENDED') or p_bot_limit is null or p_bot_limit not between 7 and 30 then raise exception 'Parametros invalidos' using errcode='22023'; end if;
 if exists(select 1 from public.betags_v1_readers where user_id=p_user) or exists(select 1 from public.betags_v25_admins where user_id=p_user) or not exists(select 1 from auth.users where id=p_user and email_confirmed_at is not null) then raise exception 'Cuenta no elegible' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(260025,hashtext(p_user::text));
 select state,bot_limit into prior,prior_limit from public.betags_v25_members where user_id=p_user;
 select count(distinct b.bot_id) into n from public.betags_v16_bot_revisions b where b.user_id=p_user and not exists(select 1 from public.betags_v23_deleted_bots z where z.user_id=b.user_id and z.bot_id=b.bot_id);
 if p_bot_limit<n then raise exception 'El limite no puede ser menor al numero de bots existentes' using errcode='22023'; end if;
 insert into public.betags_v25_members(user_id,state,bot_limit) values(p_user,p_state,p_bot_limit) on conflict(user_id) do update set state=excluded.state,bot_limit=excluded.bot_limit,updated_at=clock_timestamp();
 if p_state='SUSPENDED' then
 update public.betags_v25_user_telegram set enabled=false where user_id=p_user;
 update public.betags_v25_pair_codes set consumed_at=clock_timestamp() where user_id=p_user and consumed_at is null;
 update public.betags_v25_user_alert_outbox set state='CANCELLED',finished_at=clock_timestamp() where user_id=p_user and state='STAGED';
 end if;
 insert into public.betags_v25_admin_audit(actor,target,action,details) values(u,p_user,'MEMBER_SET',jsonb_build_object('previous',prior,'state',p_state,'previous_limit',prior_limit,'bot_limit',p_bot_limit));
 return jsonb_build_object('estado',p_state,'external_calls',0,'portal_access',p_state='PENDING','production_access',false);
end $$;
create function public.betags_v25_admin_dashboard() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.betags_v25_admins where user_id=u) then raise exception 'No autorizado' using errcode='42501'; end if;
 return jsonb_build_object('estado','OK','users',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'email',a.email,'verified',a.email_confirmed_at is not null,'state',case when ad.user_id is not null then 'ADMIN' when r.user_id is not null then 'LEGACY_READER' else coalesce(m.state,'NO_AUTORIZADO') end,'bot_limit',case when ad.user_id is not null then 30 else coalesce(m.bot_limit,7) end,'bot_count',(select count(distinct b.bot_id) from public.betags_v16_bot_revisions b where b.user_id=a.id and not exists(select 1 from public.betags_v23_deleted_bots z where z.user_id=b.user_id and z.bot_id=b.bot_id)),'telegram_linked',t.user_id is not null,'telegram_enabled',coalesce(t.enabled,false),'created_at',a.created_at) order by a.created_at desc) from auth.users a left join public.betags_v25_admins ad on ad.user_id=a.id left join public.betags_v1_readers r on r.user_id=a.id left join public.betags_v25_members m on m.user_id=a.id left join public.betags_v25_user_telegram t on t.user_id=a.id),'[]'::jsonb),'dispatch',public.betags_v25_dispatch_status(),'audit',coalesce((select jsonb_agg(to_jsonb(x) order by x.id desc) from (select id,action,target,details,created_at from public.betags_v25_admin_audit order by id desc limit 30)x),'[]'::jsonb),'external_calls',0);
end $$;
create function public.betags_v25_admin_dispatch_settings(p_daily_limit integer,p_pause boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.betags_v25_admins where user_id=u) then raise exception 'No autorizado' using errcode='42501'; end if;
 if p_daily_limit is null or p_daily_limit not between 1 and 1000 or p_pause is distinct from true then raise exception 'Solo pausa y ajuste de limite durante preparacion' using errcode='22023'; end if;
 update public.betags_v25_dispatch_control set enabled=false,valid_until=null,daily_limit=p_daily_limit where singleton;
 insert into public.betags_v25_admin_audit(actor,action,details) values(u,'DISPATCH_PAUSE',jsonb_build_object('daily_limit',p_daily_limit));
 return public.betags_v25_dispatch_status();
end $$;
revoke all on function public.betags_v25_admin_dashboard(),public.betags_v25_admin_dispatch_settings(integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.betags_v25_admin_dashboard(),public.betags_v25_admin_dispatch_settings(integer,boolean) to authenticated;