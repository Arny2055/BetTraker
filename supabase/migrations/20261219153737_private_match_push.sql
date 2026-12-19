create table scanner.followed_games(
 uid uuid references auth.users(id) on delete cascade,
 fid integer references public.sc_games(id) on delete cascade,
 events text[] not null check(events <@ array['start','goal','correction','half','finish']),
 primary key(uid,fid));
create index followed_by_fixture on scanner.followed_games(fid);
create table scanner.push_devices(
 id uuid primary key default gen_random_uuid(), uid uuid not null references auth.users(id) on delete cascade,
 endpoint text unique not null, keys jsonb not null, updated_at timestamptz not null default now(),
 unique(uid,id));
create table scanner.match_push(
 id uuid primary key default gen_random_uuid(),uid uuid not null, fid int not null, device uuid not null,
 kind text not null, payload jsonb not null, created timestamptz not null default clock_timestamp(),
 due timestamptz default now(), attempts int default 0, result int,
 foreign key(uid,fid) references scanner.followed_games(uid,fid) on delete cascade,
 foreign key(uid,device) references scanner.push_devices(uid,id) on delete cascade);
create unique index push_one_phase on scanner.match_push(device,fid,kind) where kind in ('start','half','finish');
create index push_due on scanner.match_push(due) where due is not null;
alter table scanner.followed_games enable row level security;
alter table scanner.push_devices enable row level security;
alter table scanner.match_push enable row level security;
revoke all on scanner.followed_games,scanner.push_devices,scanner.match_push from public,anon,authenticated;
create function public.sc_watch_list() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('matches',coalesce((select jsonb_object_agg(f.fid,f.events) from scanner.followed_games f join public.sc_games g on g.id=f.fid where uid=auth.uid() and g.kick>=now()-interval '180 days'),'{}'::jsonb),
 'key',(select decrypted_secret from vault.decrypted_secrets where name='betags_push_public'))
$$;
create function public.sc_watch_game(game_id integer, alerts text[]) returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=scanner.verified_account();
begin
 if actor is null then raise insufficient_privilege;end if;
 if alerts is null then delete from scanner.followed_games where uid=actor and fid=game_id;
 else
 if cardinality(alerts)>5 or array_position(alerts,null) is not null then raise exception 'Alertas no válidas';end if;
 if not exists(select from public.sc_games where id=game_id and kick>=now()-interval '180 days') then raise exception 'Partido no disponible';end if;
 insert into scanner.followed_games values(actor,game_id,alerts) on conflict(uid,fid) do update set events=excluded.events;
 delete from scanner.match_push where uid=actor and fid=game_id and due is not null and not(kind=any(alerts));
 end if;
 return true;
end $$;
create function public.sc_push_device(subscription jsonb,enabled boolean) returns uuid language plpgsql security definer set search_path='' as $$
declare actor uuid:=scanner.verified_account(); ep text:=subscription->>'endpoint'; k jsonb:=subscription->'keys'; did uuid;
begin
 if actor is null then raise insufficient_privilege; end if;
 if not enabled then delete from scanner.push_devices where uid=actor and endpoint=ep;return null;end if;
 if ep is null or length(ep)>2000 or ep !~ '^https://(web[.]push[.]apple[.]com|fcm[.]googleapis[.]com|updates[.]push[.]services[.]mozilla[.]com|([a-z0-9-]+[.])*notify[.]windows[.]com)/[A-Za-z0-9_:/?&=.%+-]+$'
 or coalesce(k->>'p256dh','') !~ '^B[A-Za-z0-9_-]{86}=?$' or coalesce(k->>'auth','') !~ '^[A-Za-z0-9_-]{22}={0,2}$' then raise exception 'Suscripción de notificaciones no compatible';end if;
 perform pg_advisory_xact_lock(hashtext(actor::text));
 if (select count(*) from scanner.push_devices where uid=actor)>=10 and not exists(select from scanner.push_devices where uid=actor and endpoint=ep) then raise exception 'Límite de dispositivos alcanzado';end if;
 insert into scanner.push_devices(uid,endpoint,keys) values(actor,ep,jsonb_build_object('p256dh',k->>'p256dh','auth',k->>'auth'))
 on conflict(endpoint) do update set keys=excluded.keys,updated_at=now() where scanner.push_devices.uid=actor returning id into did;
 if did is null then raise exception 'Desactiva las alertas de la cuenta anterior en este dispositivo'; end if;
 return did;
