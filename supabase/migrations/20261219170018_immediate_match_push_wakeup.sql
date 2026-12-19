set local lock_timeout='4s';
alter table scanner.match_push add column claimed_at timestamptz, add column completed_at timestamptz;
CREATE OR REPLACE FUNCTION public.sc_push_batch(passcode text, pair jsonb DEFAULT NULL::jsonb, results jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare pub text; priv text; batch jsonb; item jsonb;
begin
 if passcode is null or not exists(select from vault.decrypted_secrets where name='betags_push_worker' and decrypted_secret=passcode) then raise insufficient_privilege;end if;
 if results is not null then
 for item in select value from jsonb_array_elements(results) loop
 update scanner.match_push set result=(item->>'status')::int,completed_at=clock_timestamp(), due=case when (item->>'status')::int in (0,408,429,500,502,503,504) and attempts<3 then now()+interval '30 seconds' end where id=(item->>'id')::uuid;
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
 update scanner.match_push q set due=now()+interval '75 seconds',attempts=attempts+1,claimed_at=clock_timestamp(),completed_at=null from candidates c where q.id=c.id returning q.*
 )
 select jsonb_agg(jsonb_build_object('id',l.id,'payload',l.payload,'subscription',jsonb_build_object('endpoint',d.endpoint,'keys',d.keys)) order by l.created) into batch from leased l join scanner.push_devices d on d.id=l.device;
 return jsonb_build_object('publicKey',pub,'privateKey',priv,'batch',coalesce(batch,'[]'::jsonb));
end $function$
;
create function scanner.wake_match_push() returns trigger language plpgsql security definer set search_path='' as $$
begin
 -- A successful insert wakes the existing dispatcher after commit via pg_net.
 -- A single wake per transaction is sufficient even when several games change.
 if exists(select from push_rows) and current_setting('betags.match_push_wakeup',true) is distinct from '1' then
 perform scanner.run_match_push(true);
 perform set_config('betags.match_push_wakeup','1',true);
 end if;
 return null;
exception when others then
 -- A failed wake must never roll back a score or lose the saved notification.
 -- The existing 15-second cron will pick up due entries.
 raise warning 'BETAGS immediate push wake failed: %',sqlstate;
 return null;
end $$;
revoke all on function scanner.wake_match_push() from public,anon,authenticated;
create trigger betags_wake_match_push after insert on scanner.match_push
 referencing new table as push_rows for each statement execute function scanner.wake_match_push();
