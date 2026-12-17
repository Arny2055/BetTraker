set local lock_timeout='4s';
select pg_advisory_xact_lock(712091);
alter table scanner.odds_checks drop constraint valid_minutes, add constraint valid_minutes check(minutes_before in (2880,2700,2520,2340,2160,1980,1800,1620,1440,1260,1080,900,720,540,360,180,60,5));
create index if not exists odds_open_targets_idx on scanner.odds_checks(target, fid) where finished is null;
create or replace function scanner.next_odds_minutes(m int) returns int language sql immutable strict set search_path='' as $$select case when m=2880 then 2520 when m=2700 then 2520 when m=2520 then 2160 when m=2340 then 2160 when m=2160 then 1800 when m=1980 then 1800 when m=1800 then 1440 when m=1620 then 1440 when m=1440 then 1080 when m=1260 then 1080 when m=1080 then 720 when m=900 then 720 when m=720 then 360 when m=540 then 360 when m=360 then 180 when m=180 then 60 when m=60 then 5 when m=5 then 0 else 0 end$$;
revoke all on function scanner.next_odds_minutes(int) from public,anon,authenticated;
CREATE OR REPLACE FUNCTION scanner.fill_prices()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
perform pg_advisory_xact_lock(712091);
insert into scanner.odds_checks(fid,kickoff,minutes_before,target)
select g.id,g.kick,t.mins,g.kick-make_interval(mins=>t.mins)
from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
cross join (values(2880),(2520),(2160),(1800),(1440),(1080),(720),(360),(180),(60),(5)) t(mins)
where g.status='NS' and g.kick>now() and g.kick<=now()+interval '7 days'
and g.kick>now()+make_interval(mins=>scanner.next_odds_minutes(t.mins))
on conflict do nothing;
insert into scanner.odds_checks(fid,kickoff,minutes_before,target)
select c.fid,c.kickoff,c.minutes_before-180,c.finished+interval '3 hours'
from scanner.odds_checks c join public.sc_games g on g.id=c.fid and g.kick=c.kickoff
join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
where c.minutes_before in (2880,2520,2160,1800,1440,1080,720)
and c.finished is not null and c.quotes='[]'::jsonb and c.error is null and g.status='NS'
and c.kickoff>greatest(now(),c.finished+interval '3 hours')+make_interval(mins=>c.minutes_before-360)
on conflict do nothing;
end$function$
;
create or replace view scanner.ready_prices as
with usage_count as materialized (select count(*) used from scanner.log where ts>now()-interval '24 hours')
select c.fid,c.kickoff,c.minutes_before,c.target,c.retry_at,c.requested,c.finished,c.attempts,c.error,c.quotes
from scanner.odds_checks c join public.sc_games g on g.id=c.fid and g.kick=c.kickoff
join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
cross join usage_count u
where c.finished is null and c.target<=now() and coalesce(c.retry_at,c.target)<=now()
and g.status='NS' and c.kickoff>now()+make_interval(mins=>scanner.next_odds_minutes(c.minutes_before))
and u.used < case when c.minutes_before in (2700,2340,1980,1620,1260,900,540) then 4200 when c.minutes_before in (2520,2160,1800,1080) then 4800 else 5500 end
and not exists(select from scanner.odds_checks a where a.fid=c.fid and a.finished is null and a.requested>now()-interval '90 seconds');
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
if found then
update scanner.odds_checks set requested=now(),retry_at=now()+interval '2 minutes',attempts=attempts+1
where fid=slot.fid and kickoff=slot.kickoff and minutes_before=slot.minutes_before;
p:='odds?fixture='||slot.fid;
insert into scanner.log(path) values(p);
return to_jsonb(p);
end if;
if extract(isodow from d) not in (2,4) then
update scanner.tasks set due=scanner.next_season_refresh(now()),tries=0 where path like 'fixtures?league=%' and due<=now();
end if;
select path into p from scanner.tasks where due<=now() order by due,path limit 1;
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
and pick.created<slot.requested and pick.seen<slot.requested and pick.profit is null
and pick.close_kick is distinct from slot.kickoff;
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
insert into public.sc_games select r.* from jsonb_to_recordset(data->'rows') r(id int,lid int,season int,kick timestamptz,status text,h int,a int,home text,away text,hg int,ag int)
join public.sc_leagues b on b.id=r.lid and b.season=r.season and active
on conflict(id) do update set kick=excluded.kick,status=excluded.status,h=excluded.h,a=excluded.a,home=excluded.home,away=excluded.away,hg=excluded.hg,ag=excluded.ag;
get diagnostics n=row_count;
if task like 'fixtures?league%' then
if n=0 then raise exception 'Empty season';end if;
l=split_part(split_part(task,'=',2),'&',1)::int;
update public.sc_leagues set loaded=now(),total=n where id=l;end if;
end if;
update scanner.tasks set err=null,tries=0,due=case when task like 'leagues%' then now()+interval '1 day' when task like 'fixtures?league%' then scanner.next_season_refresh(now()) else now()+interval '10 minutes' end where path=task;
return null;
end$function$
;
select scanner.fill_prices();