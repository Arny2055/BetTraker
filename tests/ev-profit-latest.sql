\set ON_ERROR_STOP on
-- Includes the original contract, rollback and reinstall in the same disposable database.
\ir ev-profit-observation.sql
\ir ../docs/proposals/ev-profit-latest.sql
do $$begin
 assert (select count(*) from scanner.bot_ev_decisions where last_decision is not null)=0,'no inferred history';
end$$;
-- Add exact new queued picks to the synthetic predecessor.
insert into public.sc_picks select bot,i,market,entry_kick,created,null,eval_state,rules,price,book,ev,seen
 from public.sc_picks cross join generate_series(5,6) i
 where bot='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' and fid=1;
insert into scanner.alerts select 100+fid,bot,fid,market,entry_kick,created,'queued','m',price,book,ev,seen
 from public.sc_picks where fid in (5,6);
select public.sc_telegram(null,'claim',null,null,null);
create temp table ev_initial as select * from scanner.bot_ev_decisions where fid in (5,6);
do $$begin
 assert (select count(*) from ev_initial where decision='pass' and last_decision='pass' and revision=2 and last_revision=2)=2;
end$$;
-- Repeat unchanged: no latest timestamp churn.
select public.sc_telegram(null,'claim',null,null,null);
do $$begin
 assert (select bool_and(d.last_decided_at=i.last_decided_at) from scanner.bot_ev_decisions d join ev_initial i using(bot,fid,market,entry_kick));
end$$;
-- Synthetic configuration evolution: exact same economics; new evidence silences the pick.
create or replace function scanner.ev_range_silent(b public.sc_bots,p_model text,p_ev numeric) returns boolean language sql stable as $$
 select coalesce((select enabled and (p_ev is null or p_ev<0 or revision>=3) from scanner.bot_ev_filter where bot=b.id),false)
$$;
update scanner.bot_ev_filter set revision=3 where bot='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
-- fid 6 economics change; never append that evaluation to the old observation.
update public.sc_picks set price=3 where fid=6;
update scanner.alerts set price=3 where fid=6;
select public.sc_bot_ev_filter('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','toggle',true,30,null,null,null,3,5);
do $$begin
 assert (select state='expired' from scanner.alerts where fid=5),'actual gate result unchanged';
 assert (select d.decision='pass' and d.revision=2 and d.decided_at=i.decided_at and d.last_decision='silent' and d.last_revision=3 and d.last_decided_at>=i.last_decided_at
   from scanner.bot_ev_decisions d join ev_initial i using(bot,fid,market,entry_kick) where d.fid=5),'initial immutable, latest explicit';
 assert (select last_decision='pass' and last_revision=2 from scanner.bot_ev_decisions where fid=6),'no cross-snapshot attribution';
 assert (select last_decision is null from scanner.bot_ev_decisions where fid=2),'legacy stays unknown';
end$$;
update public.sc_picks set profit=-1 where fid=5;
set role authenticated;
select set_config('test.uid','11111111-1111-1111-1111-111111111111',false);
do $$declare a jsonb;begin
 a:=public.sc_bot_ev_profit('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
 assert (select count(*) from jsonb_array_elements(a) x where x->>'fid'='5' and x->>'decision'='pass' and x->>'last_decision'='silent')=1;
 assert (select count(*) from jsonb_array_elements(a) x where x->>'fid'='6')=0;
 assert (select count(*) from jsonb_array_elements(a) x where x->>'fid'='2' and x->>'last_decision' is null)=1;
 assert jsonb_array_length(public.sc_bot_ev_profit('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',2,'O',(a->0->>'entry_kick')::timestamptz))=1;
 begin perform public.sc_bot_ev_profit('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');raise exception 'foreign bot allowed';exception when insufficient_privilege then null;end;
end$$;
select set_config('test.uid','33333333-3333-3333-3333-333333333333',false);
do $$begin begin perform public.sc_bot_ev_profit('cccccccc-cccc-cccc-cccc-cccccccccccc');raise exception 'unpermitted allowed';exception when insufficient_privilege then null;end;end$$;
reset role;
do $$begin
 assert not has_table_privilege('authenticated','scanner.bot_ev_decisions','SELECT');
 assert not has_function_privilege('anon','public.sc_bot_ev_profit(uuid,integer,text,timestamptz)','EXECUTE');
 assert not has_function_privilege('authenticated','scanner.ev_gate_observed(public.sc_bots,scanner.alerts)','EXECUTE');
end$$;
\ir ../docs/proposals/ev-profit-latest-rollback.sql
do $$begin
 assert (select last_decision='silent' and last_revision=3 from scanner.bot_ev_decisions where fid=5),'rollback preserves evidence';
 assert position('do nothing' in pg_get_functiondef('scanner.ev_gate_observed(public.sc_bots,scanner.alerts)'::regprocedure))>0;
 assert position('d.last_decision' in pg_get_functiondef('public.sc_bot_ev_profit(uuid,integer,text,timestamptz)'::regprocedure))=0;
end$$;
\ir ../docs/proposals/ev-profit-latest.sql
do $$begin
 assert (select last_decision='silent' and last_revision=3 from scanner.bot_ev_decisions where fid=5),'reinstall preserves evidence';
end$$;
