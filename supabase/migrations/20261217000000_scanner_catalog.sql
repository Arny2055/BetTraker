create schema scanner;
revoke all on schema scanner from public,anon,authenticated;
select vault.create_secret(encode(extensions.gen_random_bytes(32),'hex'),'scanner_token');
create table public.sc_leagues(id int primary key, name text,country text, season int,rank int,loaded timestamptz,total int, active boolean default true);
create table public.sc_games(id int primary key,lid int references public.sc_leagues,season int,kick timestamptz,status text,h int,a int,home text,away text,hg int,ag int);
create index sc_time on public.sc_games(kick);
create index sc_lid on public.sc_games(lid,season);
create table public.sc_prices(fid int references public.sc_games,market text,price numeric,book text,seen timestamptz,primary key(fid,market));
create table scanner.tasks(path text primary key,due timestamptz default now(),err text,tries int default 0);
create table scanner.log(id bigint generated always as identity,path text,ts timestamptz default now(),info text);
create index on scanner.log(ts);
insert into scanner.tasks(path) values('leagues?current=true');
do $$declare t text;begin foreach t in array array['sc_games','sc_prices','sc_leagues'] loop
execute format('alter table public.%I enable row level security',t);
execute format('revoke all on public.%I from public,anon,authenticated',t);
execute format('grant select on public.%I to authenticated',t);
execute format('create policy members on public.%I for select to authenticated using (true)',t);
end loop;end$$;
create function public.sc_sync(token text, task text default null, data jsonb default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare p text; d date:=(now() at time zone 'America/Mexico_City')::date; n int; l int;
begin
if token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') or token is null then raise exception 'Denied'; end if;
perform pg_advisory_xact_lock(712091);
if task is null then
if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=2500 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=60 then return null; end if;
if exists(select from public.sc_leagues where loaded is not null and active) then
insert into scanner.tasks(path) select 'odds?date='||(d+i)||'&page=1' from generate_series(0,2)i on conflict do nothing;
insert into scanner.tasks(path) select 'fixtures?date='||(d+i) from generate_series(-1,1)i on conflict do nothing;
end if;
delete from scanner.tasks where path like '%?date=%' and split_part(split_part(path,'=',2),'&',1)::date<d-1;
select path into p from scanner.tasks where due<=now() order by due,path limit 1;
if p is null then return null; end if;
update scanner.tasks set due=now()+interval '4 minutes',tries=tries+1 where path=p;
insert into scanner.log(path) values(p);
return to_jsonb(p);
end if;
update scanner.log set info=coalesce(data->>'error','ok') where id=(select max(id) from scanner.log where path=task);
if data?'error' then
update scanner.tasks set err=data->>'error',due=now()+interval '10 minutes' where path=task;
return null;end if;
if task like 'leagues%' then
if jsonb_array_length(data->'rows')<>100 then raise exception 'Incomplete league catalog';end if;
update public.sc_leagues set active=false;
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
else
insert into public.sc_prices select r.*,now() from jsonb_to_recordset(data->'rows') r(fid int,market text,price numeric,book text) join public.sc_games g on g.id=r.fid where g.kick>now()
on conflict(fid,market) do update set price=excluded.price,book=excluded.book,seen=now();
if data->>'next' is not null then insert into scanner.tasks(path) values(data->>'next') on conflict do nothing;end if;
if task not like '%&page=1' then delete from scanner.tasks where path=task;end if;
end if;
update scanner.tasks set err=null,tries=0,due=now()+case when task like 'leagues%' then interval '1 day' when task like 'fixtures?league%' then interval '3 days' when task like 'fixtures?date=%' then interval '10 minutes' else interval '4 hours' end where path=task;
return null;
end$$;
revoke all on function public.sc_sync from public,anon,authenticated;
grant execute on function public.sc_sync to service_role;
create function scanner.run() returns bigint language sql security definer set search_path='' as $$
select net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-sync',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:='{}',timeout_milliseconds:=90000)$$;
revoke all on function scanner.run from public,anon,authenticated;