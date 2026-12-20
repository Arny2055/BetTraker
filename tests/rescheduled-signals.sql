begin;
select pg_advisory_xact_lock(712091);
select pg_advisory_xact_lock(712092);
-- Run in a transaction; no messages or permanent fixture modifications.
do $test$
declare p public.sc_picks%rowtype; test_kick timestamptz; n int;
begin
 select x.* into p from public.sc_picks x join public.sc_games g on g.id=x.fid where x.eval_state='eligible' and x.profit is null and g.status='NS' and g.kick>now() and g.kick=x.entry_kick limit 1;
 if not found then raise exception 'No qualifying pending fixture for integration test';end if;
 begin
  update public.sc_games set status='PST' where id=p.fid;
  if (select eval_state from public.sc_picks where (bot,fid,market,entry_kick)=(p.bot,p.fid,p.market,p.entry_kick))<>'postponed' then raise exception 'Postponement not tracked';end if;
  update public.sc_games set status='NS',kick=p.entry_kick+interval '30 minutes' where id=p.fid;
  if (select eval_state from public.sc_picks where (bot,fid,market,entry_kick)=(p.bot,p.fid,p.market,p.entry_kick))<>'eligible' then raise exception 'Short shift should reactivate';end if;
  test_kick:=p.entry_kick+interval '25 hours';
  update public.sc_games set kick=test_kick where id=p.fid;
  if (select eval_state from public.sc_picks where (bot,fid,market,entry_kick)=(p.bot,p.fid,p.market,p.entry_kick))<>'rescheduled' then raise exception 'Long shift not excluded';end if;
  insert into public.sc_picks(bot,fid,market,price,book,prob,ev,created,seen,rules,entry_kick) values(p.bot,p.fid,p.market,p.price,p.book,p.prob,p.ev,p.created,p.seen,p.rules,test_kick);
  insert into public.sc_picks(bot,fid,market,price,book,prob,ev,created,seen,rules,entry_kick) values(p.bot,p.fid,p.market,p.price,p.book,p.prob,p.ev,p.created,p.seen,p.rules,test_kick) on conflict do nothing;
  select count(*) into n from public.sc_picks where (bot,fid,market)=(p.bot,p.fid,p.market) and eval_state<>'rescheduled';
  if n<>1 then raise exception 'Duplicate active pick';end if;
  if not exists(select from scanner.fixture_schedule_events where fid=p.fid and new_kick=p.entry_kick+interval '25 hours') then raise exception 'Missing schedule event';end if;
  raise sqlstate 'ZX001' using message='Integration test passed; rollback fixture and pick changes';
 exception when sqlstate 'ZX001' then raise notice 'Integration test passed and rolled back';
 end;
end $test$;
rollback;
