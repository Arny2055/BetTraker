
-- Separate owner-only alert channel. Existing match notifications, favorites and Telegram are unchanged.
create table scanner.live_paper_push_settings(
 uid uuid primary key references auth.users(id) on delete cascade,
 enabled boolean not null default false,
 updated_at timestamptz not null default now()
);
create table scanner.live_paper_push(
 id uuid primary key default gen_random_uuid(),
 uid uuid not null,device uuid not null,period text not null,fid integer not null,
 payload jsonb not null,created timestamptz not null default now(),expires_at timestamptz not null,
 due timestamptz default now(),attempts integer not null default 0 check(attempts between 0 and 2),
 claimed_at timestamptz,completed_at timestamptz,result integer,
 foreign key(uid,device) references scanner.push_devices(uid,id) on delete cascade,
 foreign key(period,fid) references scanner.live_paper_picks(period,fid),
 unique(device,period,fid)
);
create index live_paper_push_due on scanner.live_paper_push(due) where due is not null;
create index live_paper_picks_recent on scanner.live_paper_picks(recorded_at);
alter table scanner.live_paper_push_settings enable row level security;
alter table scanner.live_paper_push enable row level security;
revoke all on scanner.live_paper_push_settings,scanner.live_paper_push from public,anon,authenticated;
create function scanner.live_paper_push_payload(p scanner.live_paper_picks) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('fid',p.fid,'lid',p.lid,'day',(p.kick at time zone 'America/Mexico_City')::date,
 'title','⚽ OMG '||p.period||' · Señal experimental',
 'body',p.home_name||' '||p.hg||'–'||p.ag||' '||p.away_name||' · '||p.minute||'′'||E'\nOver '||round(p.line,1)||' '||p.period||' · Cuota '||round(p.price,2)||' · Prob. '||round((p.probability*100)::numeric,1)||'% · EV '||round((p.ev*100)::numeric,1)||'%'||E'\nSimulación · API-Football')
$$;
create function scanner.enqueue_live_paper_push() returns integer language plpgsql security definer set search_path='' as $$
declare n int;
begin
 insert into scanner.live_paper_push(uid,device,period,fid,payload,expires_at)
 select s.uid,d.id,p.period,p.fid,scanner.live_paper_push_payload(p),least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds')
 from scanner.live_paper_picks p join scanner.live_paper_bots b on b.period=p.period and b.active
 join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.status=case p.period when 'HT' then '1H' else '2H' end and g.hg=p.hg and g.ag=p.ag and g.elapsed between p.minute and p.minute+1
 cross join scanner.live_paper_push_settings s join scanner.push_devices d on d.uid=s.uid
 where s.enabled and s.updated_at<=p.captured_at and d.updated_at<=p.recorded_at
 and p.result_state='pending' and p.recorded_at>now()-interval '30 seconds' and p.captured_at>now()-interval '40 seconds'
 and least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds')>now()
 on conflict(device,period,fid) do nothing;
 get diagnostics n=row_count;return n;
end $$;
create function scanner.run_live_paper_push() returns bigint language plpgsql security definer set search_path='' as $$
declare rid bigint;
begin
 perform scanner.enqueue_live_paper_push();
 update scanner.live_paper_push set due=null,result=499,completed_at=clock_timestamp()
 where due is not null and expires_at<=now() and (claimed_at is null or claimed_at<now()-interval '35 seconds');
 if exists(select from scanner.live_paper_push where due<=now() and expires_at>now() and attempts<2) and current_setting('betags.live_paper_push_wakeup',true) is distinct from '1' then
  select net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/betags-live-paper-push',
   headers:=jsonb_build_object('Content-Type','application/json','x-betags-worker',(select decrypted_secret from vault.decrypted_secrets where name='betags_push_worker')),
   body:='{}'::jsonb,timeout_milliseconds:=30000) into rid;
  perform set_config('betags.live_paper_push_wakeup','1',true);
 end if;return rid;
end $$;
create function scanner.wake_live_paper_push() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select from new_picks) then perform scanner.run_live_paper_push();end if;
 return null;
