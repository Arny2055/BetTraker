set local lock_timeout='3s';
alter table public.sc_bots
 add column auto_mute boolean not null default false,
 add column mute_sample integer not null default 50 check(mute_sample between 1 and 1000000),
 add column mute_yield numeric(8,2) not null default 3 check(mute_yield between -100 and 999999.99),
 add column mute_wait boolean not null default true,
 add constraint premium_yield_owner check ((owner is not distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid) or (not auto_mute and mute_sample=50 and mute_yield=3 and mute_wait));
grant insert(auto_mute,mute_sample,mute_yield,mute_wait), update(auto_mute,mute_sample,mute_yield,mute_wait) on public.sc_bots to authenticated;

create function scanner.yield_silent(b public.sc_bots,l integer,m text) returns boolean
language sql stable security invoker set search_path='' as $$
 select case when not b.auto_mute then false else
 (select case when count(*)<b.mute_sample then b.mute_wait else sum(p.profit)*100 < b.mute_yield*count(*) end
 from public.sc_picks p join public.sc_games g on g.id=p.fid
 where p.bot=b.id and g.lid=l and p.rules->>'model'=m and p.profit<>0) end
$$;
revoke all on function scanner.yield_silent(public.sc_bots,integer,text) from public,anon,authenticated;
create or replace function scanner.filter_league_queue() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if exists(select from public.sc_bots b join public.sc_games g on g.id=new.fid where b.id=new.bot and (g.lid=any(b.muted_leagues) or scanner.yield_silent(b,g.lid,new.model))) then
  if tg_op='INSERT' then return null; end if;
  new.state:='expired';
 end if;
 return new;
end $$;
do $patch$
declare d text:=pg_get_functiondef('public.sc_telegram(text,text,bigint,bigint,integer)'::regprocedure);
 k text:='if action=''claim'' then';
begin
 if strpos(d,k)=0 then raise exception 'claim marker missing'; end if;
 execute replace(d,k,k||$body$
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and b.auto_mute and scanner.yield_silent(b,g.lid,a.model);
$body$);
end $patch$;
notify pgrst,'reload schema';