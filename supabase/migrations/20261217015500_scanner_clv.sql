select pg_advisory_xact_lock(712091);
select pg_advisory_xact_lock(712092);
alter table public.sc_picks add column close_price numeric check(close_price>1),
add column close_book text,add column close_at timestamptz,add column close_kick timestamptz,
add column clv_pct numeric generated always as (round((price/close_price-1)*100,6)) stored;
create index sc_pick_fixture on public.sc_picks(fid,market);
drop view scanner.ready_prices;
alter table scanner.odds_checks drop constraint odds_checks_hours_before_check;
alter table scanner.odds_checks rename column hours_before to minutes_before;
update scanner.odds_checks set minutes_before=minutes_before*60 where minutes_before>0;
alter table scanner.odds_checks add constraint valid_minutes check(minutes_before in (2880,1440,720,360,180,60,5));
create or replace function scanner.fill_prices() returns void language plpgsql security definer set search_path='' as $$
begin
perform pg_advisory_xact_lock(712091);
insert into scanner.odds_checks(fid,kickoff,minutes_before,target)
select g.id,g.kick,t.mins,g.kick-make_interval(mins=>t.mins)
from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
cross join (values(2880),(1440),(720),(360),(180),(60),(5)) t(mins)
where g.status='NS' and g.kick>now() and g.kick<=now()+interval '7 days'
and g.kick>now()+make_interval(mins=>case t.mins when 2880 then 1440 when 1440 then 720 when 720 then 360 when 360 then 180 when 180 then 60 when 60 then 5 else 0 end)
on conflict do nothing;
end$$;
create view scanner.ready_prices as
select c.* from scanner.odds_checks c
join public.sc_games g on g.id=c.fid and g.kick=c.kickoff
join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
where c.finished is null and c.target<=now() and coalesce(c.retry_at,c.target)<=now()
and g.status='NS' and c.kickoff>now()+make_interval(mins=>case c.minutes_before when 2880 then 1440 when 1440 then 720 when 720 then 360 when 360 then 180 when 180 then 60 when 60 then 5 else 0 end)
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
if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=2500 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=60 then return null; end if;
if exists(select from public.sc_leagues where loaded is not null and active) then
insert into scanner.tasks(path) select 'fixtures?date='||(d+i) from generate_series(-1,1)i on conflict do nothing;
end if;
delete from scanner.tasks where path like '%?date=%' and split_part(split_part(path,'=',2),'&',1)::date<d-1;
select * into slot from scanner.ready_prices order by (minutes_before=5) desc,kickoff,target,fid limit 1;
if found then
update scanner.odds_checks set requested=now(),retry_at=now()+interval '2 minutes',attempts=attempts+1
where fid=slot.fid and kickoff=slot.kickoff and minutes_before=slot.minutes_before;
p:='odds?fixture='||slot.fid;
insert into scanner.log(path) values(p);
return to_jsonb(p);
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
if slot.minutes_before=5 then
if now()>=slot.kickoff or slot.requested<slot.target or not exists(select from public.sc_games where id=slot.fid and kick=slot.kickoff and status='NS') then
update scanner.odds_checks set finished=now(),error='Outside closing window' where fid=slot.fid and kickoff=slot.kickoff and minutes_before=5;
return null;
end if;
update public.sc_picks pick set close_price=r.price,close_book=r.book,close_at=now(),close_kick=slot.kickoff
from jsonb_to_recordset(data->'rows') r(fid int,market text,price numeric,book text)
where pick.fid=slot.fid and r.fid=pick.fid and r.market=pick.market and r.price>1
and pick.created<slot.requested and pick.seen<slot.requested and pick.profit is null
and pick.close_kick is distinct from slot.kickoff;
end if;
update scanner.odds_checks set finished=now(),error=null,quotes=data->'rows'
where fid=slot.fid and kickoff=slot.kickoff and minutes_before=slot.minutes_before;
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
insert into scanner.tasks(path) select 'fixtures?league='||id||'&season='||season from public.sc_leagues where active order by rank on conflict do nothing;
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
update scanner.tasks set err=null,tries=0,due=now()+case when task like 'leagues%' then interval '1 day' when task like 'fixtures?league%' then interval '3 days' else interval '10 minutes' end where path=task;
return null;
end$function$
;

select scanner.fill_prices();
notify pgrst,'reload schema';