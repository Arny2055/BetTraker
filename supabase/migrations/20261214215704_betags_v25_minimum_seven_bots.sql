alter table public.betags_v25_members drop constraint betags_v25_members_bot_limit_check;
update public.betags_v25_members set bot_limit=7 where bot_limit<7;
alter table public.betags_v25_members alter column bot_limit set default 7;
alter table public.betags_v25_members add constraint betags_v25_members_bot_limit_check check(bot_limit between 7 and 30);
CREATE OR REPLACE FUNCTION public.betags_v25_admin_set_member(p_user uuid, p_state text, p_bot_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.betags_v25_admins where user_id=u) then raise exception 'No autorizado' using errcode='42501'; end if;
 if p_user is null or p_state is null or p_state not in ('PENDING','SUSPENDED') or p_bot_limit is null or p_bot_limit not between 7 and 30 then raise exception 'Parametros invalidos'; end if;
 if exists(select 1 from public.betags_v1_readers where user_id=p_user) or exists(select 1 from public.betags_v25_admins where user_id=p_user) or not exists(select 1 from auth.users where id=p_user and email_confirmed_at is not null) then raise exception 'Cuenta no elegible'; end if;
 perform pg_advisory_xact_lock(260025,hashtext(p_user::text));
 insert into public.betags_v25_members(user_id,state,bot_limit) values(p_user,p_state,p_bot_limit) on conflict(user_id) do update set state=excluded.state,bot_limit=excluded.bot_limit,updated_at=clock_timestamp();
 if p_state='SUSPENDED' then update public.betags_v25_user_telegram set enabled=false where user_id=p_user; update public.betags_v25_pair_codes set consumed_at=clock_timestamp() where user_id=p_user and consumed_at is null; end if;
 return jsonb_build_object('estado',p_state,'external_calls',0,'production_access',false);
end $function$
;
CREATE OR REPLACE FUNCTION public.betags_v16_save_bot(p_bot_id uuid, p_expected integer, p_config jsonb, p_paused boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '3s'
AS $function$
DECLARE u uuid:=auth.uid(); r public.betags_v16_bot_revisions%ROWTYPE; v_limit integer;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers x WHERE x.user_id=u) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 IF p_bot_id IS NULL OR p_expected IS NULL OR p_expected NOT BETWEEN 0 AND 999 OR p_paused IS NULL OR NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(260025,hashtext(u::text));
 PERFORM pg_advisory_xact_lock(260016,hashtext(u::text));
 IF EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Cuenta suspendida' USING ERRCODE='42501'; END IF;
 v_limit:=CASE WHEN EXISTS(SELECT 1 FROM public.betags_v25_admins a WHERE a.user_id=u) THEN 30 ELSE coalesce((SELECT m.bot_limit FROM public.betags_v25_members m WHERE m.user_id=u),7) END;
 IF EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=u AND z.bot_id=p_bot_id) THEN RAISE EXCEPTION 'Bot eliminado' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM public.betags_v16_bot_revisions b WHERE b.user_id=u AND b.bot_id=p_bot_id ORDER BY b.revision DESC LIMIT 1;
 -- Old clients omit this field: preserve the last explicit setting, never silently disable it.
 IF r.revision IS NOT NULL AND r.config ? 'confidence_min' AND NOT p_config ? 'confidence_min' THEN
  p_config:=p_config||jsonb_build_object('confidence_min',r.config->'confidence_min');
  IF NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida; actualiza el cliente' USING ERRCODE='22023'; END IF;
 END IF;
 IF r.revision IS NOT NULL AND r.config ? 'favorite_mode' AND NOT p_config ? 'favorite_mode' THEN
  p_config:=p_config||jsonb_build_object('favorite_mode',r.config->'favorite_mode');
  IF NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida; actualiza el cliente' USING ERRCODE='22023'; END IF;
 END IF;
 IF r.revision=p_expected+1 AND r.config=p_config AND r.paused=p_paused THEN RETURN jsonb_build_object('estado','GUARDADO','bot_id',p_bot_id,'revision',r.revision,'repeticion',true,'external_calls',0); END IF;
 IF coalesce(r.revision,0)<>p_expected THEN RAISE EXCEPTION 'Version cambio; actualiza la lista' USING ERRCODE='40001'; END IF;
 IF p_expected=0 AND (SELECT count(DISTINCT b.bot_id) FROM public.betags_v16_bot_revisions b WHERE b.user_id=u AND NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id))>=v_limit THEN RAISE EXCEPTION 'Limite de % reglas',v_limit USING ERRCODE='22023'; END IF;
 INSERT INTO public.betags_v16_bot_revisions(user_id,bot_id,revision,config,paused) VALUES(u,p_bot_id,p_expected+1,p_config,p_paused);
 RETURN jsonb_build_object('estado','GUARDADO','bot_id',p_bot_id,'revision',p_expected+1,'external_calls',0);
END;$function$
;