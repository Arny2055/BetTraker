\set ON_ERROR_STOP on
-- Run only in the disposable test database; synthetic pre-existing contracts.
create schema scanner;
create role anon nologin;
create role authenticated nologin;
create table public.sc_bots(id uuid primary key,owner uuid not null,active boolean not null,deleted_at timestamptz);
create table public.sc_picks(bot uuid,fid integer,market text,entry_kick timestamptz,created timestamptz,profit numeric,eval_state text,rules jsonb,price numeric,book text,ev numeric,seen timestamptz,primary key(bot,fid,market,entry_kick));
create table scanner.alerts(id bigint primary key,bot uuid,fid integer,market text,kick timestamptz,created timestamptz,state text,model text,price numeric,book text,ev numeric,seen timestamptz);
create table scanner.bot_ev_filter(bot uuid primary key,enabled boolean,revision bigint);
create function scanner.verified_account() returns uuid language sql stable as $$select nullif(current_setting('test.uid',true),'')::uuid$$;
create function scanner.has_access(who uuid,feature text) returns boolean language sql stable as $$select who='11111111-1111-1111-1111-111111111111'::uuid or who='22222222-2222-2222-2222-222222222222'::uuid$$;
create function scanner.ev_range_silent(b public.sc_bots,p_model text,p_ev numeric) returns boolean language sql stable as $$select coalesce((select enabled and (p_ev is null or p_ev<0) from scanner.bot_ev_filter where bot=b.id),false)$$;
-- Same two gate call sites and signatures as the reviewed predecessor; unrelated actions omitted.
create function public.sc_telegram(token text,action text,item bigint,mid bigint,delay integer) returns jsonb language plpgsql security definer set search_path='' as $$begin
 update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.ev_range_silent(b,a.model,a.ev);
 return null; end$$;
create function public.sc_bot_ev_filter(target uuid,operation text,enabled boolean,min_sample integer,first_day date,last_day date,house text,expected_revision bigint,min_profit numeric) returns jsonb language plpgsql security definer set search_path='' as $$declare b public.sc_bots; expired_unsent integer; begin
 select * into b from public.sc_bots where id=target;
 update scanner.alerts a set state='expired' where a.bot=target and a.state='queued' and scanner.ev_range_silent(b, a.model, a.ev);
 get diagnostics expired_unsent=row_count; return jsonb_build_object('expired',expired_unsent); end$$;
insert into public.sc_bots values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111',true,null),('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222',true,null),('cccccccc-cccc-cccc-cccc-cccccccccccc','33333333-3333-3333-3333-333333333333',true,null);
insert into scanner.bot_ev_filter values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',true,1),('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',false,1),('cccccccc-cccc-cccc-cccc-cccccccccccc',true,1);
insert into public.sc_picks select b.id,i,'O',now()+interval '1 day',now()-interval '1 minute',null,'eligible','{"model":"m"}',2,'A',case when i=2 then -7 else 7 end,now()-interval '1 minute' from public.sc_bots b cross join generate_series(1,4) i;
insert into scanner.alerts select row_number() over(),bot,fid,market,entry_kick,created,'queued','m',price,book,ev,seen from public.sc_picks;
-- mismatch and already-sent rows never classified.
update scanner.alerts set price=3 where fid=3;
update scanner.alerts set state='sent' where fid=4;
\ir ../docs/proposals/ev-profit-observation.sql
select public.sc_telegram(null,'claim',null,null,null);
do $$begin
 assert (select count(*) from scanner.bot_ev_decisions)=2,'only exact eligible signals of permitted enabled bot';
 assert (select decision from scanner.bot_ev_decisions where fid=1)='pass';
 assert (select decision from scanner.bot_ev_decisions where fid=2)='silent';
 assert (select state from scanner.alerts where bot='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' and fid=2)='expired','gate preserved';
 assert (select state from scanner.alerts where bot='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' and fid=2)='queued','disabled unchanged';
 assert not has_table_privilege('authenticated','scanner.bot_ev_decisions','SELECT');
 assert not has_function_privilege('anon','public.sc_bot_ev_profit(uuid,integer,text,timestamptz)','EXECUTE');
 assert not has_function_privilege('authenticated','scanner.ev_gate_observed(public.sc_bots,scanner.alerts)','EXECUTE');
end$$;
-- Repeated evaluation and new config do not rewrite first observation.
update scanner.bot_ev_filter set revision=2 where bot='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
select public.sc_bot_ev_filter('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','toggle',true,30,null,null,null,2,5);
do $$begin assert (select count(*) from scanner.bot_ev_decisions)=2;assert (select max(revision) from scanner.bot_ev_decisions)=1;end$$;
update public.sc_picks set profit=1 where fid=1;
set role authenticated;
select set_config('test.uid','11111111-1111-1111-1111-111111111111',false);
do $$declare a jsonb;begin
 a:=public.sc_bot_ev_profit('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');assert jsonb_array_length(a)=2;
 assert jsonb_array_length(public.sc_bot_ev_profit('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',1,'O',(a->0->>'entry_kick')::timestamptz))=1;
 begin perform public.sc_bot_ev_profit('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');raise exception 'foreign bot allowed';exception when insufficient_privilege then null;end;
end$$;
select set_config('test.uid','33333333-3333-3333-3333-333333333333',false);
do $$begin begin perform public.sc_bot_ev_profit('cccccccc-cccc-cccc-cccc-cccccccccccc');raise exception 'unpermitted allowed';exception when insufficient_privilege then null;end;end$$;
reset role;
update public.sc_picks set price=4 where fid=1 and bot='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
select set_config('test.uid','11111111-1111-1111-1111-111111111111',false);
do $$begin assert jsonb_array_length(public.sc_bot_ev_profit('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'))=1,'changed economic snapshot excluded';end$$;
\ir ../docs/proposals/ev-profit-observation-rollback.sql
do $$begin assert (select count(*) from scanner.bot_ev_decisions)=2,'rollback preserves evidence';assert position('scanner.ev_range_silent(b,a.model,a.ev)' in pg_get_functiondef('public.sc_telegram(text,text,bigint,bigint,integer)'::regprocedure))>0;assert position('scanner.ev_range_silent(b, a.model, a.ev)' in pg_get_functiondef('public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint,numeric)'::regprocedure))>0;end$$;
\ir ../docs/proposals/ev-profit-observation.sql
do $$begin assert (select count(*) from scanner.bot_ev_decisions)=2,'reinstall preserves evidence';end$$;
