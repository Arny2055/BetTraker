-- Provider quota: a single private snapshot; no API key or account details stored.
create table scanner.api_football_usage (
 singleton boolean primary key default true check(singleton),
 used integer not null check(used>=0),
 daily_limit integer not null check(daily_limit>0),
 plan text not null check(length(plan)<=80),
 checked_at timestamptz not null
);
alter table scanner.api_football_usage enable row level security;
revoke all on scanner.api_football_usage from public,anon,authenticated;

create function public.sc_api_football_usage()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if scanner.verified_account() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then
   raise insufficient_privilege;
 end if;
 return (select jsonb_build_object('used',u.used,'daily_limit',u.daily_limit,'remaining',greatest(0,u.daily_limit-u.used),'plan',u.plan,'checked_at',u.checked_at) from scanner.api_football_usage u where singleton);
end $$;
revoke all on function public.sc_api_football_usage() from public,anon,authenticated;
grant execute on function public.sc_api_football_usage() to authenticated;

create function public.sc_api_football_usage_record(p_used integer,p_limit integer,p_plan text,p_checked_at timestamptz)
returns void language sql security definer set search_path='' as $$
 insert into scanner.api_football_usage(singleton,used,daily_limit,plan,checked_at)
 values(true,p_used,p_limit,left(coalesce(p_plan,''),80),p_checked_at)
 on conflict(singleton) do update set used=excluded.used,daily_limit=excluded.daily_limit,plan=excluded.plan,checked_at=excluded.checked_at
 where scanner.api_football_usage.checked_at<=excluded.checked_at
$$;
revoke all on function public.sc_api_football_usage_record(integer,integer,text,timestamptz) from public,anon,authenticated;
grant execute on function public.sc_api_football_usage_record(integer,integer,text,timestamptz) to service_role;

create function scanner.refresh_api_football_usage()
returns bigint language sql set search_path='' as $$
 select net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/betags-api-usage',
 headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),
 body:='{}'::jsonb,timeout_milliseconds:=30000)
$$;
revoke all on function scanner.refresh_api_football_usage() from public,anon,authenticated;
select cron.schedule('betags-api-usage','*/5 * * * *','select scanner.refresh_api_football_usage()');