exception when others then raise warning 'BETAGS live paper alert wake error %',sqlstate;return null;
end $$;
create trigger betags_wake_live_paper_push after insert on scanner.live_paper_picks referencing new table as new_picks for each statement execute function scanner.wake_live_paper_push();
create function public.sc_live_paper_push_config(p_enabled boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=scanner.verified_account();
begin
 if a is null or not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 if p_enabled is null then raise exception 'Invalid setting';end if;
 insert into scanner.live_paper_push_settings(uid,enabled) values(a,p_enabled)
 on conflict(uid) do update set enabled=excluded.enabled,updated_at=case when scanner.live_paper_push_settings.enabled is distinct from excluded.enabled then now() else scanner.live_paper_push_settings.updated_at end;
 if not p_enabled then
 update scanner.live_paper_push set due=null,result=499,completed_at=now() where uid=a and due is not null and (claimed_at is null or claimed_at<now()-interval '35 seconds');
 end if;
 return jsonb_build_object('enabled',p_enabled,'devices',(select count(*) from scanner.push_devices where uid=a));
end $$;
create function public.sc_live_paper_push_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a uuid:=scanner.verified_account();
begin
 if a is null or not coalesce((public.sc_capacity()->>'manage_accounts')::boolean,false) then raise exception 'Denied';end if;
 return jsonb_build_object('enabled',coalesce((select enabled from scanner.live_paper_push_settings where uid=a),false),'devices',(select count(*) from scanner.push_devices where uid=a),
 'accepted',(select count(*) from scanner.live_paper_push where uid=a and result between 200 and 299 and created>now()-interval '24 hours'),
 'expired',(select count(*) from scanner.live_paper_push where uid=a and result=499 and created>now()-interval '24 hours'));
end $$;
create function public.sc_live_paper_push_batch(passcode text,results jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare pub text;priv text;batch jsonb;item jsonb; code int; did uuid;
begin
 if passcode is null or not exists(select from vault.decrypted_secrets where name='betags_push_worker' and decrypted_secret=passcode) then raise insufficient_privilege;end if;
 if results is not null then
  for item in select value from jsonb_array_elements(results) loop
   code:=(item->>'status')::int;
   did:=null;
   update scanner.live_paper_push set result=code,completed_at=clock_timestamp(),due=case when code in(0,408,429,500,502,503,504) and attempts<2 and expires_at>now()+interval '10 seconds' then now()+interval '10 seconds' end
   where id=(item->>'id')::uuid and claimed_at is not null returning device into did;
   if code in(404,410) and did is not null then delete from scanner.push_devices where id=did;end if;
  end loop;
  return '{}'::jsonb;
 end if;
 perform pg_advisory_xact_lock(61372844);
 select decrypted_secret into pub from vault.decrypted_secrets where name='betags_push_public';
 select decrypted_secret into priv from vault.decrypted_secrets where name='betags_push_private';
 if pub is null or priv is null then raise exception 'Push not initialized';end if;
 with candidates as (
  select q.id from scanner.live_paper_push q
  join scanner.live_paper_push_settings s on s.uid=q.uid and s.enabled
  join scanner.live_paper_picks p on (p.period,p.fid)=(q.period,q.fid) and p.result_state='pending'
  join scanner.live_paper_bots b on b.period=p.period and b.active
  join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.status=case p.period when 'HT' then '1H' else '2H' end and g.hg=p.hg and g.ag=p.ag and g.elapsed between p.minute and p.minute+1
  where q.due<=now() and q.attempts<2 and q.expires_at>now()+interval '2 seconds'
  order by q.created limit 12 for update of q skip locked
 ), leased as (
  update scanner.live_paper_push q set due=now()+interval '35 seconds',attempts=attempts+1,claimed_at=clock_timestamp(),completed_at=null from candidates c where q.id=c.id returning q.*
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',l.id,'payload',l.payload,'expires_at',l.expires_at,'subscription',jsonb_build_object('endpoint',d.endpoint,'keys',d.keys)) order by l.created),'[]'::jsonb) into batch
 from leased l join scanner.push_devices d on d.id=l.device and d.uid=l.uid;
 return jsonb_build_object('publicKey',pub,'privateKey',priv,'batch',batch);
end $$;
revoke all on function scanner.live_paper_push_payload(scanner.live_paper_picks),scanner.enqueue_live_paper_push(),scanner.run_live_paper_push(),scanner.wake_live_paper_push() from public,anon,authenticated;
revoke all on function public.sc_live_paper_push_batch(text,jsonb) from public,anon,authenticated;
grant execute on function public.sc_live_paper_push_batch(text,jsonb) to service_role;
revoke all on function public.sc_live_paper_push_config(boolean),public.sc_live_paper_push_status() from public,anon;
grant execute on function public.sc_live_paper_push_config(boolean),public.sc_live_paper_push_status() to authenticated;
select cron.schedule('betags-live-paper-push','15 seconds','select scanner.run_live_paper_push()');
notify pgrst,'reload schema';
