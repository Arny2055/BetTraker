create table public.betags_v25_admins(user_id uuid primary key references auth.users(id) on delete restrict);
alter table public.betags_v25_admins enable row level security;
revoke all on public.betags_v25_admins from public,anon,authenticated,service_role;
do $$ begin if (select count(*) from public.betags_v23_telegram_ledger_config c join public.betags_v1_readers r using(user_id))<>1 then raise exception 'Administrador original ambiguo'; end if; end $$;
insert into public.betags_v25_admins select c.user_id from public.betags_v23_telegram_ledger_config c join public.betags_v1_readers r using(user_id);
create table public.betags_v25_members(user_id uuid primary key references auth.users(id) on delete cascade, state text not null check(state in ('PENDING','SUSPENDED')), bot_limit integer not null check(bot_limit between 1 and 30), created_at timestamptz not null default now(), updated_at timestamptz not null default now());
alter table public.betags_v25_members enable row level security;
revoke all on public.betags_v25_members from public,anon,authenticated,service_role;
create table public.betags_v25_pair_codes(user_id uuid primary key references public.betags_v25_members(user_id) on delete cascade, code_hash bytea not null unique, issued_at timestamptz not null, expires_at timestamptz not null, last_check timestamptz, consumed_at timestamptz);
alter table public.betags_v25_pair_codes enable row level security;
revoke all on public.betags_v25_pair_codes from public,anon,authenticated,service_role;
create function public.betags_v25_admin_users() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); 
begin
 if u is null then raise exception 'No autorizado' using errcode='42501'; end if;
 if not exists(select 1 from public.betags_v25_admins where user_id=u) then return jsonb_build_object('estado','NO_ADMIN'); end if;
 return jsonb_build_object('estado','OK','users',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'email',a.email,'verified',a.email_confirmed_at is not null,'state',case when ad.user_id is not null then 'ADMIN' when r.user_id is not null then 'LEGACY_READER' else coalesce(m.state,'NO_AUTORIZADO') end,'bot_limit',m.bot_limit,'telegram_linked',t.user_id is not null) order by a.created_at) from auth.users a left join public.betags_v25_admins ad on ad.user_id=a.id left join public.betags_v1_readers r on r.user_id=a.id left join public.betags_v25_members m on m.user_id=a.id left join public.betags_v25_user_telegram t on t.user_id=a.id),'[]'::jsonb),'external_calls',0);
end $$;
create function public.betags_v25_admin_set_member(p_user uuid,p_state text,p_bot_limit integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.betags_v25_admins where user_id=u) then raise exception 'No autorizado' using errcode='42501'; end if;
 if p_user is null or p_state is null or p_state not in ('PENDING','SUSPENDED') or p_bot_limit is null or p_bot_limit not between 1 and 30 then raise exception 'Parametros invalidos'; end if;
 if exists(select 1 from public.betags_v1_readers where user_id=p_user) or exists(select 1 from public.betags_v25_admins where user_id=p_user) or not exists(select 1 from auth.users where id=p_user and email_confirmed_at is not null) then raise exception 'Cuenta no elegible'; end if;
 perform pg_advisory_xact_lock(260025,hashtext(p_user::text));
 insert into public.betags_v25_members(user_id,state,bot_limit) values(p_user,p_state,p_bot_limit) on conflict(user_id) do update set state=excluded.state,bot_limit=excluded.bot_limit,updated_at=clock_timestamp();
 if p_state='SUSPENDED' then update public.betags_v25_user_telegram set enabled=false where user_id=p_user; update public.betags_v25_pair_codes set consumed_at=clock_timestamp() where user_id=p_user and consumed_at is null; end if;
 return jsonb_build_object('estado',p_state,'external_calls',0,'production_access',false);
end $$;
create or replace function public.betags_v25_read_personal_telegram() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); legacy boolean; t public.betags_v25_user_telegram%rowtype; counts jsonb; m text;
begin
 if u is null then raise exception 'No autorizado' using errcode='42501'; end if;
 select exists(select 1 from public.betags_v23_telegram_ledger_config where user_id=u) into legacy;
 select state into m from public.betags_v25_members where user_id=u;
 if not legacy and m is distinct from 'PENDING' then return jsonb_build_object('estado',coalesce(m,'NO_AUTORIZADO'),'ruta_original',false,'vinculado',false,'envio_multiusuario_disponible',false); end if;
 select * into t from public.betags_v25_user_telegram where user_id=u;
 select jsonb_build_object('pendientes',count(*) filter(where state='STAGED'),'enviadas',count(*) filter(where state='SENT'),'error_o_inciertas',count(*) filter(where state in ('FAILED','UNCERTAIN'))) into counts from public.betags_v25_user_alert_outbox where user_id=u;
 return jsonb_build_object('estado',case when legacy then 'CANAL_ORIGINAL' when t.user_id is null then 'SIN_VINCULAR' else 'VINCULADO_EN_PREPARACION' end,'resumen',counts,'vinculado',t.user_id is not null,'ruta_original',legacy,'envio_multiusuario_disponible',false,'external_calls',0);
