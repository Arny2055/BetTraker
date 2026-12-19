CREATE OR REPLACE FUNCTION scanner.tick()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare backlog int;
begin
perform scanner.fill_prices();
-- One shared pass per active UTC match date, preserving in-flight leases.
if (select count(*) from scanner.log where ts>now()-interval '24 hours') < 5200 then
 with active_days as (
 select distinct (g.kick at time zone 'UTC')::date as dt
 from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active
 where g.kick between now()-interval '4 hours' and now()+interval '1 minute'
 and g.status in ('NS','1H','HT','2H','ET','BT','P','LIVE','INT','SUSP')
 )
 update scanner.tasks t set due=least(t.due,now())
 from active_days a where t.path='fixtures?date='||a.dt
 and (t.tries=0 or (t.err is not null and t.tries=1 and t.due<=now()+interval '8 minutes'))
 and not exists(select from scanner.log z where z.path=t.path and z.ts>=date_trunc('minute',now()));
end if;
select count(*) into backlog from scanner.ready_prices;
if backlog>0 or exists(select from scanner.tasks where due<=now()) or not exists(select from scanner.tasks where path='fixtures?date='||((now() at time zone 'America/Mexico_City')::date+1)) then
for i in 1..least(3,1+backlog/24) loop perform scanner.run(); end loop;
end if;
end$function$
;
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
on conflict(id) do update set kick=excluded.kick,status=excluded.status,h=excluded.h,a=excluded.a,home=excluded.home,away=excluded.away,hg=excluded.hg,ag=excluded.ag
where task not like 'fixtures?date=%' or (sc_games.kick,sc_games.status,sc_games.h,sc_games.a,sc_games.home,sc_games.away,sc_games.hg,sc_games.ag) is distinct from (excluded.kick,excluded.status,excluded.h,excluded.a,excluded.home,excluded.away,excluded.hg,excluded.ag);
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
