create table public.betags_v25_dispatch_control(singleton boolean primary key default true check(singleton), enabled boolean not null default false, valid_until timestamptz, daily_limit integer not null default 100 check(daily_limit between 1 and 1000), check(not enabled or valid_until is not null));
insert into public.betags_v25_dispatch_control(singleton) values(true);
alter table public.betags_v25_dispatch_control enable row level security;
revoke all on public.betags_v25_dispatch_control from public,anon,authenticated,service_role;
alter table public.betags_v25_user_alert_outbox add column claim_token uuid, add column claimed_at timestamptz, add column finished_at timestamptz, add column http_status integer;
create index betags_v25_claimed_at on public.betags_v25_user_alert_outbox(claimed_at) where claimed_at is not null;
create function public.betags_v25_dispatch_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not exists(select 1 from public.betags_v25_admins where user_id=auth.uid()) then raise exception 'No autorizado' using errcode='42501'; end if;
 return (select jsonb_build_object('enabled',c.enabled and coalesce(c.valid_until>statement_timestamp(),false),'valid_until',c.valid_until,'daily_limit',c.daily_limit,'counts',(select jsonb_object_agg(state,n) from (select state,count(*) n from public.betags_v25_user_alert_outbox group by state) z),'football_calls',0) from public.betags_v25_dispatch_control c where singleton);
end $$;
create function public.betags_v25_dispatch_claim() returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.betags_v25_dispatch_control%rowtype; a public.betags_v25_user_alert_outbox%rowtype; t timestamptz:=clock_timestamp();
begin
 if not pg_try_advisory_xact_lock(260025,2) then return jsonb_build_object('estado','OCUPADO'); end if;
 select * into strict c from public.betags_v25_dispatch_control where singleton for update;
 if not c.enabled or c.valid_until<=t then return jsonb_build_object('estado','PAUSADO'); end if;
 -- Ambiguous network outcomes are never retried automatically.
 update public.betags_v25_user_alert_outbox set state='UNCERTAIN',finished_at=t where state='CLAIMED' and claimed_at<t-interval '90 seconds';
 update public.betags_v25_user_alert_outbox set state='CANCELLED',finished_at=t where state='STAGED' and kickoff<=t+interval '3 hours';
 if (select count(*) from public.betags_v25_user_alert_outbox where claimed_at>=date_trunc('day',t at time zone 'UTC') at time zone 'UTC')>=c.daily_limit then return jsonb_build_object('estado','LIMITE_DIARIO'); end if;
 select o.* into a from public.betags_v25_user_alert_outbox o
 join public.betags_v25_user_telegram d on d.user_id=o.user_id and d.chat_id=o.chat_id and d.enabled
 join public.betags_v25_members m on m.user_id=o.user_id and m.state='PENDING'
 join public.betags_v1_readers r on r.user_id=o.user_id
 where o.state='STAGED' and o.kickoff>t+interval '3 hours' and o.kickoff<=t+interval '3 hours 5 minutes'
 and not exists(select 1 from public.betags_v23_telegram_ledger_config l where l.user_id=o.user_id)
 and exists(select 1 from public.betags_v1_fixtures f where f.fixture_id=o.fixture_id and f.kickoff=o.kickoff and f.status='NS' and f.updated_at between t-interval '6 hours' and t)
 and exists(select 1 from jsonb_array_elements(o.payload->'bots') b join public.betags_v16_bot_revisions v on v.user_id=o.user_id and v.bot_id=(b->>'bot_id')::uuid and v.revision=(b->>'revision')::integer where not v.paused and not exists(select 1 from public.betags_v16_bot_revisions x where x.user_id=v.user_id and x.bot_id=v.bot_id and x.revision>v.revision) and not exists(select 1 from public.betags_v23_deleted_bots z where z.user_id=v.user_id and z.bot_id=v.bot_id))
 order by o.created_at,o.id limit 1 for update of o skip locked;
 if not found then return jsonb_build_object('estado','SIN_PENDIENTES'); end if;
 update public.betags_v25_user_alert_outbox set state='CLAIMED',claim_token=gen_random_uuid(),claimed_at=t where id=a.id returning * into a;
 return jsonb_build_object('estado','CLAIMED','id',a.id,'token',a.claim_token,'chat_id',a.chat_id::text,'kickoff',a.kickoff,'market',a.market,'selection',a.selection,'payload',a.payload,'expires_at',least(a.kickoff-interval '3 hours',t+interval '30 seconds',c.valid_until));
end $$;
create function public.betags_v25_dispatch_finish(p_id bigint,p_token uuid,p_state text,p_chat bigint,p_message bigint,p_http integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.betags_v25_user_alert_outbox%rowtype;
begin
 if p_state is null or p_state not in ('SENT','FAILED','UNCERTAIN','CANCELLED') or p_token is null then return jsonb_build_object('estado','INVALIDO'); end if;
 select * into a from public.betags_v25_user_alert_outbox where id=p_id for update;
 if not found or a.state<>'CLAIMED' or a.claim_token is distinct from p_token then return jsonb_build_object('estado','INVALIDO'); end if;
 if p_state='SENT' and (p_chat is distinct from a.chat_id or p_message is null or p_message<=0 or p_http is distinct from 200) then p_state:='UNCERTAIN'; end if;
 if p_state='SENT' and exists(select 1 from public.betags_v25_user_alert_outbox x where x.id<>a.id and x.chat_id=a.chat_id and x.message_id=p_message) then p_state:='UNCERTAIN'; end if;
 update public.betags_v25_user_alert_outbox set state=p_state,finished_at=clock_timestamp(),message_id=case when p_state='SENT' then p_message else null end,http_status=p_http where id=a.id;
 return jsonb_build_object('estado',p_state);
end $$;
revoke all on function public.betags_v25_dispatch_status(),public.betags_v25_dispatch_claim(),public.betags_v25_dispatch_finish(bigint,uuid,text,bigint,bigint,integer) from public,anon,authenticated,service_role;
grant execute on function public.betags_v25_dispatch_status() to authenticated;
grant execute on function public.betags_v25_dispatch_claim(),public.betags_v25_dispatch_finish(bigint,uuid,text,bigint,bigint,integer) to service_role;
