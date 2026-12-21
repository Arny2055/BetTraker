-- STAGED ONLY: do not deploy until APNs credentials and native device testing are ready.
begin;
create table if not exists scanner.ios_activities (
  uid uuid not null references auth.users(id) on delete cascade,
  activity_id text not null,
  fid integer not null,
  token text not null,
  expires_at timestamptz not null default now()+interval '8 hours',
  last_state jsonb,
  last_sent timestamptz,
  due timestamptz not null default now(),
  lease uuid,
  attempts integer not null default 0,
  primary key(uid,activity_id),
  unique(token)
);
alter table scanner.ios_activities enable row level security;
revoke all on scanner.ios_activities from public,anon,authenticated;
create index if not exists ios_activity_due on scanner.ios_activities(due);

create or replace function public.sc_ios_register_activity(p_activity_id text,p_fixture integer,p_token text)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid := scanner.verified_account();
begin
  if actor is null then raise insufficient_privilege; end if;
  if p_activity_id is null or length(p_activity_id) not between 1 and 128
     or p_token is null or p_token !~ '^[0-9a-f]{32,512}$' or length(p_token)%2<>0 then
    raise exception 'Registro inválido';
  end if;
  if not exists(select 1 from scanner.followed_games f
      join public.sc_games g on g.id=f.fid
      where f.uid=actor and f.fid=p_fixture
      and g.status in ('1H','HT','2H','ET','BT','P','LIVE','SUSP','INT')
      and g.kick between now()-interval '8 hours' and now()+interval '1 hour') then
    raise insufficient_privilege;
  end if;
  -- Prevent concurrent operations from bypassing the per-account bound.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(actor::text,941));
  delete from scanner.ios_activities where uid=actor and expires_at<=now();
  if not exists(select 1 from scanner.ios_activities where uid=actor and activity_id=p_activity_id)
      and (select count(*) from scanner.ios_activities where uid=actor)>=10 then
    raise exception 'Límite de actividades alcanzado';
  end if;
  insert into scanner.ios_activities(uid,activity_id,fid,token)
    values(actor,p_activity_id,p_fixture,p_token)
  on conflict(uid,activity_id) do update set token=excluded.token,due=now(),lease=null,
    attempts=0,last_sent=null,last_state=null
    where scanner.ios_activities.fid=excluded.fid;
  if not found then raise exception 'Actividad no válida'; end if;
  return true;
end $$;
revoke all on function public.sc_ios_register_activity(text,integer,text) from public,anon,authenticated;
grant execute on function public.sc_ios_register_activity(text,integer,text) to authenticated;

create or replace function public.sc_ios_stop_activity(p_activity_id text)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=scanner.verified_account();
begin
  if actor is null then raise insufficient_privilege; end if;
  delete from scanner.ios_activities where uid=actor and activity_id=p_activity_id;
  return true;
end $$;
revoke all on function public.sc_ios_stop_activity(text) from public,anon,authenticated;
grant execute on function public.sc_ios_stop_activity(text) to authenticated;

-- Only the server may claim tokens. No access from browser/mobile clients.
create or replace function public.sc_ios_claim_activities()
returns table(lease uuid,token text,state jsonb,ending boolean)
language plpgsql security definer set search_path='' as $$
begin
  delete from scanner.ios_activities a where a.expires_at<=now();
  return query
  with eligible as (
    select a.uid,a.activity_id,
           coalesce(case when g.id is not null then jsonb_build_object(
               'homeGoals',g.hg,'awayGoals',g.ag,'minute',g.elapsed,'status',g.status) end,
               a.last_state,jsonb_build_object('status','TBD')) as current_state,
           (g.id is null or g.status in ('FT','AET','PEN','PST','CANC','ABD','AWD','WO')
             or f.uid is null) as ending
    from scanner.ios_activities a
    left join public.sc_games g on g.id=a.fid
    left join scanner.followed_games f on f.uid=a.uid and f.fid=a.fid
    where a.due<=now() and a.expires_at>now()
    order by a.due
    limit 100
    for update of a skip locked
  ), claimed as (
    update scanner.ios_activities a
      set lease=case when e.ending or a.last_state is distinct from e.current_state
             or a.last_sent is null or a.last_sent<now()-interval '2 minutes'
             then gen_random_uuid() else null end,
          due=case when e.ending or a.last_state is distinct from e.current_state
             or a.last_sent is null or a.last_sent<now()-interval '2 minutes'
             then now()+interval '2 minutes' else now()+interval '45 seconds' end
      from eligible e where a.uid=e.uid and a.activity_id=e.activity_id
      returning a.lease,a.token,e.current_state,e.ending,a.last_state,a.last_sent
  )
  select c.lease,c.token,c.current_state,c.ending from claimed c
    where c.lease is not null;
end $$;
revoke all on function public.sc_ios_claim_activities() from public,anon,authenticated;
grant execute on function public.sc_ios_claim_activities() to service_role;

create or replace function public.sc_ios_ack_activity(p_lease uuid,p_state jsonb,p_outcome text)
returns boolean language plpgsql security definer set search_path='' as $$
begin
  if p_outcome in ('ended','invalid') then
    delete from scanner.ios_activities a where a.lease=p_lease;
  elsif p_outcome='sent' then
    update scanner.ios_activities a
      set last_state=p_state,last_sent=now(),due=now()+interval '45 seconds',lease=null,attempts=0
      where a.lease=p_lease;
  elsif p_outcome='retry' then
    update scanner.ios_activities a
      set due=now()+make_interval(secs=>least(600,30*(a.attempts+1))),lease=null,attempts=a.attempts+1
      where a.lease=p_lease;
  else raise exception 'Resultado inválido'; end if;
  return true;
end $$;
revoke all on function public.sc_ios_ack_activity(uuid,jsonb,text) from public,anon,authenticated;
grant execute on function public.sc_ios_ack_activity(uuid,jsonb,text) to service_role;
commit;
