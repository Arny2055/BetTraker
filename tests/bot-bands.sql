\set ON_ERROR_STOP on
create schema scanner;
create role anon;
create role authenticated;
create table sc_bots(id uuid primary key,owner uuid,deleted_at timestamptz,model text,bookmaker text,telegram_muted boolean, stake numeric);
create table sc_picks(bot uuid,fid int,market text,entry_kick timestamptz,rules jsonb,created timestamptz default now(),eval_state text default 'eligible',profit numeric,price numeric,prob numeric,ev numeric,seen timestamptz,book text);
create table sc_games(id int,kick timestamptz,hg int,ag int,status text);
create table scanner.bt_results(fid int,kick timestamptz,hg int,ag int,known_at timestamptz);
create table scanner.bot_ev_filter(bot uuid,enabled boolean,revision bigint);
create table scanner.alerts(bot uuid,fid int,market text,kick timestamptz,model text,price numeric,prob numeric,ev numeric,seen timestamptz,book text,state text default 'queued');
create function scanner.verified_account() returns uuid language sql as $$select current_setting('test.uid')::uuid$$;
create function scanner.has_access(uuid,text) returns boolean language sql as $$select current_setting('test.allowed')::boolean$$;
create function scanner.ev_rules_signature(jsonb) returns text language sql as $$select $1->>'model'$$;
create function scanner.ev_range_silent(sc_bots,text,numeric) returns boolean language sql as $$select exists(select from scanner.bot_ev_filter where bot=$1.id and enabled) and $3<0$$;
create function scanner.ev_gate_observed(sc_bots,scanner.alerts) returns boolean language sql as $$select scanner.ev_range_silent($1,$2.model,$2.ev)$$;
create function scanner.copilot_block_prematch() returns void language sql as $$select null::void$$;
create function sc_telegram(text,text,bigint,bigint,integer) returns void language plpgsql as $$
begin
 update scanner.alerts a set state='expired' from public.sc_bots b where a.state='queued' and b.id=a.bot and scanner.ev_gate_observed(b,a);
 perform scanner.copilot_block_prematch();
