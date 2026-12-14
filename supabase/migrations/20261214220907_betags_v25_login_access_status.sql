create function public.betags_v25_login_access() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); m text;
begin
 if u is null then return jsonb_build_object('estado','NO_AUTORIZADO'); end if;
 select state into m from public.betags_v25_members where user_id=u;
 if m='SUSPENDED' then return jsonb_build_object('estado','SUSPENDIDO'); end if;
 if exists(select 1 from public.betags_v1_readers where user_id=u) then return jsonb_build_object('estado','ACTIVO'); end if;
 if m='PENDING' then return jsonb_build_object('estado','PENDIENTE'); end if;
 return jsonb_build_object('estado','PENDIENTE_AUTORIZACION');
end $$;
revoke all on function public.betags_v25_login_access() from public,anon,authenticated,service_role;
grant execute on function public.betags_v25_login_access() to authenticated;