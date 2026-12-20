-- Preserve the source date, quotes, rules and historical settlement. No API calls.
select pg_advisory_xact_lock(712091);
select pg_advisory_xact_lock(712092);
select pg_advisory_xact_lock(712093);
create temporary table reschedule_audit_before on commit drop as
select count(*) n,md5(string_agg(md5(to_jsonb(p)::text),'' order by bot,fid,market)) digest from public.sc_picks p;
alter table public.sc_picks add column entry_kick timestamptz, add column eval_state text not null default 'eligible' check (eval_state in ('eligible','postponed','rescheduled')), add column eval_changed_at timestamptz, add column rescheduled_to timestamptz;
-- Recover the original date exclusively from the exact archived odds capture.
with source as (
 select p.bot,p.fid,p.market,min(c.kickoff) entry_kick
 from public.sc_picks p join scanner.odds_checks c on c.fid=p.fid and c.finished=p.seen and c.error is null
 and scanner.book_price(c.book_prices,c.quotes,p.book,p.market)=p.price
 group by p.bot,p.fid,p.market having count(distinct c.kickoff)=1
)
update public.sc_picks p set entry_kick=s.entry_kick from source s where (p.bot,p.fid,p.market)=(s.bot,s.fid,s.market);
do $$begin
 if exists(select from public.sc_picks where entry_kick is null) then raise exception 'Original kickoff missing or ambiguous; aborting'; end if;
 if exists(select from scanner.alerts a join public.sc_picks p using(bot,fid,market) where p.entry_kick<>a.kick) then raise exception 'Alert capture mismatch; aborting';end if;
end$$;
alter table public.sc_picks alter column entry_kick set not null;
alter table public.sc_picks drop constraint sc_picks_pkey, add constraint sc_picks_pkey primary key(bot,fid,market,entry_kick);
create unique index sc_picks_one_unexcluded on public.sc_picks(bot,fid,market) where eval_state<>'rescheduled';
alter table scanner.alerts drop constraint alerts_bot_fid_market_key, add constraint alerts_bot_fid_market_kick_key unique(bot,fid,market,kick);
create table scanner.fixture_schedule_events (
 id bigint generated always as identity primary key,
 fid integer not null references public.sc_games(id),
 observed_at timestamptz not null default clock_timestamp(),
 old_kick timestamptz not null,new_kick timestamptz not null,old_status text not null,new_status text not null,
 check(old_kick<>new_kick or old_status<>new_status)
);
alter table scanner.fixture_schedule_events enable row level security;
revoke all on scanner.fixture_schedule_events from public,anon,authenticated;
create index fixture_schedule_events_fid on scanner.fixture_schedule_events(fid,observed_at);
create or replace function scanner.pick_eval_state(original timestamptz, current_kick timestamptz, current_status text, prior text)
returns text language sql immutable set search_path='' as $$
 select case when prior='rescheduled' or abs(extract(epoch from current_kick-original))>=86400 then 'rescheduled'
 when current_status in('PST','TBD','SUSP','INT') then 'postponed' else 'eligible' end
$$;
revoke all on function scanner.pick_eval_state(timestamptz,timestamptz,text,text) from public,anon,authenticated;
-- Detect existing changes as of migration time, never fabricate the observation time.
update public.sc_picks p set eval_state=scanner.pick_eval_state(p.entry_kick,g.kick,g.status,p.eval_state),
 eval_changed_at=clock_timestamp(),rescheduled_to=case when p.entry_kick<>g.kick then g.kick end
from public.sc_games g where g.id=p.fid and (p.entry_kick<>g.kick or scanner.pick_eval_state(p.entry_kick,g.kick,g.status,p.eval_state)<>'eligible');
create or replace function scanner.record_fixture_schedule() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 perform pg_advisory_xact_lock(712092);
 insert into scanner.fixture_schedule_events(fid,old_kick,new_kick,old_status,new_status)
 values(new.id,old.kick,new.kick,old.status,new.status);
 update public.sc_picks p set eval_state=scanner.pick_eval_state(p.entry_kick,new.kick,new.status,p.eval_state),
 eval_changed_at=clock_timestamp(),rescheduled_to=case when new.kick<>p.entry_kick then new.kick else p.rescheduled_to end
 where p.fid=new.id and p.eval_state<>'rescheduled' and (p.eval_state is distinct from scanner.pick_eval_state(p.entry_kick,new.kick,new.status,p.eval_state) or (old.kick<>new.kick));
 return new;
end$$;
revoke all on function scanner.record_fixture_schedule() from public,anon,authenticated;
create trigger sc_fixture_schedule_events after update of kick,status on public.sc_games for each row
when(old.kick is distinct from new.kick or ((old.status in('PST','TBD','SUSP','INT') or new.status in('PST','TBD','SUSP','INT')) and old.status is distinct from new.status))
execute function scanner.record_fixture_schedule();
create or replace function scanner.guard_pick_schedule() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='UPDATE' and (new.entry_kick is distinct from old.entry_kick or (old.eval_state='rescheduled' and new.eval_state<>'rescheduled')) then raise exception 'Original schedule and terminal exclusion are immutable';end if;
 return new;
end$$;
revoke all on function scanner.guard_pick_schedule() from public,anon,authenticated;
create trigger guard_pick_schedule before update on public.sc_picks for each row execute function scanner.guard_pick_schedule();

