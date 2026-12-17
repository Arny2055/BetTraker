create table scanner.registration_limits (
 bucket text primary key, since timestamptz not null, hits integer not null
);
revoke all on scanner.registration_limits from public,anon,authenticated;
create function public.sc_registration_limit(ip_hash text) returns boolean
language plpgsql security definer set search_path='' as $$
declare n int; k text;
begin
 if ip_hash is null or ip_hash !~ '^[a-f0-9]{64}$' then return false; end if;
 delete from scanner.registration_limits where since < now()-interval '1 hour';
 foreach k in array array['global',ip_hash] loop
 insert into scanner.registration_limits as r values (k,now(),1)
 on conflict(bucket) do update set hits=r.hits+1 returning hits into n;
 if n > (case when k='global' then 500 else 10 end) then return false; end if;
 end loop;
 return true;
end $$;
revoke all on function public.sc_registration_limit(text) from public,anon,authenticated;
grant execute on function public.sc_registration_limit(text) to service_role;