-- Evict only after reading the exact same R2 object and verifying its local reconstruction again.
create or replace function scanner.r2_evict_verified(p_hour timestamptz,p_payload text) returns integer
language plpgsql set search_path='pg_catalog' set timezone='UTC' as $evict$
declare r scanner.r2_registry%rowtype; j text;
begin
 perform pg_advisory_xact_lock(854933212);
 select * into strict r from scanner.r2_registry where hour_utc=p_hour for update;
 if r.packed_at is null or r.evicted_at is not null or r.last_kick>=now()-interval '30 days' or coalesce(r.cache_until,'-infinity'::timestamptz)>=now() then return 0;end if;
 if not exists(select 1 from scanner.r2_registry where recovered_at is not null) then return 0;end if;
 if p_payload is null or octet_length(p_payload)<>r.raw_bytes or encode(sha256(convert_to(p_payload,'UTF8')),'hex')<>r.sha256 then raise exception 'R2 eviction checksum mismatch';end if;
 select json_agg(h order by h.observed,h.fid,h.kick,h.market,h.model)::text into j from scanner.r2_blocks b
 cross join lateral json_populate_recordset(null::scanner.market_history,b.payload::json) h where b.t=p_hour;
 if j is null or encode(sha256(convert_to(j,'UTF8')),'hex')<>r.sha256 then raise exception 'Local cache mismatch, refusing eviction';end if;
 delete from scanner.r2_blocks where t=p_hour;
 update scanner.r2_registry set evicted_at=now() where hour_utc=p_hour;
 return r.row_count;
end $evict$;
revoke all on function scanner.r2_evict_verified(timestamptz,text) from public,anon,authenticated;
drop function scanner.r2_evict_market(integer);
create table scanner.r2_maintenance_health(singleton boolean primary key default true check(singleton),last_attempt timestamptz,last_success timestamptz,last_failure timestamptz,last_error text,evicted_rows bigint not null default 0,successful_runs bigint not null default 0);
alter table scanner.r2_maintenance_health enable row level security;
revoke all on scanner.r2_maintenance_health from public,anon,authenticated;
insert into scanner.r2_maintenance_health(singleton) values(true);
create or replace function scanner.r2_health() returns jsonb language sql stable set search_path='pg_catalog' as $health$
 select jsonb_build_object('db_bytes',pg_database_size(current_database()),'archive_rows',coalesce(sum(row_count),0),'archive_gzip_bytes',coalesce(sum(gzip_bytes),0),'archive_objects',count(*),'cached_objects',count(*) filter(where packed_at is not null and evicted_at is null),'cold_objects',count(*) filter(where evicted_at is not null),'last_archive',max(verified_at),'last_recovery',max(recovered_at),'oldest_unarchived',(select min(h.observed) from scanner.market_history h where h.observed<date_trunc('hour',now())-interval '24 hours' and not exists(select from scanner.r2_registry r where r.hour_utc=date_trunc('hour',h.observed))),'maintenance',(select to_jsonb(h) from scanner.r2_maintenance_health h where singleton)) from scanner.r2_registry
$health$;
revoke all on function scanner.r2_health() from public,anon,authenticated;