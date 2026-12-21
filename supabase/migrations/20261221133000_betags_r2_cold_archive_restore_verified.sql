-- Cold archive: keep the verified manifest for every packed hour, including evicted hours.
alter table scanner.r2_registry add column first_kick timestamptz, add column last_kick timestamptz,
 add column packed_at timestamptz, add column cache_until timestamptz, add column recovered_at timestamptz, add column evicted_at timestamptz;
update scanner.r2_registry r set first_kick=b.first_kick,last_kick=b.last_kick,packed_at=now()
from (select t,min(kick) first_kick,max(kick) last_kick from scanner.r2_blocks group by t) b where r.hour_utc=b.t;
alter table scanner.r2_registry add constraint r2_manifest_range check (packed_at is null or (first_kick is not null and last_kick is not null and first_kick<=last_kick));
alter table scanner.r2_registry add constraint r2_evicted_has_manifest check(evicted_at is null or packed_at is not null);
create index r2_cold_range_idx on scanner.r2_registry(first_kick,last_kick) where evicted_at is not null;

CREATE OR REPLACE FUNCTION scanner.r2_pack(limit_blocks integer)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog'
 SET "TimeZone" TO 'UTC'
AS $function$
declare r record; j text; n int; total int:=0;
begin
if not pg_try_advisory_xact_lock(854933212) then return 0; end if;
for r in select a.* from scanner.r2_registry a where a.packed_at is null and not exists(select from scanner.r2_blocks b where b.t=a.hour_utc) and a.hour_utc<now()-interval '26 hours' and not exists(select from scanner.market_history h where h.observed>=a.hour_utc and h.observed<a.hour_utc+interval '1 hour' and h.kick>=now()-interval '2 hours') order by a.hour_utc limit least(limit_blocks,15) loop
select json_agg(h order by observed,fid,kick,market,model)::text into j from scanner.market_history h where observed>=r.hour_utc and observed<r.hour_utc+interval '1 hour';
if j is null or encode(sha256(convert_to(j,'UTF8')),'hex')<>r.sha256 then raise exception 'R2 mismatch %',r.hour_utc;end if;
insert into scanner.r2_blocks select r.hour_utc,model,kick,json_agg(h order by observed,fid,market)::text from scanner.market_history h where observed>=r.hour_utc and observed<r.hour_utc+interval '1 hour' group by model,kick;
select json_agg(h order by h.observed,h.fid,h.kick,h.market,h.model)::text into j from scanner.r2_blocks b cross join lateral json_populate_recordset(null::scanner.market_history,b.payload::json) h where b.t=r.hour_utc;
if j is null or encode(sha256(convert_to(j,'UTF8')),'hex')<>r.sha256 then raise exception 'cache mismatch %',r.hour_utc;end if;
delete from scanner.market_history where observed>=r.hour_utc and observed<r.hour_utc+interval '1 hour';
get diagnostics n=row_count;
if n<>r.row_count then raise exception 'count mismatch';end if;
update scanner.r2_registry a set packed_at=now(),first_kick=(select min(kick) from scanner.r2_blocks where t=r.hour_utc),last_kick=(select max(kick) from scanner.r2_blocks where t=r.hour_utc) where a.hour_utc=r.hour_utc;
total:=total+n;
end loop;return total;end $function$
;

create or replace function scanner.r2_restore_market(p_hour timestamptz,p_payload text,p_probe boolean default false) returns integer
language plpgsql set search_path='pg_catalog' set timezone='UTC' as $restore$
declare r scanner.r2_registry%rowtype; j text; n integer; f timestamptz; k timestamptz;
begin
 perform pg_advisory_xact_lock(854933212);
 select * into strict r from scanner.r2_registry where hour_utc=p_hour for update;
 if r.packed_at is null then raise exception 'Archive hour not packed';end if;
 if p_payload is null or octet_length(p_payload)<>r.raw_bytes or encode(sha256(convert_to(p_payload,'UTF8')),'hex')<>r.sha256 then raise exception 'Archive recovery checksum mismatch';end if;
 if not p_probe and r.evicted_at is null and exists(select 1 from scanner.r2_blocks where t=p_hour) then
   update scanner.r2_registry set cache_until=greatest(cache_until,now()+interval '30 minutes') where hour_utc=p_hour;
   return 0;
 end if;
 if pg_database_size(current_database())>=350000000 and not p_probe then raise exception 'Archive cache capacity guard';end if;
 select count(*)::integer,min(h.kick),max(h.kick) into n,f,k from json_populate_recordset(null::scanner.market_history,p_payload::json) h
 where h.observed>=p_hour and h.observed<p_hour+interval '1 hour';
 if n<>r.row_count or f is distinct from r.first_kick or k is distinct from r.last_kick or json_array_length(p_payload::json)<>n then raise exception 'Archive manifest mismatch';end if;
 -- Atomic replacement: any verification failure rolls back the entire reconstruction.
 delete from scanner.r2_blocks where t=p_hour;
 insert into scanner.r2_blocks(t,model,kick,payload)
 select p_hour,h.model,h.kick,json_agg(h order by h.observed,h.fid,h.market)::text
 from json_populate_recordset(null::scanner.market_history,p_payload::json) h group by h.model,h.kick;
 select json_agg(h order by h.observed,h.fid,h.kick,h.market,h.model)::text into j from scanner.r2_blocks b
 cross join lateral json_populate_recordset(null::scanner.market_history,b.payload::json) h where b.t=p_hour;
 if j is null or encode(sha256(convert_to(j,'UTF8')),'hex')<>r.sha256 then raise exception 'Reconstructed cache checksum mismatch';end if;
 update scanner.r2_registry set recovered_at=now(),evicted_at=null,cache_until=greatest(cache_until,now()+interval '30 minutes') where hour_utc=p_hour;
 return n;
