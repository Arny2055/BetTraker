CREATE OR REPLACE FUNCTION public.betags_v25_stage_user_alerts()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare n integer;
begin
 if current_user not in ('postgres','service_role') then raise exception 'No autorizado' using errcode='42501'; end if;
 if not pg_try_advisory_xact_lock(260025,1) then return jsonb_build_object('estado','OCUPADO','external_calls',0); end if;
 with rules as materialized (
 select b.*,t.chat_id from (select distinct on(user_id,bot_id) * from public.betags_v16_bot_revisions order by user_id,bot_id,revision desc) b
 join public.betags_v25_user_telegram t on t.user_id=b.user_id and t.enabled
 join public.betags_v1_readers a on a.user_id=b.user_id
 join public.betags_v25_members m on m.user_id=b.user_id and m.state='PENDING'
 where not b.paused and b.config->>'model'='AUTO' and public.betags_v16_rule_valid(b.config)
 and not exists(select 1 from public.betags_v23_deleted_bots d where d.user_id=b.user_id and d.bot_id=b.bot_id)
 and not exists(select 1 from public.betags_v23_telegram_ledger_config l where l.user_id=b.user_id)
 ), previews as materialized (
 select b.*,public.betags_v17d_preview_internal(b.user_id,b.bot_id,b.revision) j from rules b
 ), matches as materialized (
 select b.user_id,b.chat_id,b.bot_id,b.revision,b.config->>'market' mk,b.config->>'selection' sk,b.config->>'name' bot_name,e,
 (e->>'prediction_id')::bigint pid,(e->>'fixture_id')::bigint fid,(e->>'snapshot_id')::bigint sid,(e->>'kickoff')::timestamptz ko,
 (e->>'bookmaker_id')::bigint bk,(e->>'probabilidad')::numeric pr,(e->>'cuota')::numeric q,(e->>'ev')::numeric ev
 from previews b cross join lateral jsonb_array_elements(b.j->'detalle') e
 where b.j->>'estado'='OK_PREVIEW_INTERNO' and b.j->>'limite_200_alcanzado'='false' and e->>'estado'='COINCIDENCIA_CON_CUOTA'
 ), valid as materialized (
 select m.*,g.home_team,g.away_team,o.bookmaker_name,s.captured_at,s.provider_updated_at
 from matches m join public.betags_v1_prediction_log g on g.id=m.pid and g.fixture_id=m.fid and g.kickoff=m.ko
 join public.betags_v1_odds_snapshots s on s.id=m.sid and s.fixture_id=m.fid and s.kickoff=m.ko and md5(s.payload::text)=m.e->>'snapshot_md5'
 cross join lateral public.betags_v1_parse_odds(s.payload,m.fid) o
 where o.market=m.mk and o.selection=m.sk and o.bookmaker_id=m.bk and o.odds=m.q
 and m.ko>statement_timestamp()+interval '3 hours 40 seconds' and m.ko<=statement_timestamp()+interval '3 hours 5 minutes'
 and m.pr>0 and m.pr<1 and m.q>1 and m.ev>=0 and abs(m.ev-(m.pr*m.q-1))<1e-7
 and s.provider_updated_at<=s.captured_at and s.captured_at<=statement_timestamp()
 ), grouped as (
 select user_id,chat_id,fid,ko,mk,sk,bk,pid,sid,pr,q,ev,home_team,away_team,bookmaker_name,captured_at,provider_updated_at,
 jsonb_agg(jsonb_build_object('bot_id',bot_id,'revision',revision,'name',bot_name,'confidence',e->'confianza','model',e->>'modelo') order by bot_id) bots
 from valid group by user_id,chat_id,fid,ko,mk,sk,bk,pid,sid,pr,q,ev,home_team,away_team,bookmaker_name,captured_at,provider_updated_at
 )
 insert into public.betags_v25_user_alert_outbox(user_id,chat_id,fixture_id,kickoff,market,selection,bookmaker_id,prediction_id,snapshot_id,payload)
 select distinct on(user_id,fid,ko,mk,sk,bk) user_id,chat_id,fid,ko,mk,sk,bk,pid,sid,
 jsonb_build_object('home_team',home_team,'away_team',away_team,'bookmaker_name',bookmaker_name,'probability',pr,'odds',q,'ev',ev,'captured_at',captured_at,'provider_updated_at',provider_updated_at,'bots',bots)
 from grouped order by user_id,fid,ko,mk,sk,bk,captured_at desc,pid desc,sid desc
 on conflict(user_id,fixture_id,kickoff,market,selection,bookmaker_id) do nothing;
 get diagnostics n=row_count;
 return jsonb_build_object('estado','STAGED_ONLY','staged',n,'external_calls',0,'telegram_calls',0);
end $function$
;
create function public.betags_v25_dispatch_prepare() returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.betags_v25_dispatch_control where singleton and enabled and valid_until>clock_timestamp()) then return jsonb_build_object('estado','PAUSADO','external_calls',0); end if;
 return public.betags_v25_stage_user_alerts();
end $$;
create function public.betags_v25_dispatch_recheck(p_id bigint,p_token uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.betags_v25_user_alert_outbox o
 join public.betags_v25_user_telegram d on d.user_id=o.user_id and d.chat_id=o.chat_id and d.enabled
 join public.betags_v25_members m on m.user_id=o.user_id and m.state='PENDING'
 join public.betags_v1_readers r on r.user_id=o.user_id
 cross join public.betags_v25_dispatch_control c
 where o.id=p_id and o.claim_token=p_token and o.state='CLAIMED' and o.claimed_at>statement_timestamp()-interval '30 seconds'
 and c.singleton and c.enabled and c.valid_until>statement_timestamp()+interval '12 seconds' and o.kickoff>statement_timestamp()+interval '3 hours 12 seconds'
 and not exists(select 1 from public.betags_v23_telegram_ledger_config l where l.user_id=o.user_id)
 and exists(select 1 from public.betags_v1_fixtures f where f.fixture_id=o.fixture_id and f.kickoff=o.kickoff and f.status='NS' and f.updated_at between statement_timestamp()-interval '6 hours' and statement_timestamp())
 and exists(select 1 from jsonb_array_elements(o.payload->'bots') b join public.betags_v16_bot_revisions v on v.user_id=o.user_id and v.bot_id=(b->>'bot_id')::uuid and v.revision=(b->>'revision')::integer where not v.paused and not exists(select 1 from public.betags_v16_bot_revisions x where x.user_id=v.user_id and x.bot_id=v.bot_id and x.revision>v.revision) and not exists(select 1 from public.betags_v23_deleted_bots z where z.user_id=v.user_id and z.bot_id=v.bot_id)));
$$;
revoke all on function public.betags_v25_dispatch_prepare(),public.betags_v25_dispatch_recheck(bigint,uuid) from public,anon,authenticated,service_role;
grant execute on function public.betags_v25_dispatch_prepare(),public.betags_v25_dispatch_recheck(bigint,uuid) to service_role;