CREATE OR REPLACE FUNCTION scanner.scan()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
perform pg_advisory_xact_lock(712092);
update public.sc_picks p set profit=case when g.status in ('CANC','ABD','AWD','WO') then 0 when (case p.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then price-1 else -1 end
from public.sc_games g where g.id=p.fid and p.eval_state='eligible' and p.profit is null and ((g.status in ('FT','PEN','AET') and hg is not null and ag is not null) or g.status in ('CANC','ABD','AWD','WO'));

with fresh_checks as (
update scanner.odds_checks c set evaluated_at=now()
where c.evaluated_at is null and c.finished<=now() and c.error is null
and c.minutes_before in (2880,1440,720,360,180,60)
and c.target<=now() and c.target>=now()-interval '10 minutes'
and c.requested>=c.target and c.finished>=c.requested
returning c.fid,c.kickoff,c.minutes_before,c.finished
), boards as materialized (
select id,lid,kick,probs,force_probs,maher_probs,maher_home_n,maher_away_n,dixon_probs,dixon_home_n,dixon_away_n,dixon_rho,dixon_trained_at,cmp_probs,cmp_home_n,cmp_away_n,cmp_nu,cmp_trained_at,cmp_source_maher_at,consensus_probs,consensus_weights,consensus_trained_at,hn,an from public.sc_board where kick>now() and kick<=now()+interval '48 hours' and status='NS'
), quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,m.engine,(m.pr->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family,c.frequency_snapshot
from boards g join public.sc_prices p on p.fid=g.id
join lateral (select s.frequency_snapshot from scanner.odds_checks s where s.fid=g.id and s.kickoff=g.kick and s.finished=p.seen and s.error is null and scanner.book_price(s.book_prices,s.quotes,p.book,p.market)=p.price limit 1) c on true
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs),('consensus_v1',g.consensus_probs),('frequency_pure_v1',case when c.frequency_snapshot is not null then '{}'::jsonb end),('frequency_bayes_v1',scanner.frequency_bayes_v1(c.frequency_snapshot))) m(engine,pr)
where p.seen>now()-interval '6 hours' and m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))),
authorized_bots as materialized (
select * from public.sc_bots b where active and deleted_at is null and scanner.bot_access_ok(b)
), selected_houses as materialized (
select distinct bookmaker from authorized_bots where bookmaker is not null
), house_quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,b.bookmaker as book,c.finished as seen,m.engine,(m.pr->>p.market)::numeric prob,
case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end family,c.frequency_snapshot,b.bookmaker as selected_house
from boards g cross join lateral (
 select s.finished,s.book_prices,s.frequency_snapshot from scanner.odds_checks s
 where s.fid=g.id and s.kickoff=g.kick and s.error is null and s.finished>now()-interval '6 hours' and s.finished<=now()
 order by s.finished desc,s.minutes_before asc limit 1
) c
cross join selected_houses b
cross join lateral (select key as market,value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
 where key in ('1','X','2','O','U','Y','N') and value::numeric>1) p
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs),('consensus_v1',g.consensus_probs),('frequency_pure_v1',case when c.frequency_snapshot is not null then '{}'::jsonb end),('frequency_bayes_v1',scanner.frequency_bayes_v1(c.frequency_snapshot))) m(engine,pr)
where m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes as (
select q.*,null::text as selected_house from quotes q
union all
select * from house_quotes
), ranked as(
select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev
from all_quotes window w as(partition by id,family,engine,selected_house))
, history_write as (
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,home_n,away_n,frequency_snapshot)
select r.id,r.lid,r.kick,r.market,r.price,r.book,r.seen,r.prob,r.lo,r.hi,r.cnt,now(),c.minutes_before,
r.kick between now()+interval '5 minutes' and now()+interval '24 hours',r.engine,case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'home_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'away_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end,r.frequency_snapshot
from ranked r join boards src on src.id=r.id left join fresh_checks c on c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
left join lateral (select h.* from scanner.market_history h where h.fid=r.id and h.kick=r.kick and h.market=r.market and h.model=r.engine order by h.observed desc limit 1) prev on true
where r.selected_house is null and r.seen<=now() and (prev.fid is null or c.fid is not null or
(prev.seen,prev.price,prev.book,prev.prob,prev.lo,prev.hi,prev.cnt,prev.frequency_snapshot,prev.in_window)
is distinct from (r.seen,r.price,r.book,r.prob,r.lo,r.hi,r.cnt,r.frequency_snapshot,r.kick between now()+interval '5 minutes' and now()+interval '24 hours'))
on conflict do nothing
), eligible as materialized (
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,to_jsonb(b)-'owner'-array['freq_over_min','freq_over_max','freq_under_min','freq_under_max','freq_yes_min','freq_yes_max','freq_no_min','freq_no_max']::text[] ||jsonb_build_object('home_n',case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'home_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,'away_n',case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'away_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end) || case when r.engine='consensus_v1' then jsonb_build_object('weights',src.consensus_weights,'trained_at',src.consensus_trained_at) when r.engine='cmp_poisson_v1' then jsonb_build_object('nu',src.cmp_nu,'trained_at',src.cmp_trained_at,'source_maher_at',src.cmp_source_maher_at) when r.engine='dixon_coles_poisson_v1' then jsonb_build_object('rho',src.dixon_rho,'trained_at',src.dixon_trained_at) else '{}'::jsonb end || case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules ? r.market then jsonb_build_object('frequency_snapshot',r.frequency_snapshot) else '{}'::jsonb end as rules,b.owner,b.telegram_muted,r.kick,r.engine from ranked r join boards src on src.id=r.id join authorized_bots b on b.bookmaker is not distinct from r.selected_house and b.model=r.engine and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and (r.engine='frequency_pure_v1' or (prob*100 between pmin and pmax and ev between emin and emax)) and price between omin and omax
and scanner.frequency_pass_v2(b.frequency_rules,r.market,r.frequency_snapshot)
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode in ('min','both') and price=lo) or (mode in ('max','both') and price=hi))))
), recorded as (
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules,entry_kick)
select bot,fid,market,price,book,prob,ev,seen,rules,kick from eligible on conflict do nothing returning bot,fid,market,entry_kick
)
insert into scanner.alerts(bot,fid,market,price,book,prob,ev,seen,kick,model)
select e.bot,e.fid,e.market,e.price,e.book,e.prob,e.ev,e.seen,e.kick,e.engine from eligible e
join recorded new_pick on (new_pick.bot,new_pick.fid,new_pick.market,new_pick.entry_kick)=(e.bot,e.fid,e.market,e.kick)
join scanner.telegram_links s on s.account_id=e.owner
where not e.telegram_muted and not exists (
 select from public.sc_picks p where p.bot=e.bot and p.fid=e.fid and p.market=e.market
 and p.entry_kick=e.kick and p.rules->>'telegram_muted'='true'
)
on conflict do nothing;
end$function$;