end $restore$;

create or replace function scanner.r2_require_market(p_start timestamptz,p_end timestamptz) returns void
language plpgsql stable set search_path='pg_catalog' as $guard$
begin
 if exists(select from scanner.r2_registry r where r.evicted_at is not null and r.first_kick<p_end and r.last_kick>=p_start)
 then raise exception 'Histórico en Cloudflare pendiente de recuperar. Actualiza BETAGS y vuelve a ejecutar el análisis.';end if;
end $guard$;
create or replace function public.sc_archive_plan(target uuid,first_day date,last_day date) returns jsonb
language plpgsql security definer set search_path='' as $plan$
declare start_at timestamptz;end_at timestamptz;pending integer;hours jsonb;
begin
 if scanner.verified_account() is null or not exists(select 1 from public.sc_bots b where b.id=target and b.owner=scanner.verified_account() and b.deleted_at is null)
 then raise exception 'Bot no disponible' using errcode='42501';end if;
 if first_day is null or last_day is null or first_day>last_day or last_day-first_day>365 then raise exception 'Selecciona hasta 366 días por consulta';end if;
 start_at:=first_day::timestamp at time zone 'America/Mexico_City';
 end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
 -- A lease prevents eviction while a verified date range is being queried.
 update scanner.r2_registry r set cache_until=now()+interval '30 minutes'
 where r.packed_at is not null and r.first_kick<end_at and r.last_kick>=start_at and coalesce(r.cache_until,'-infinity'::timestamptz)<now()+interval '15 minutes';
 select count(*) into pending from scanner.r2_registry r where r.evicted_at is not null and r.first_kick<end_at and r.last_kick>=start_at;
 select coalesce(jsonb_agg(s.hour_utc),'[]'::jsonb) into hours from (select hour_utc from scanner.r2_registry r where r.evicted_at is not null and r.first_kick<end_at and r.last_kick>=start_at order by hour_utc limit 8) s;
 return jsonb_build_object('pending',pending,'hours',hours);
end $plan$;
revoke all on function public.sc_archive_plan(uuid,date,date) from public,anon;
grant execute on function public.sc_archive_plan(uuid,date,date) to authenticated;
revoke all on function scanner.r2_restore_market(timestamptz,text,boolean) from public,anon,authenticated;
revoke all on function scanner.r2_require_market(timestamptz,timestamptz) from public,anon,authenticated;

-- Old client versions must fail closed, rather than silently compute incomplete historical results.
do $migration$
declare p record; f text; marker text:='end_at:=(last_day+1)::timestamp at time zone ''America/Mexico_City'';';
begin
 for p in select oid from pg_proc where pronamespace='public'::regnamespace and proname in ('sc_backtest_prices','sc_compare_six','sc_compare_frequency') loop
   f:=pg_get_functiondef(p.oid);
   if strpos(f,marker)=0 then raise exception 'Unexpected historical query';end if;
   execute replace(f,marker,marker||E'\nperform scanner.r2_require_market(start_at,end_at);');
 end loop;
end $migration$;

create or replace function scanner.r2_evict_market(p_limit integer default 12) returns integer
language plpgsql set search_path='pg_catalog' as $evict$
declare r record; total integer:=0;
begin
 if not pg_try_advisory_xact_lock(854933212) then return 0;end if;
 -- Never evict until at least one actual restore from R2 has passed byte-for-byte verification.
 if not exists(select 1 from scanner.r2_registry where recovered_at is not null) then return 0;end if;
 for r in select hour_utc from scanner.r2_registry where packed_at is not null and evicted_at is null
 and last_kick<now()-interval '30 days' and coalesce(cache_until,'-infinity'::timestamptz)<now()
 and exists(select from scanner.r2_blocks where t=hour_utc) order by hour_utc limit least(greatest(p_limit,1),24) for update skip locked loop
  delete from scanner.r2_blocks where t=r.hour_utc;
  update scanner.r2_registry set evicted_at=now() where hour_utc=r.hour_utc;
  total:=total+1;
 end loop;
 return total;
end $evict$;
revoke all on function scanner.r2_evict_market(integer) from public,anon,authenticated;