end $$;
create function public.betags_v25_pair_begin() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); code text; t timestamptz:=clock_timestamp();
begin
 if u is null then raise exception 'No autorizado' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(260025,hashtext(u::text));
 if not exists(select 1 from public.betags_v25_members where user_id=u and state='PENDING') or exists(select 1 from public.betags_v25_user_telegram where user_id=u) then raise exception 'Cuenta no elegible' using errcode='42501'; end if;
 if exists(select 1 from public.betags_v25_pair_codes where user_id=u and issued_at>t-interval '60 seconds') then raise exception 'Espera antes de generar otro codigo'; end if;
 code:='B25_'||encode(extensions.gen_random_bytes(16),'hex');
 insert into public.betags_v25_pair_codes(user_id,code_hash,issued_at,expires_at) values(u,extensions.digest(code,'sha256'),t,t+interval '10 minutes') on conflict(user_id) do update set code_hash=excluded.code_hash,issued_at=excluded.issued_at,expires_at=excluded.expires_at,last_check=null,consumed_at=null;
 return jsonb_build_object('estado','CODIGO','code',code,'expires_at',t+interval '10 minutes');
end $$;
create function public.betags_v25_pair_check(p_code text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); t timestamptz:=clock_timestamp(); c public.betags_v25_pair_codes%rowtype;
begin
 if u is null or p_code is null or p_code !~ '^B25_[0-9a-f]{32}$' then raise exception 'No autorizado' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(260025,hashtext(u::text));
 if not exists(select 1 from public.betags_v25_members where user_id=u and state='PENDING') then raise exception 'No autorizado' using errcode='42501'; end if;
 select * into c from public.betags_v25_pair_codes where user_id=u and code_hash=extensions.digest(p_code,'sha256') and expires_at>t and consumed_at is null;
 if not found then return jsonb_build_object('estado','INVALIDO'); end if;
 if c.last_check>t-interval '15 seconds' then return jsonb_build_object('estado','ESPERA'); end if;
 update public.betags_v25_pair_codes set last_check=t where user_id=u;
 return jsonb_build_object('estado','OK','issued_at',c.issued_at,'expires_at',c.expires_at);
end $$;
create function public.betags_v25_pair_finish(p_user uuid,p_code text,p_chat bigint,p_message_at timestamptz) returns jsonb language plpgsql security definer set search_path='' as $$
declare t timestamptz:=clock_timestamp(); c public.betags_v25_pair_codes%rowtype;
begin
 if p_user is null or p_code is null or p_code !~ '^B25_[0-9a-f]{32}$' or p_chat is null or p_chat<=0 or p_message_at is null then return jsonb_build_object('estado','INVALIDO'); end if;
 perform pg_advisory_xact_lock(260025,hashtext(p_user::text));
 if not exists(select 1 from public.betags_v25_members where user_id=p_user and state='PENDING') then return jsonb_build_object('estado','INVALIDO'); end if;
 select * into c from public.betags_v25_pair_codes where user_id=p_user and code_hash=extensions.digest(p_code,'sha256') and consumed_at is null and expires_at>t and last_check>t-interval '45 seconds';
 if not found or p_message_at<date_trunc('second',c.issued_at) or p_message_at>t+interval '5 seconds' then return jsonb_build_object('estado','INVALIDO'); end if;
 insert into public.betags_v25_user_telegram(user_id,chat_id,verified_at,enabled) values(p_user,p_chat,t,false) on conflict do nothing;
 if not found then return jsonb_build_object('estado','DESTINO_NO_DISPONIBLE'); end if;
 update public.betags_v25_pair_codes set consumed_at=t where user_id=p_user;
 return jsonb_build_object('estado','VINCULADO_EN_PREPARACION','enabled',false);
end $$;
revoke all on function public.betags_v25_admin_users(),public.betags_v25_admin_set_member(uuid,text,integer),public.betags_v25_pair_begin(),public.betags_v25_pair_check(text),public.betags_v25_pair_finish(uuid,text,bigint,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.betags_v25_admin_users(),public.betags_v25_admin_set_member(uuid,text,integer),public.betags_v25_pair_begin(),public.betags_v25_pair_check(text) to authenticated;
grant execute on function public.betags_v25_pair_finish(uuid,text,bigint,timestamptz) to service_role;