end $$;
revoke all on function public.sc_watch_list(),public.sc_watch_game(integer,text[]),public.sc_push_device(jsonb,boolean) from public,anon;
grant execute on function public.sc_watch_list(),public.sc_watch_game(integer,text[]),public.sc_push_device(jsonb,boolean) to authenticated;
create function scanner.queue_match_push() returns trigger language plpgsql security definer set search_path='' as $$
declare kinds text[]:='{}'; k text; live text[]:=array['1H','HT','2H','ET','BT','P','LIVE']; done text[]:=array['FT','AET','PEN'];
begin
 if new.kick not between now()-interval '8 hours' and now()+interval '30 minutes' or not exists(select from scanner.followed_games where fid=new.id) then return new; end if;
 if old.status in ('NS','TBD') and new.status=any(live) then kinds:=array_append(kinds,'start');end if;
 if (new.status=any(live) or new.status=any(done)) and not(old.status=any(done)) and new.hg is not null and new.ag is not null
 and (coalesce(old.hg,0),coalesce(old.ag,0)) is distinct from (new.hg,new.ag)
 and (old.status=any(live) or (old.status in ('NS','TBD') and new.status=any(live))) then
 kinds:=array_append(kinds,case when new.hg<old.hg or new.ag<old.ag then 'correction' else 'goal' end);
 end if;
 if new.status='HT' and old.status<>'HT' then kinds:=array_append(kinds,'half');end if;
 if new.status=any(done) and not(old.status=any(done)) then kinds:=array_append(kinds,'finish');end if;
 foreach k in array kinds loop
 insert into scanner.match_push(uid,fid,device,kind,payload)
 select f.uid,new.id,d.id,k,jsonb_build_object('fid',new.id,'lid',new.lid,'day',(new.kick at time zone 'America/Mexico_City')::date,
 'title',case k when 'start' then 'Comenzó el partido' when 'goal' then '⚽ Gol · '||case when new.hg>coalesce(old.hg,0) and new.ag>coalesce(old.ag,0) then 'Marcador actualizado' when new.hg>coalesce(old.hg,0) then new.home else new.away end when 'half' then 'Medio tiempo' when 'finish' then 'Final del partido' else 'Corrección del marcador' end,
 'body',new.home||'  '||coalesce(new.hg::text,'–')||' - '||coalesce(new.ag::text,'–')||'  '||new.away)
 from scanner.followed_games f join scanner.push_devices d on d.uid=f.uid where f.fid=new.id and k=any(f.events)
 on conflict do nothing;
 end loop;
 return new;
exception when others then raise warning 'BETAGS push queue error %',sqlstate;return new;
end $$;
revoke all on function scanner.queue_match_push() from public,anon,authenticated;
create trigger betags_match_push after update on public.sc_games for each row
 when (old.status is distinct from new.status or old.hg is distinct from new.hg or old.ag is distinct from new.ag)
 execute function scanner.queue_match_push();
do $$ begin perform vault.create_secret(encode(extensions.gen_random_bytes(32),'hex'),'betags_push_worker');end $$;
create function public.sc_push_batch(passcode text, pair jsonb default null, results jsonb default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare pub text; priv text; batch jsonb; item jsonb;
begin
 if passcode is null or not exists(select from vault.decrypted_secrets where name='betags_push_worker' and decrypted_secret=passcode) then raise insufficient_privilege;end if;
 if results is not null then
 for item in select value from jsonb_array_elements(results) loop
 update scanner.match_push set result=(item->>'status')::int, due=case when (item->>'status')::int in (0,408,429,500,502,503,504) and attempts<3 then now()+interval '30 seconds' end where id=(item->>'id')::uuid;
 if (item->>'status')::int in (404,410) then delete from scanner.push_devices where id=(select device from scanner.match_push where id=(item->>'id')::uuid);end if;
 end loop;
 return '{}'::jsonb;
 end if;
 perform pg_advisory_xact_lock(61372843);
 select decrypted_secret into pub from vault.decrypted_secrets where name='betags_push_public';
 if pub is null then
 if pair is null then return '{"init":true}'::jsonb;end if;
 pub:=pair->>'publicKey';
 perform vault.create_secret(pub,'betags_push_public');
 perform vault.create_secret(pair->>'privateKey','betags_push_private');
 end if;
 select decrypted_secret into priv from vault.decrypted_secrets where name='betags_push_private';
 with candidates as (
 select id from scanner.match_push where due<=now() and attempts<3 and created>now()-interval '5 min' order by created limit 40 for update skip locked
 ), leased as (
 update scanner.match_push q set due=now()+interval '75 seconds',attempts=attempts+1 from candidates c where q.id=c.id returning q.*
 )
 select jsonb_agg(jsonb_build_object('id',l.id,'payload',l.payload,'subscription',jsonb_build_object('endpoint',d.endpoint,'keys',d.keys)) order by l.created) into batch from leased l join scanner.push_devices d on d.id=l.device;
 return jsonb_build_object('publicKey',pub,'privateKey',priv,'batch',coalesce(batch,'[]'::jsonb));
end $$;
revoke all on function public.sc_push_batch(text,jsonb,jsonb) from public,anon,authenticated;
grant execute on function public.sc_push_batch(text,jsonb,jsonb) to service_role;
create function scanner.run_match_push(force_check boolean default false) returns bigint language plpgsql security definer set search_path='' as $$
declare request_id bigint;
begin
 if force_check or exists(select from scanner.match_push where due<=now() and attempts<3 and created>now()-interval '5 minutes') then
 select net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/betags-match-push',
 headers:=jsonb_build_object('Content-Type','application/json','x-betags-worker',(select decrypted_secret from vault.decrypted_secrets where name='betags_push_worker')),body:='{}'::jsonb,timeout_milliseconds:=30000) into request_id;
 end if;
 return request_id;
end $$;
revoke all on function scanner.run_match_push(boolean) from public,anon,authenticated;
select cron.schedule('betags-match-push','15 seconds','select scanner.run_match_push()');
select cron.schedule('betags-match-push-clean','27 5 * * *',$job$delete from scanner.match_push where created<now()-interval '7 days'$job$);
notify pgrst,'reload schema';