CREATE OR REPLACE FUNCTION public.sc_sync(token text, task text DEFAULT NULL::text, data jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare p text; d date:=(now() at time zone 'America/Mexico_City')::date; n int; l int; slot scanner.odds_checks%rowtype;
begin
if token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') or token is null then raise exception 'Denied'; end if;
perform pg_advisory_xact_lock(712091);
if task is null then
if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5500 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=60 then return null; end if;
if exists(select from public.sc_leagues where loaded is not null and active) then
insert into scanner.tasks(path) select 'fixtures?date='||(d+i) from generate_series(-1,1)i on conflict do nothing;
end if;
delete from scanner.tasks where path like '%?date=%' and split_part(split_part(path,'=',2),'&',1)::date<d-1;
select * into slot from scanner.ready_prices order by (minutes_before=5) desc,(minutes_before in (2880,1440,720,360,180,60) and target>=now()-interval '10 minutes') desc,kickoff,target,fid limit 1;
if found and (slot.minutes_before=5 or not exists(select from scanner.tasks where due<=now() and path like 'fixtures?date=%')) then
update scanner.odds_checks set requested=now(),retry_at=now()+interval '2 minutes',attempts=attempts+1
where fid=slot.fid and kickoff=slot.kickoff and minutes_before=slot.minutes_before;
p:='odds?fixture='||slot.fid;
insert into scanner.log(path) values(p);
return to_jsonb(p);
end if;
if extract(isodow from d) not in (2,4) then
update scanner.tasks set due=scanner.next_season_refresh(now()),tries=0 where path like 'fixtures?league=%' and due<=now();
end if;
select path into p from scanner.tasks where due<=now() order by (path like 'fixtures?date=%') desc,due,path limit 1;
if p is null then return null; end if;
update scanner.tasks set due=now()+interval '4 minutes',tries=tries+1 where path=p;
insert into scanner.log(path) values(p);
return to_jsonb(p);
end if;
update scanner.log set info=coalesce(data->>'error','ok') where id=(select max(id) from scanner.log where path=task);
if task like 'odds?fixture=%' then
select * into slot from scanner.odds_checks where fid=split_part(task,'=',2)::int and requested is not null and finished is null order by requested desc limit 1;
if not found then return null;end if;
if data?'error' then
update scanner.odds_checks set error=left(data->>'error',160),retry_at=now()+case when slot.minutes_before=5 then interval '1 minute' else interval '3 minutes' end,finished=case when attempts>=3 then now() end
where fid=slot.fid and kickoff=slot.kickoff and minutes_before=slot.minutes_before;
return null;
end if;
if jsonb_typeof(data->'rows') is distinct from 'array' then raise exception 'Invalid prices';end if;
if data?'books' and jsonb_typeof(data->'books')<>'object' then raise exception 'Invalid bookmakers'; end if;
if slot.minutes_before=5 then
if now()>=slot.kickoff or slot.requested<slot.target or not exists(select from public.sc_games where id=slot.fid and kick=slot.kickoff and status='NS') then
update scanner.odds_checks set finished=now(),error='Outside closing window' where fid=slot.fid and kickoff=slot.kickoff and minutes_before=5;
return null;
end if;
update public.sc_picks pick set close_price=scanner.book_price(data->'books',data->'rows',pick.book,pick.market),
close_book=pick.book,close_at=now(),close_kick=slot.kickoff
where pick.fid=slot.fid and scanner.book_price(data->'books',data->'rows',pick.book,pick.market)>1
and pick.created<slot.requested and pick.seen<slot.requested and pick.profit is null and pick.eval_state='eligible'
and pick.close_kick is null;
end if;
update scanner.odds_checks set finished=now(),error=null,quotes=data->'rows',book_prices=data->'books'
where fid=slot.fid and kickoff=slot.kickoff and minutes_before=slot.minutes_before;
insert into scanner.book_catalog(book)
select k from jsonb_object_keys(data->'books') k where k<>'' on conflict do nothing;
insert into public.sc_prices select r.*,now() from jsonb_to_recordset(data->'rows') r(fid int,market text,price numeric,book text)
join public.sc_games g on g.id=r.fid and g.kick=slot.kickoff and g.status='NS'
where r.fid=slot.fid and g.kick>now() and r.price>1
on conflict(fid,market) do update set price=excluded.price,book=excluded.book,seen=excluded.seen;
return null;
end if;
if task like 'odds%' then return null;end if;
if data?'error' then
update scanner.tasks set err=data->>'error',due=now()+interval '10 minutes' where path=task;
return null;end if;
if task like 'leagues%' then
if jsonb_array_length(data->'rows')<>100 then raise exception 'Incomplete league catalog';end if;
update public.sc_leagues set active=false where active;
insert into public.sc_leagues(id,name,country,season,rank,active)
select id,name,country,season,rank,true from jsonb_to_recordset(data->'rows') r(id int,name text,country text,season int,rank int)
on conflict(id) do update set season=excluded.season,rank=excluded.rank,active=true,loaded=case when sc_leagues.season=excluded.season then sc_leagues.loaded end;
delete from scanner.tasks where path like 'fixtures?league=%' and path not in(select 'fixtures?league='||id||'&season='||season from public.sc_leagues where active);
insert into scanner.tasks(path,due) select 'fixtures?league='||id||'&season='||season,scanner.next_season_refresh(now()) from public.sc_leagues where active order by rank on conflict do nothing;
elsif task like 'fixtures%' then
insert into public.sc_games(id,lid,season,kick,status,h,a,home,away,hg,ag,elapsed,added) select r.* from jsonb_to_recordset(data->'rows') r(id int,lid int,season int,kick timestamptz,status text,h int,a int,home text,away text,hg int,ag int,elapsed int,added int)
join public.sc_leagues b on b.id=r.lid and b.season=r.season and active
on conflict(id) do update set kick=excluded.kick,status=excluded.status,h=excluded.h,a=excluded.a,home=excluded.home,away=excluded.away,hg=excluded.hg,ag=excluded.ag,elapsed=excluded.elapsed,added=excluded.added
where task not like 'fixtures?date=%' or (sc_games.kick,sc_games.status,sc_games.h,sc_games.a,sc_games.home,sc_games.away,sc_games.hg,sc_games.ag,sc_games.elapsed,sc_games.added) is distinct from (excluded.kick,excluded.status,excluded.h,excluded.a,excluded.home,excluded.away,excluded.hg,excluded.ag,excluded.elapsed,excluded.added);
get diagnostics n=row_count;
if task like 'fixtures?league%' then
if n=0 then raise exception 'Empty season';end if;
l=split_part(split_part(task,'=',2),'&',1)::int;
update public.sc_leagues set loaded=now(),total=n where id=l;end if;
end if;
update scanner.tasks set err=null,tries=0,due=case when task like 'leagues%' then now()+interval '1 day' when task like 'fixtures?league%' then scanner.next_season_refresh(now()) else now()+interval '10 minutes' end where path=task;
return case when task like 'fixtures%' and current_setting('betags.match_push_wakeup',true)='1' then jsonb_build_object('match_push_ready',true) else null end;
end$function$;

CREATE OR REPLACE FUNCTION scanner.snapshot_yield_decision()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare decision text;
begin
 if tg_op='UPDATE' then
  if old.rules->'yield_decision' is distinct from new.rules->'yield_decision' then raise exception 'La decisión histórica del filtro es inmutable'; end if;
  return new;
 end if;
 if new.rules ? 'yield_decision' then new.rules:=new.rules-'yield_decision'; end if;
 if new.rules->>'auto_mute' is distinct from 'true' then return new; end if;
 if exists(select from public.sc_picks p where p.bot=new.bot and p.fid=new.fid and p.market=new.market and p.eval_state<>'rescheduled') then return new;end if;
 select case when scanner.yield_silent(b,g.lid,b.model) then 'silent' else 'pass' end into decision
 from public.sc_bots b join public.sc_games g on g.id=new.fid
 where b.id=new.bot and b.auto_mute and b.model=new.rules->>'model';
 if decision is not null then new.rules:=jsonb_set(new.rules,'{yield_decision}',to_jsonb(decision));end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION scanner.yield_silent(b sc_bots, l integer, m text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select case when not b.auto_mute then false else
 (select case when count(*)<b.mute_sample then b.mute_wait else sum(p.profit)*100 < b.mute_yield*count(*) end
 from public.sc_picks p join public.sc_games g on g.id=p.fid
 where p.bot=b.id and g.lid=l and p.rules->>'model'=m and p.eval_state='eligible' and p.profit<>0) end
$function$;

CREATE OR REPLACE FUNCTION public.sc_telegram(token text, action text, item bigint, mid bigint, delay integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare payload jsonb;
begin
if token is null or token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
if action='auth' then return 'true'::jsonb;end if;
perform pg_advisory_xact_lock(712093);
if action='claim' then
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and b.auto_mute and scanner.yield_silent(b,g.lid,a.model);

if exists(select from scanner.alerts where state='sending') then return null;end if;
select jsonb_build_object('recipient',s.chat_id::text,'id',a.id,'model',a.model,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active and not b.telegram_muted and scanner.bot_access_ok(b)
join scanner.telegram_links s on s.account_id=b.owner
join public.sc_games g on g.id=a.fid and g.kick=a.kick and g.status='NS'
join public.sc_leagues l on l.id=g.lid and l.active
where a.state='queued' and a.due<=now()
-- Keep recording every pick, but avoid hammering a recipient who has returned 403.
and not exists (
 select 1 from scanner.alerts f join public.sc_bots fb on fb.id=f.bot
 where fb.owner=b.owner and f.state='failed' and f.last_error_code=403
 and f.original_signal->>'recipient'=s.chat_id::text
 and f.due>now()-interval '10 minutes' and f.due>=s.linked_at
 and not exists(select 1 from scanner.alerts ok join public.sc_bots ob on ob.id=ok.bot
 where ob.owner=b.owner and ok.state='sent' and ok.sent_at>f.due and ok.original_signal->>'recipient'=s.chat_id::text)
)
and exists(select 1 from public.sc_picks p where p.bot=a.bot and p.fid=a.fid and p.market=a.market and p.entry_kick=a.kick and p.eval_state='eligible' and
 (a.model='frequency_pure_v1' and p.rules->'frequency_rules' ? a.market and scanner.frequency_pass_v2(p.rules->'frequency_rules',a.market,p.rules->'frequency_snapshot') or (p.rules->>'home_n')::numeric>=4 and (p.rules->>'away_n')::numeric>=4 or
  (p.rules->>'home_n' is null and p.rules->>'away_n' is null and exists(
    select 1 from scanner.odds_checks c where c.fid=a.fid and c.kickoff=a.kick and c.finished=a.seen
    and c.error is null and (c.model_snapshot->>'home_n')::numeric>=4 and (c.model_snapshot->>'away_n')::numeric>=4)))) and a.kick>now() and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
order by a.kick,a.id limit 1;
if payload is not null then
update scanner.alerts set original_signal=payload,state='sending',attempts=attempts+1,due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
end if;
return payload;
elsif action='claim_result' then
 select v.body into payload from scanner.pending_results v order by v.id limit 1;
 if payload is not null then
 update scanner.alerts set result_attempts=result_attempts+1,result_due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
 end if;
 return payload;
elsif action in ('edited','edit_retry','edit_failed') then
 update scanner.alerts set
 result_at=case when action='edited' then now() end,
 result_failed=action='edit_failed' or (action='edit_retry' and result_attempts>=10),
 result_due=now()+make_interval(secs=>greatest(30,delay))
 where id=item and message_id=mid and state='sent' and result_at is null;
elsif action='sent' and mid>0 then
update scanner.alerts set state='sent',message_id=mid,sent_at=now(),last_error_code=null where id=item and state='sending';
elsif action in ('unknown','retry','expired','failed') then
update scanner.alerts set state=case when action='retry' and exists(select from public.sc_bots b where b.id=bot and b.telegram_muted) then 'expired' when action='retry' and attempts<4 then 'queued' when action='retry' then 'failed' else action end,last_error_code=case when action in ('retry','failed') and mid between 100 and 599 then mid::integer else last_error_code end,due=now()+make_interval(secs=>greatest(1,delay)) where id=item and state='sending';
else raise exception 'Bad status';end if;
return null;
end$function$;

CREATE OR REPLACE FUNCTION public.sc_compare_six(target uuid, first_day date, last_day date, house text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account() and scanner.has_access(owner,'comparisons');
if not found then raise exception 'Bot no disponible';end if;
if first_day is null or last_day is null or first_day>last_day then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with models as (select * from unnest(array['geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1']) with ordinality as v(engine,pos) where engine<>'consensus_v1' or scanner.has_access(b.owner,'consensus')), games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.model,h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model in(select engine from models) and h.prob between 0 and 1 and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and exists(select 1 from scanner.odds_checks captured where captured.fid=h.fid and captured.kickoff=h.kick and captured.finished=h.seen and captured.error is null)
and ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
)))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.model,o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), valid as materialized (
select c.*,case c.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end as win
from candidates c join games g on g.id=c.fid
where price between b.omin and b.omax and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
), shared as materialized (
 select v.* from valid v join (
 select fid,market,observed,seen,price,book from valid group by 1,2,3,4,5,6 having count(distinct model)=(select count(*) from models)
 ) s using(fid,market,observed,seen,price,book)
), base as materialized (
 select distinct on (model,fid,market) * from shared order by model,fid,market,observed,seen desc,book,price desc
), signals as (
 select distinct on (model,fid,market) *,case when win then price-1 else -1 end net from shared
 where prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax
 order by model,fid,market,observed,seen desc,book,price desc
), scores as (
 select model,count(*) samples,avg(power(prob-win::int,2)) brier,
 avg(-ln(greatest(1e-15,case when win then prob else 1-prob end))) logloss
 from base group by model
), perf as (
 select model,count(*) picks,count(*) filter(where win) wins,sum(net)*b.stake profit,100*avg(net) yield_pct from signals group by model
)
select jsonb_build_object('matches',(select count(distinct fid) from base),'available',(select count(distinct fid) from valid),
 'stake',b.stake,'unit',b.stake_unit,'rows',jsonb_agg(jsonb_build_object('model',engine,'samples',coalesce(samples,0),'brier',brier,'logloss',logloss,'picks',coalesce(picks,0),'wins',coalesce(wins,0),'profit',profit,'yield_pct',yield_pct) order by pos)) into output
from models m left join scores s on s.model=m.engine left join perf p on p.model=m.engine;
return output;
end $function$;

CREATE OR REPLACE FUNCTION public.sc_compare_frequency(target uuid, first_day date, last_day date, house text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; base_model text;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account() and scanner.has_access(owner,'comparisons') and scanner.has_access(owner,'frequency');
if not found then raise exception 'Bot no disponible o sin permiso para comparar frecuencias';end if;
if b.model='consensus_v1' and not scanner.has_access(b.owner,'consensus') then raise insufficient_privilege;end if;
if first_day is null or last_day is null or first_day>last_day then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
base_model:=case when b.model in ('frequency_pure_v1','frequency_bayes_v1') then 'geo_poisson_v1' else b.model end;
with models as (select * from unnest(array[base_model,'frequency_pure_v1','frequency_bayes_v1','hybrid_frequency_v1']) with ordinality as v(engine,pos)), games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.model,h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model in(base_model,'frequency_pure_v1','frequency_bayes_v1') and (h.model='frequency_pure_v1' or h.prob between 0 and 1) and h.frequency_snapshot->>'version'='2' and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and exists(select 1 from scanner.odds_checks captured where captured.fid=h.fid and captured.kickoff=h.kick and captured.finished=h.seen and captured.error is null)
and (h.model='frequency_pure_v1' or ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.model,o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric,o.frequency_snapshot
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), valid as materialized (
select c.*,case c.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end as win
from candidates c join games g on g.id=c.fid
where price between b.omin and b.omax and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
), shared as materialized (
 select v.* from valid v join (
 select fid,market,observed,seen,price,book from valid group by 1,2,3,4,5,6 having count(distinct model)=3
 ) s using(fid,market,observed,seen,price,book)
), variants as materialized (
 select v.*,v.model as strategy from shared v union all select v.*,'hybrid_frequency_v1' as strategy from shared v where v.model=base_model
), base as materialized (
 select distinct on (strategy,fid,market) * from variants order by strategy,fid,market,observed,seen desc,book,price desc
), signals as (
 select distinct on (strategy,fid,market) *,case when win then price-1 else -1 end net from variants
 where (strategy='frequency_pure_v1' or (prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax))
 and (strategy not in ('frequency_pure_v1','hybrid_frequency_v1') or (b.frequency_rules ? market and scanner.frequency_pass_v2(b.frequency_rules,market,frequency_snapshot)))
 order by strategy,fid,market,observed,seen desc,book,price desc
), scores as (
 select strategy as model,count(*) samples,avg(power(prob-win::int,2)) brier,
 avg(case when prob is not null then -ln(greatest(1e-15,case when win then prob else 1-prob end)) end) logloss
 from base group by strategy
), perf as (
 select strategy as model,count(*) picks,count(*) filter(where win) wins,sum(net)*b.stake profit,100*avg(net) yield_pct from signals group by strategy
)
select jsonb_build_object('matches',(select count(distinct fid) from base),'available',(select count(distinct fid) from valid),
 'base_model',base_model,'has_rules',b.frequency_rules<>'{}'::jsonb,'stake',b.stake,'unit',b.stake_unit,'rows',jsonb_agg(jsonb_build_object('model',engine,'samples',coalesce(samples,0),'brier',brier,'logloss',logloss,'picks',coalesce(picks,0),'wins',coalesce(wins,0),'profit',profit,'yield_pct',yield_pct) order by pos)) into output
from models m left join scores s on s.model=m.engine left join perf p on p.model=m.engine;
return output;
end $function$;

CREATE OR REPLACE FUNCTION public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then raise exception 'Bot no disponible';end if;
can_frequency:=scanner.has_access(b.owner,'frequency');can_consensus:=scanner.has_access(b.owner,'consensus');can_comparisons:=scanner.has_access(b.owner,'comparisons');can_yield:=scanner.has_access(b.owner,'yield_filter');can_leagues:=scanner.has_access(b.owner,'league_profit');
if (b.model='consensus_v1' and not can_consensus) or ((b.model in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules<>'{}'::jsonb) and not can_frequency) then raise exception 'Esta estrategia requiere un permiso activo. Edita el bot o solicita acceso.' using errcode='42501';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and exists(select 1 from scanner.odds_checks captured where captured.fid=h.fid and captured.kickoff=h.kick and captured.finished=h.seen and captured.error is null)
and scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot)
and (h.model='frequency_pure_v1' and h.frequency_snapshot->>'version'='2' or ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric,o.frequency_snapshot
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), chosen as (
select distinct on (fid,market) * from candidates
where (b.model='frequency_pure_v1' or (prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax)) and price between b.omin and b.omax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed,seen desc,book,price desc
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,case when can_frequency then r.frequency_snapshot end as frequency_snapshot,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
close.price close_price,100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null
left join lateral (select scanner.book_price(c.book_prices,c.quotes,r.book,r.market) price) close on close.price>1
)
select jsonb_build_object(
'model',b.model,'frequency_rules',b.frequency_rules,'house',house,'archive_start',case when house is null then (select min(observed) from scanner.market_history where model=b.model) else (select min(h.observed) from scanner.market_history h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end,
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
-- Aggregate across all simulated results, before the page limit.
'premium_report',can_comparisons, 'allow_yield',can_yield, 'allow_league_profit',can_leagues, 'allow_frequency',can_frequency, 'allow_consensus',can_consensus,
'series',coalesce((select jsonb_agg(jsonb_build_array(
 r.fid,g.lid,r.market,r.profit,r.prob,extract(epoch from r.kick),extract(epoch from r.observed),
 case when can_yield then extract(epoch from t.known_at) end,
 case when can_yield then t.source end,
 case when can_comparisons then jsonb_build_array(r.price,r.ev,r.book) end
 ) order by r.kick,r.fid,r.market)
 from results r join games g on r.fid=g.id left join scanner.bt_results t on t.fid=g.id and t.kick=r.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>r.kick),'[]'::jsonb),
'selection_stats',coalesce((
 select jsonb_agg(jsonb_build_object(
 'market',s.market,'total',s.total,'wins',s.wins,'losses',s.total-s.wins,
 'net',s.net,'roi',s.roi,'clv',s.clv,'clv_n',s.clv_n,
 'covered',(select count(distinct cand.fid) from candidates cand where cand.market=s.market)
 ) order by s.position)
 from (
 select m.market,m.position,count(r.fid) total,count(r.fid) filter(where r.profit>0) wins,
 coalesce(sum(r.profit),0)*b.stake net,round(avg(r.profit)*100,4) roi,
 round(avg(r.clv),4) clv,count(r.clv) clv_n
 from (select u.market,min(u.position) position from unnest(b.markets) with ordinality u(market,position) group by u.market) m
 left join results r on r.market=m.market
 group by m.market,m.position
 ) s
),'[]'::jsonb),
'rows',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object('movement',(select jsonb_agg(jsonb_build_object('mins',s.minutes_before,'price',v.price,'at',s.finished) order by s.finished)
from scanner.odds_checks s cross join lateral (select scanner.book_price(s.book_prices,s.quotes,p.book,p.market) price) v
where s.fid=p.fid and s.kickoff=p.kick and s.finished<p.kick and s.error is null and v.price>1)) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
return output;
end$function$;
CREATE OR REPLACE VIEW scanner.pending_results AS  SELECT a.id,
    (a.original_signal || jsonb_build_object('mid', a.message_id, 'hg', g.hg, 'ag', g.ag, 'status', g.status, 'outcome',
        CASE
            WHEN (p.eval_state='rescheduled' OR p.profit = (0)::numeric) THEN 'void'::text
            WHEN (p.profit > (0)::numeric) THEN 'won'::text
            ELSE 'lost'::text
        END)) AS body
   FROM ((((scanner.alerts a
     JOIN public.sc_picks p ON (p.bot=a.bot AND p.fid=a.fid AND p.market=a.market AND p.entry_kick=a.kick))
     JOIN public.sc_games g ON ((g.id = a.fid)))
     JOIN public.sc_bots b ON ((b.id = a.bot)))
     JOIN scanner.telegram_links s ON (((s.account_id = b.owner) AND ((s.chat_id)::text = (a.original_signal ->> 'recipient'::text)))))
  WHERE ((a.state = 'sent'::text) AND (a.message_id > 0) AND (a.result_at IS NULL) AND (NOT a.result_failed) AND (a.result_due <= now()) AND (p.eval_state='rescheduled' OR (p.eval_state='eligible' AND (p.profit IS NOT NULL) AND (((g.status = ANY (ARRAY['FT'::text, 'AET'::text, 'PEN'::text])) AND (g.hg IS NOT NULL) AND (g.ag IS NOT NULL)) OR ((g.status = ANY (ARRAY['CANC'::text, 'ABD'::text, 'AWD'::text, 'WO'::text])) AND (p.profit = (0)::numeric))))));
CREATE OR REPLACE VIEW scanner.telegram_agenda_desired AS WITH base AS (
         SELECT b.owner AS account_id,
            COALESCE(f.chat_id, r.chat_id, s.chat_id) AS chat_id,
            f.chat_id AS forum_chat,
            a.market,
            CASE WHEN p.eval_state='rescheduled' THEN 0::numeric WHEN p.eval_state='eligible' THEN p.profit ELSE NULL END AS profit,
            ((a.kick AT TIME ZONE 'America/Mexico_City'::text))::date AS agenda_day,
            a.kick,
            a.id,
            jsonb_build_object('kick', a.kick, 'home', COALESCE((a.original_signal ->> 'home'::text), g.home), 'away', COALESCE((a.original_signal ->> 'away'::text), g.away), 'bot', COALESCE((a.original_signal ->> 'bot'::text), b.name), 'market', a.market, 'book', a.book, 'price', a.price, 'prob', a.prob, 'ev', a.ev, 'outcome',
                CASE
                    WHEN p.eval_state='rescheduled' THEN 'void'::text
                    WHEN p.eval_state='postponed' THEN 'pending'::text
                    WHEN (p.profit > (0)::numeric) THEN 'won'::text
                    WHEN (p.profit < (0)::numeric) THEN 'lost'::text
                    WHEN (p.profit = (0)::numeric) THEN 'void'::text
                    WHEN (g.status = ANY (ARRAY['1H'::text, 'HT'::text, '2H'::text, 'ET'::text, 'BT'::text, 'P'::text, 'LIVE'::text])) THEN 'live'::text
                    ELSE 'pending'::text
                END, 'score',
                CASE
                    WHEN (p.eval_state='eligible' AND (p.profit IS NOT NULL) AND (p.profit <> (0)::numeric) AND (g.hg IS NOT NULL) AND (g.ag IS NOT NULL)) THEN (((g.hg)::text || '–'::text) || (g.ag)::text)
                    ELSE NULL::text
                END) AS row_body
           FROM ((((((scanner.alerts a
             JOIN public.sc_bots b ON ((b.id = a.bot)))
             JOIN scanner.telegram_links s ON (((s.account_id = b.owner) AND ((a.original_signal ->> 'recipient'::text) = (s.chat_id)::text))))
             LEFT JOIN scanner.telegram_agenda_channels r ON (((r.account_id = b.owner) AND (r.status = 'verified'::text))))
             LEFT JOIN scanner.telegram_agenda_forums f ON (((f.account_id = b.owner) AND (f.status = 'verified'::text))))
             JOIN public.sc_picks p ON (((p.bot = a.bot) AND (p.fid = a.fid) AND (p.market = a.market) AND (p.entry_kick=a.kick))))
             JOIN public.sc_games g ON ((g.id = a.fid)))
          WHERE ((a.state = 'sent'::text) AND (a.message_id IS NOT NULL) AND (a.kick >= (((((now() AT TIME ZONE 'America/Mexico_City'::text))::date - 7))::timestamp without time zone AT TIME ZONE 'America/Mexico_City'::text)) AND (a.kick < (((((now() AT TIME ZONE 'America/Mexico_City'::text))::date + 4))::timestamp without time zone AT TIME ZONE 'America/Mexico_City'::text)) AND (((((p.rules ->> 'home_n'::text))::numeric >= (4)::numeric) AND (((p.rules ->> 'away_n'::text))::numeric >= (4)::numeric)) OR (((p.rules ->> 'home_n'::text) IS NULL) AND ((p.rules ->> 'away_n'::text) IS NULL) AND (EXISTS ( SELECT 1
                   FROM scanner.odds_checks c
                  WHERE ((c.fid = a.fid) AND (c.kickoff = a.kick) AND (c.finished = a.seen) AND (c.error IS NULL) AND (((c.model_snapshot ->> 'home_n'::text))::numeric >= (4)::numeric) AND (((c.model_snapshot ->> 'away_n'::text))::numeric >= (4)::numeric)))))))
        ), routed AS (
         SELECT base.account_id,
            base.chat_id,
            base.agenda_day,
            base.kick,
            base.id,
            base.row_body,
            (0)::bigint AS thread_id
           FROM base
          WHERE (base.forum_chat IS NULL)
        UNION ALL
         SELECT b.account_id,
            b.chat_id,
            b.agenda_day,
            b.kick,
            b.id,
            b.row_body,
            t.thread_id
           FROM (base b
             JOIN scanner.telegram_agenda_topics t ON (((t.account_id = b.account_id) AND (t.state = 'ready'::text) AND (b.forum_chat IS NOT NULL))))
          WHERE ((t.market_key = 'all'::text) OR (t.market_key = b.market) OR ((t.market_key = '1X2'::text) AND (b.market = ANY (ARRAY['1'::text, 'X'::text, '2'::text]))) OR ((t.market_key = 'results'::text) AND (b.profit IS NOT NULL)))
        ), numbered AS (
         SELECT routed.account_id,
            routed.chat_id,
            routed.agenda_day,
            routed.kick,
            routed.id,
            routed.row_body,
            routed.thread_id,
            ((((row_number() OVER (PARTITION BY routed.account_id, routed.chat_id, routed.agenda_day, routed.thread_id ORDER BY routed.kick, routed.id) - 1) / 15) + 1))::integer AS page
           FROM routed
        ), pages AS (
         SELECT numbered.account_id,
            numbered.chat_id,
            numbered.agenda_day,
            numbered.page,
            jsonb_agg(numbered.row_body ORDER BY numbered.kick, numbered.id) AS body,
            numbered.thread_id
           FROM numbered
          GROUP BY numbered.account_id, numbered.chat_id, numbered.agenda_day, numbered.page, numbered.thread_id
        )
 SELECT account_id,
    chat_id,
    agenda_day,
    page,
    body,
    md5((body)::text) AS desired_hash,
    thread_id
   FROM pages
  WHERE ((agenda_day >= ((now() AT TIME ZONE 'America/Mexico_City'::text))::date) OR (EXISTS ( SELECT 1
           FROM scanner.telegram_agendas a
          WHERE ((a.account_id = pages.account_id) AND (a.chat_id = pages.chat_id) AND (a.agenda_day = pages.agenda_day) AND (a.thread_id = pages.thread_id)))));
do $$
declare b record; n bigint; digest text;
begin
 select * into b from pg_temp.reschedule_audit_before;
 select count(*),md5(string_agg(md5((to_jsonb(p)-array['entry_kick','eval_state','eval_changed_at','rescheduled_to'])::text),'' order by bot,fid,market)) into n,digest from public.sc_picks p;
 if (n,digest) is distinct from (b.n,b.digest) then raise exception 'Historical values changed';end if;
 if scanner.pick_eval_state('2026-12-20 12:00+00','2026-12-21 12:00+00','NS','eligible')<>'rescheduled'
 or scanner.pick_eval_state('2026-12-20 12:00+00','2026-12-20 12:30+00','NS','eligible')<>'eligible'
 or scanner.pick_eval_state('2026-12-20 12:00+00','2026-12-20 12:00+00','PST','eligible')<>'postponed'
 or scanner.pick_eval_state('2026-12-20 12:00+00','2026-12-20 13:00+00','NS','postponed')<>'eligible'
 or scanner.pick_eval_state('2026-12-20 12:00+00','2026-12-20 12:00+00','NS','rescheduled')<>'rescheduled' then raise exception 'State transition failed';end if;
 if exists(select from public.sc_picks p join public.sc_games g on g.id=p.fid where p.eval_state<>scanner.pick_eval_state(p.entry_kick,g.kick,g.status,p.eval_state)) then raise exception 'State mismatch';end if;
end$$;
NOTIFY pgrst,'reload schema';
