do $test$
declare n bigint; m bigint; existing bigint;
begin
 begin
 create temporary table betags_wake_test(id int primary key);
 create trigger wake_test after insert on betags_wake_test referencing new table as push_rows for each statement execute function scanner.wake_match_push();
 perform set_config('betags.match_push_wakeup','',true);
 select count(*) into existing from net.http_request_queue where url like '%/functions/v1/betags-match-push';
 insert into betags_wake_test select 1 where false;
 select count(*) into n from net.http_request_queue where url like '%/functions/v1/betags-match-push';
 if n<>existing then raise exception 'Empty insert triggered push'; end if;
 insert into betags_wake_test values(1),(2);
 select count(*) into n from net.http_request_queue where url like '%/functions/v1/betags-match-push';
 if n<>existing+1 then raise exception 'Wake failed'; end if;
 insert into betags_wake_test values(3);
 select count(*) into m from net.http_request_queue where url like '%/functions/v1/betags-match-push';
 if m<>n then raise exception 'Duplicate wake'; end if;
 raise sqlstate 'P9001' using message='rollback';
 exception when sqlstate 'P9001' then null;
 end;
end $test$;
select true as wake_test_passed,has_function_privilege('authenticated','scanner.wake_match_push()','execute') as direct_user_execute

do $test$
declare r uuid:=gen_random_uuid(); code text; b jsonb;
begin
 select decrypted_secret into code from vault.decrypted_secrets where name='betags_push_worker';
 if not exists(select from scanner.match_push where result between 200 and 299) then raise exception 'No sample';end if;
 begin
 insert into scanner.match_push(id,uid,fid,device,kind,payload,created,due,attempts,result)
 select r,uid,fid,device,'goal',payload,clock_timestamp(),now(),0,null
 from scanner.match_push where result between 200 and 299 order by created desc limit 1;
 b:=public.sc_push_batch(code);
 if not exists(select from scanner.match_push where id=r and attempts=1 and claimed_at is not null and due>now()) then raise exception 'Claim failed';end if;
 b:=public.sc_push_batch(code);
 if exists(select from jsonb_array_elements(b->'batch') p where p->>'id'=r::text) then raise exception 'Duplicate lease';end if;
 perform public.sc_push_batch(code,null,jsonb_build_array(jsonb_build_object('id',r,'status',201)));
 if not exists(select from scanner.match_push where id=r and result=201 and completed_at>=claimed_at and due is null) then raise exception 'Completion failed';end if;
 raise sqlstate 'P9001' using message='rollback';
 exception when sqlstate 'P9001' then null;end;
 if exists(select from scanner.match_push where id=r) then raise exception 'Unclean rollback';end if;
end $test$;
select true as dispatch_test_passed