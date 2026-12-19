set local lock_timeout='4s';
alter table public.sc_games add column elapsed integer,add column added integer;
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
return null;
end$function$
;
create or replace view public.sc_board with (security_invoker=true) as
 WITH league_stats AS MATERIALIZED (
         SELECT sc_form.lid,
            sc_form.season,
            jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) FILTER (WHERE sc_form.side = 'H'::text) AS home_stats,
            jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) FILTER (WHERE sc_form.side = 'A'::text) AS away_stats,
            sum(sc_form.gf * sc_form.n::numeric) FILTER (WHERE sc_form.side = 'H'::text) / NULLIF(sum(sc_form.n) FILTER (WHERE sc_form.side = 'H'::text), 0::numeric) AS mu_home,
            sum(sc_form.gc * sc_form.n::numeric) FILTER (WHERE sc_form.side = 'H'::text) / NULLIF(sum(sc_form.n) FILTER (WHERE sc_form.side = 'H'::text), 0::numeric) AS mu_away
           FROM sc_form
          GROUP BY sc_form.lid, sc_form.season
        )
 SELECT g.id,
    g.lid,
    g.season,
    g.kick,
    g.status,
    g.h,
    g.a,
    g.home,
    g.away,
    g.hg,
    g.ag,
    hh.n AS hn,
    aa.n AS an,
    z.x,
    z.y,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.x, z.y)
            ELSE NULL::jsonb
        END AS probs,
    ( SELECT jsonb_object_agg(sc_prices.market, jsonb_build_array(sc_prices.price, sc_prices.book, sc_prices.seen)) AS jsonb_object_agg
           FROM sc_prices
          WHERE sc_prices.fid = g.id) AS prices,
    z.fx AS force_home,
    z.fy AS force_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.fx, z.fy)
            ELSE NULL::jsonb
        END AS force_probs,
    lg.mu_home,
    lg.mu_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.home_lambda
            ELSE NULL::double precision
        END AS maher_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.away_lambda
            ELSE NULL::double precision
        END AS maher_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN mp.probs
            ELSE NULL::jsonb
        END AS maher_probs,
    mp.home_n AS maher_home_n,
    mp.away_n AS maher_away_n,
    mp.trained_at AS maher_trained_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick THEN dp.home_lambda
            ELSE NULL::double precision
        END AS dixon_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick THEN dp.away_lambda
            ELSE NULL::double precision
        END AS dixon_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN dp.probs
            ELSE NULL::jsonb
        END AS dixon_probs,
    dp.home_n AS dixon_home_n,
    dp.away_n AS dixon_away_n,
    dp.rho AS dixon_rho,
    dp.trained_at AS dixon_trained_at,
    dp.source_maher_at AS dixon_source_maher_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND cp.trained_at < g.kick THEN cp.home_mean
            ELSE NULL::double precision
        END AS cmp_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND cp.trained_at < g.kick THEN cp.away_mean
            ELSE NULL::double precision
        END AS cmp_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND cp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN cp.probs
            ELSE NULL::jsonb
        END AS cmp_probs,
    cp.home_n AS cmp_home_n,
    cp.away_n AS cmp_away_n,
    cp.nu AS cmp_nu,
    cp.trained_at AS cmp_trained_at,
    cp.source_maher_at AS cmp_source_maher_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 AND dp.trained_at < g.kick AND cp.trained_at < g.kick AND mp.trained_at < g.kick AND cw.trained_at < g.kick AND dp.source_maher_at = mp.trained_at THEN sc_consensus_probs(sc_poisson(z.x, z.y), sc_poisson(z.fx, z.fy), mp.probs, dp.probs, cp.probs, cw.weights)
            ELSE NULL::jsonb
        END AS consensus_probs,
    cw.weights AS consensus_weights,
    cw.trained_at AS consensus_trained_at,
    g.elapsed, g.added
   FROM sc_games g
     JOIN sc_leagues l ON l.id = g.lid AND l.season = g.season AND l.active
     LEFT JOIN league_stats lg ON lg.lid = g.lid AND lg.season = g.season
     CROSS JOIN LATERAL ( SELECT ((lg.home_stats -> g.h::text) ->> 0)::bigint AS n,
            ((lg.home_stats -> g.h::text) ->> 1)::numeric AS gf,
            ((lg.home_stats -> g.h::text) ->> 2)::numeric AS gc) hh
     CROSS JOIN LATERAL ( SELECT ((lg.away_stats -> g.a::text) ->> 0)::bigint AS n,
            ((lg.away_stats -> g.a::text) ->> 1)::numeric AS gf,
            ((lg.away_stats -> g.a::text) ->> 2)::numeric AS gc) aa
     CROSS JOIN LATERAL ( SELECT sqrt(hh.gf * aa.gc)::double precision AS x,
            sqrt(aa.gf * hh.gc)::double precision AS y,
            (hh.gf * aa.gc / NULLIF(lg.mu_home, 0::numeric))::double precision AS fx,
            (aa.gf * hh.gc / NULLIF(lg.mu_away, 0::numeric))::double precision AS fy) z
     LEFT JOIN sc_maher_predictions mp ON mp.lid = g.lid AND mp.season = g.season AND mp.h = g.h AND mp.a = g.a
     LEFT JOIN sc_dixon_predictions dp ON dp.lid = g.lid AND dp.season = g.season AND dp.h = g.h AND dp.a = g.a
     LEFT JOIN sc_cmp_predictions cp ON cp.lid = g.lid AND cp.season = g.season AND cp.h = g.h AND cp.a = g.a AND cp.source_maher_at = mp.trained_at
     LEFT JOIN sc_consensus_weights cw ON cw.lid = g.lid AND cw.season = g.season;
notify pgrst,'reload schema';