end $$;
create function sc_backtest_prices(uuid,date,date,text,integer) returns jsonb language sql as $$
select jsonb_build_object('model','test','house',null,'total',32,'series',jsonb_agg(jsonb_build_array(i,1,'O',1,.60,200,100,300,'demo',jsonb_build_array(1.75,5)))) from generate_series(1,32)i$$;
\ir ../docs/proposals/bot-bands.sql
\ir ../docs/proposals/bot-bands-refresh.sql
set test.uid='00000000-0000-0000-0000-000000000001';
set test.allowed='true';
do $$
declare id1 uuid:=scanner.verified_account(); bits int; bad int; f int; d text; r jsonb; want boolean; n int;
begin
 insert into sc_bots values(id1,id1,null,'test',null,false,1);
 assert scanner.band_key('prob',.60,1.75)=5 and scanner.band_key('odds',.60,1.75)=2;
 assert scanner.band_key('prob',null,1.7) is null;
 assert scanner.band_seed('[[1,1,"O",1,0.6,200,100,300],[2,1,"O",1,0.6,200,100,301]]','prob',to_timestamp(300))='[]';
 begin perform sc_bot_bands(gen_random_uuid()); raise exception 'cross account'; exception when insufficient_privilege then null; end;
 foreach d in array array['prob','odds'] loop
  r:=sc_bot_bands(id1,d,'seed',true,30,5,0,current_date-10,current_date-1,'','test');
  assert (r->'config'->d->'ranges'->0->>'n')::int=32;
  begin perform sc_bot_bands(id1,d,'save',false,30,5,0,null,null,null,'test');raise exception 'revision';exception when raise_exception then if sqlerrm='revision' then raise; end if;end;
 end loop;
 insert into scanner.bot_ev_filter values(id1,false,1);
 for bits in 0..7 loop
  update scanner.bot_ev_filter set enabled=(bits&1)>0;
  update scanner.band_config set enabled=(bits & case dim when 'prob' then 2 else 4 end)>0;
  for bad in 0..7 loop
   f:=100+bits*10+bad;
   insert into sc_picks(bot,fid,market,entry_kick,rules,price,prob,ev)
    values(id1,f,'O',now()+interval '2 hours','{"model":"test"}',case when (bad&4)>0 then 3 else 1.75 end,
    case when (bad&2)>0 then .30 else .60 end,case when (bad&1)>0 then -1 else 1 end);
   insert into scanner.alerts(bot,fid,market,kick,model,price,prob,ev)
    select bot,fid,market,entry_kick,'test',price,prob,ev from sc_picks where fid=f;
   perform sc_telegram(null,null,null,null,null);
   select state='queued' into want from scanner.alerts where fid=f;
   assert want=((bits&bad)=0),format('mask %s bad %s',bits,bad);
   update scanner.alerts set state='done' where state='queued';
  end loop;
 end loop;
 assert (select count(*) from sc_picks)=64;
 update sc_bots set telegram_muted=true;
 insert into sc_picks(bot,fid,market,entry_kick,rules,price,prob,ev) values(id1,201,'Y',now()+interval '1 hour','{"model":"test"}',1.75,.60,5);
 assert (select muted and passed=1 from scanner.band_log where fid=201);
 r:=sc_bot_bands(id1);
 assert jsonb_array_length(r->'stats')>0;
 assert (select count(*) from scanner.band_log where mask=1)=8;
 -- Synthetic confirmations on opposite sides of the historical cutoff.
 update scanner.band_config set cutoff=now()-interval '2 days';
 for f in 301..302 loop
  insert into sc_picks(bot,fid,market,entry_kick,rules,price,prob,ev,created)
  values(id1,f,'O',now()-case when f=301 then interval '3 days' else interval '1 day' end,
  '{"model":"test"}',1.75,.60,1,now()-interval '4 days');
  insert into sc_games select fid,entry_kick,0,0,'FT' from sc_picks where fid=f;
  update sc_picks set profit=-1 where fid=f;
 end loop;
 assert (select passed=7 and muted from scanner.band_log where fid=302);
 assert (sc_bot_bands(id1)#>>'{config,odds,ranges,0,n}')::int=32;
 insert into scanner.bt_results select id,kick,hg,ag,kick+interval '2 hours' from sc_games;
 r:=sc_bot_bands(id1);
 assert (r#>>'{config,odds,ranges,0,n}')::int=33;
 assert (r#>>'{config,prob,ranges,0,profit}')::numeric=31;
 assert exists(select from jsonb_array_elements(r->'stats') v where v->>'market'='O' and v->>'mask'='7'
 and v->>'subset'='7' and v->>'muted_pass'='2' and v->>'profit'='-2');
 r:=sc_bot_bands(id1,'prob','clear',null,30,5,1,null,null,null,'test');
 assert (r#>>'{config,prob,ranges,0,ok}')::boolean=false;
 assert (r#>>'{config,odds,ranges,0,ok}')::boolean;
 r:=sc_bot_bands(id1,'odds','save',false,30,5,1,null,null,null,'test');
 assert not (r#>>'{config,odds,enabled}')::boolean and (r#>>'{config,prob,enabled}')::boolean;
 perform set_config('test.allowed','false',true);
 begin perform sc_bot_bands(id1);raise exception 'revocation';exception when insufficient_privilege then null;end;
end $$;
-- Regression: an initially eligible range can become unprofitable while queued.
-- Newly eligible future picks pass; rejected historical picks remain rejected.
set test.allowed='true';
do $$
declare id2 uuid:=gen_random_uuid(); own uuid:=scanner.verified_account(); f int;
begin
 insert into sc_bots values(id2,own,null,'test',null,false,1);
 insert into scanner.band_config(bot,dim,enabled,sample,floor_profit,sig,cutoff,seed)
 values(id2,'prob',true,30,5,'test',now()-interval '2 days','[{"m":"O","k":5,"n":30,"net":5},{"m":"O","k":7,"n":29,"net":5}]'),
 (id2,'odds',true,30,5,'test',now()-interval '2 days','[{"m":"O","k":2,"n":30,"net":5},{"m":"O","k":4,"n":29,"net":5}]');
 for f in 401..402 loop
  insert into sc_picks(bot,fid,market,entry_kick,rules,price,prob,ev)
  values(id2,f,'O',now()+interval '2 hours','{"model":"test"}',case when f=401 then 1.75 else 2.5 end,
   case when f=401 then .60 else .70 end,5);
  insert into scanner.alerts(bot,fid,market,kick,model,price,prob,ev)
  select bot,fid,market,entry_kick,'test',price,prob,ev from sc_picks where fid=f;
 end loop;
 assert (select passed=6 from scanner.band_log where fid=401);
 assert (select passed=0 from scanner.band_log where fid=402);
 assert not (select scanner.band_block(b,a) from sc_bots b join scanner.alerts a on a.bot=b.id where a.fid=401);
 for f in 403..404 loop
  insert into sc_picks(bot,fid,market,entry_kick,rules,price,prob,ev,created,profit)
  values(id2,f,'O',now()-interval '1 day','{"model":"test"}',case when f=403 then 1.75 else 2.5 end,
   case when f=403 then .60 else .70 end,5,now()-interval '2 days',case when f=403 then -1 else 1.5 end);
  insert into sc_games select fid,entry_kick,0,0,'FT' from sc_picks where fid=f;
 end loop;
 -- Still eligible before official confirmation.
 assert not (select scanner.band_block(b,a) from sc_bots b join scanner.alerts a on a.bot=b.id where a.fid=401);
 insert into scanner.bt_results select id,kick,hg,ag,kick+interval '2 hours' from sc_games where id in (403,404);
 -- Initial decision remains frozen. The dispatcher blocks both pending old decisions.
 assert (select passed=6 from scanner.band_log where fid=401);
 assert (select scanner.band_block(b,a) from sc_bots b join scanner.alerts a on a.bot=b.id where a.fid=401);
 assert (select scanner.band_block(b,a) from sc_bots b join scanner.alerts a on a.bot=b.id where a.fid=402);
 perform sc_telegram(null,null,null,null,null);
 assert (select count(*)=2 from scanner.alerts where fid in (401,402) and state='expired');
 for f in 405..406 loop
  insert into sc_picks(bot,fid,market,entry_kick,rules,price,prob,ev)
  values(id2,f,'O',now()+interval '3 hours','{"model":"test"}',case when f=405 then 1.75 else 2.5 end,
   case when f=405 then .60 else .70 end,5);
  insert into scanner.alerts(bot,fid,market,kick,model,price,prob,ev)
  select bot,fid,market,entry_kick,'test',price,prob,ev from sc_picks where fid=f;
 end loop;
 assert (select passed=0 from scanner.band_log where fid=405);
 assert (select passed=6 from scanner.band_log where fid=406);
 perform sc_telegram(null,null,null,null,null);
 assert (select state='expired' from scanner.alerts where fid=405);
 assert (select state='queued' from scanner.alerts where fid=406);
 assert (select count(*)=6 from sc_picks where bot=id2);
end $$;
\ir ../docs/proposals/bot-bands-ev-parity.sql
do $$
declare
 id3 uuid := gen_random_uuid();
 id4 uuid := gen_random_uuid();
 own uuid := scanner.verified_account();
 r jsonb;
 f int;
begin
 -- 1. Unconfigured bot immediately reports live settled ranges (exact parity with bot_ev_filter_status),
 --    aggregated across markets without per-market splitting or 0-signal placeholder rows.
 insert into sc_bots values(id3, own, null, 'test', null, false, 1);
 for f in 501..532 loop
  insert into sc_picks(bot, fid, market, entry_kick, rules, price, prob, ev, created, profit)
  values(id3, f, case when f % 2 = 0 then 'O' else 'Y' end, now() - interval '1 day',
         '{"model":"test"}', 1.75, .60, 5, now() - interval '2 days', 0.25);
  insert into sc_games values(f, now() - interval '1 day', 2, 1, 'FT');
  insert into scanner.bt_results values(f, now() - interval '1 day', 2, 1, now() - interval '20 hours');
 end loop;
 r := sc_bot_bands(id3);
 assert (r#>>'{config,prob,enabled}')::boolean = false;
 assert (r#>>'{config,prob,revision}')::int = 0;
 assert jsonb_array_length(r#>'{config,prob,ranges}') = 1;
 assert (r#>>'{config,prob,ranges,0,m}') = '*';
 assert (r#>>'{config,prob,ranges,0,n}')::int = 32;
 assert (r#>>'{config,prob,ranges,0,ok}')::boolean = true;
 assert (r#>>'{config,odds,ranges,0,n}')::int = 32;
 assert (r#>>'{config,odds,ranges,0,ok}')::boolean = true;

 -- 2. Seeding stores seed_first_day, seed_last_day, seed_valid and preserves queued profitable alerts across revision updates.
 insert into sc_bots values(id4, own, null, 'test', null, true, 1);
 r := sc_bot_bands(id4, 'prob', 'seed', true, 30, 5, 0, current_date - 15, current_date - 1, '', 'test');
 assert (r#>>'{config,prob,seed_valid}')::boolean = true;
 assert (r#>>'{config,prob,seed_first_day}')::date = current_date - 15;
 assert (r#>>'{config,prob,seed_last_day}')::date = current_date - 1;
 assert (r#>>'{config,prob,ranges,0,n}')::int = 32;

 -- Queue a pick while bot is muted, then unmute and update limits (revision increments):
 -- profitable queued alert must NOT be falsely expired (parity with ev_range_silent).
 insert into sc_picks(bot, fid, market, entry_kick, rules, price, prob, ev)
 values(id4, 601, 'O', now() + interval '2 hours', '{"model":"test"}', 1.75, .60, 5);
 insert into scanner.alerts(bot, fid, market, kick, model, price, prob, ev)
 select bot, fid, market, entry_kick, 'test', price, prob, ev from sc_picks where fid = 601;
 update sc_bots set telegram_muted = false where id = id4;
 r := sc_bot_bands(id4, 'prob', 'save', true, 30, 6, 1, null, null, null, 'test');
 assert (r#>>'{config,prob,revision}')::int = 2;
 perform sc_telegram(null, null, null, null, null);
 assert (select state = 'queued' from scanner.alerts where fid = 601), 'Profitable queued alert must survive revision update & unmute';

 -- Raising profit_min above bucket profit (32 < 40) immediately expires the queued alert.
 r := sc_bot_bands(id4, 'prob', 'save', true, 30, 40, 2, null, null, null, 'test');
 assert (select state = 'expired' from scanner.alerts where fid = 601), 'Unprofitable queued alert must expire on threshold increase';

 -- Clearing seed clears date metadata and seed_valid.
 r := sc_bot_bands(id4, 'prob', 'clear', null, null, null, 3, null, null, null, 'test');
 assert (r#>>'{config,prob,seed_valid}')::boolean = false;
 assert (r#>>'{config,prob,seed_first_day}') is null;
 assert jsonb_array_length(r#>'{config,prob,ranges}') = 0;
end $$;
\ir ../docs/proposals/bot-bands-ev-parity-rollback.sql
\ir ../docs/proposals/bot-bands-refresh-rollback.sql
do $$
begin
 assert strpos(pg_get_functiondef('scanner.band_block(public.sc_bots,scanner.alerts)'::regprocedure),'recheck profitability before dispatch')=0;
end $$;
\ir ../docs/proposals/bot-bands-rollback.sql
select sc_telegram(null,null,null,null,null);
