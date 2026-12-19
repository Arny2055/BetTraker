do $test$
declare sample jsonb; result jsonb; token text; testpath text:='fixtures?date=2099-01-01&test=rollback';
begin
 select to_jsonb(g) || jsonb_build_object('hg',coalesce(g.hg,0)+1,'ag',coalesce(g.ag,0)) into sample
 from sc_games g join scanner.followed_games f on g.id=f.fid join scanner.push_devices d on d.uid=f.uid
 where g.status in ('1H','2H') and 'goal'=any(f.events) and g.kick between now()-interval '4 hours' and now() limit 1;
 if sample is null then raise exception 'No live sample';end if;
 select decrypted_secret into token from vault.decrypted_secrets where name='scanner_token';
 begin
 insert into scanner.log(path) values(testpath);
 perform set_config('betags.match_push_wakeup','',true);
 result:=public.sc_sync(token,testpath,jsonb_build_object('rows',jsonb_build_array(sample)));
 if result is distinct from '{"match_push_ready":true}'::jsonb then raise exception 'Missing dispatch indicator';end if;
 raise sqlstate 'P9001' using message='rollback';
 exception when sqlstate 'P9001' then null;
 end;
end $test$;
select true as sync_trigger_passed