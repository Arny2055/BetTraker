alter table scanner.odds_checks add column book_prices jsonb;
create index odds_seen_book on scanner.odds_checks(fid,kickoff,finished) where book_prices is not null;
create table scanner.book_catalog(book text primary key);
revoke all on scanner.book_catalog from public,anon,authenticated;
create function public.sc_bookmakers() returns jsonb language sql stable security definer set search_path='' as $$
select coalesce(jsonb_agg(book order by lower(book)),'[]'::jsonb) from scanner.book_catalog where scanner.verified_account() is not null
$$;
revoke all on function public.sc_bookmakers() from public,anon;
grant execute on function public.sc_bookmakers() to authenticated;
create function scanner.book_price(books jsonb,best jsonb,house text,pick text) returns numeric language sql immutable set search_path='' as $$
 select case when books is not null then (books->house->>pick)::numeric
 else (select max(q.price) from jsonb_to_recordset(best) q(book text,market text,price numeric) where q.book=house and q.market=pick and q.price>1) end
$$;
revoke all on function scanner.book_price(jsonb,jsonb,text,text) from public,anon,authenticated;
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
CREATE OR REPLACE FUNCTION public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then raise exception 'Bot no disponible';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=nullif(house,'');
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), chosen as (
select distinct on (fid,market) * from candidates
where prob*100 between b.pmin and b.pmax and price between b.omin and b.omax and ev between b.emin and b.emax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
close.price close_price,100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null
left join lateral (select scanner.book_price(c.book_prices,c.quotes,r.book,r.market) price) close on close.price>1
)
select jsonb_build_object(
'house',house,'archive_start',case when house is null then (select min(observed) from scanner.market_history) else (select min(finished) from scanner.odds_checks where book_prices ? house) end,
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
'rows',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object('movement',(select jsonb_agg(jsonb_build_object('mins',s.minutes_before,'price',v.price,'at',s.finished) order by s.finished)
from scanner.odds_checks s cross join lateral (select scanner.book_price(s.book_prices,s.quotes,p.book,p.market) price) v
where s.fid=p.fid and s.kickoff=p.kick and s.finished<p.kick and s.error is null and v.price>1)) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
return output;
end$function$
;
revoke all on function public.sc_backtest_prices(uuid,date,date,text,integer) from public,anon;
grant execute on function public.sc_backtest_prices(uuid,date,date,text,integer) to authenticated;
create or replace function public.sc_backtest(target uuid,first_day date,last_day date,page_no integer default 0) returns jsonb language sql stable security definer set search_path='' as $$
select public.sc_backtest_prices(target,first_day,last_day,null,page_no)
$$;
notify pgrst,'reload schema';