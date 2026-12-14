create function public.betags_v25_read_personal_telegram() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); legacy boolean; t public.betags_v25_user_telegram%rowtype; counts jsonb;
begin
 if u is null or not exists(select 1 from public.betags_v1_readers where user_id=u) then raise exception 'Usuario no autorizado' using errcode='42501'; end if;
 select exists(select 1 from public.betags_v23_telegram_ledger_config where user_id=u) into legacy;
 select * into t from public.betags_v25_user_telegram where user_id=u;
 select jsonb_build_object('pendientes',count(*) filter(where state='STAGED'),'enviadas',count(*) filter(where state='SENT'),'error_o_inciertas',count(*) filter(where state in ('FAILED','UNCERTAIN'))) into counts from public.betags_v25_user_alert_outbox where user_id=u;
 return jsonb_build_object('estado',case when legacy then 'CANAL_ORIGINAL' when t.user_id is null then 'SIN_VINCULAR' else 'VINCULADO_EN_PREPARACION' end,'resumen',counts,'vinculado',t.user_id is not null,'ruta_original',legacy,'envio_multiusuario_disponible',false,'external_calls',0);
end $$;
revoke all on function public.betags_v25_read_personal_telegram() from public,anon,authenticated;
grant execute on function public.betags_v25_read_personal_telegram() to authenticated;
