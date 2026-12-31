\set ON_ERROR_STOP on
begin;
create role anon;
create role authenticated;
create schema auth;
create schema scanner;
grant usage on schema auth,scanner to authenticated,anon;
create function auth.uid() returns uuid language sql stable as
$$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create table auth.users(id uuid primary key,email_confirmed_at timestamptz,deleted_at timestamptz,is_anonymous boolean not null,banned_until timestamptz);
insert into auth.users values
 ('00000000-0000-0000-0000-000000000001',now(),null,false,null),
 ('00000000-0000-0000-0000-000000000002',now(),null,false,null),
 ('00000000-0000-0000-0000-000000000003',now(),null,false,now()+interval '1 day'),
 ('00000000-0000-0000-0000-000000000004',null,null,false,null),
 ('00000000-0000-0000-0000-000000000005',now(),now(),false,null),
 ('00000000-0000-0000-0000-000000000006',now(),null,true,null),
 ('00000000-0000-0000-0000-000000000007',now(),null,false,now()-interval '1 day');
create function scanner.verified_account() returns uuid language sql stable security definer set search_path='' as
$$select id from auth.users where id=auth.uid() and id='00000000-0000-0000-0000-000000000001'::uuid$$;
revoke all on function scanner.verified_account() from public,anon;
grant execute on function scanner.verified_account() to authenticated;
create function scanner.is_admin() returns boolean language sql stable as
$$select scanner.verified_account()='00000000-0000-0000-0000-000000000001'::uuid$$;
do $$
declare t text;
begin
 foreach t in array array['sc_bots','sc_cmp_predictions','sc_consensus_weights','sc_copilot_decisions','sc_dixon_predictions','sc_games','sc_leagues','sc_maher_predictions','sc_picks','sc_prices'] loop
   execute format('create table public.%I (id int primary key,owner uuid)',t);
   execute format('insert into public.%I values (1, ''00000000-0000-0000-0000-000000000001''),(2,''00000000-0000-0000-0000-000000000002'')',t);
   execute format('alter table public.%I enable row level security',t);
   execute format('grant select on public.%I to anon,authenticated',t);
   execute format('create policy betags_private_only on public.%I as restrictive for all to authenticated using (auth.uid() = ''00000000-0000-0000-0000-000000000001'') with check (auth.uid() = ''00000000-0000-0000-0000-000000000001'')',t);
   execute format('create policy betags_private_no_guest on public.%I as restrictive for all to anon using (false) with check (false)',t);
   if t in ('sc_bots','sc_picks') then
     execute format('create policy own on public.%I for all to authenticated using (owner = scanner.verified_account()) with check (owner = scanner.verified_account())',t);
   elsif t in ('sc_consensus_weights','sc_copilot_decisions') then
     execute format('create policy premium on public.%I for select to authenticated using (scanner.is_admin())',t);
   else
     execute format('create policy members on public.%I for select to authenticated,anon using (true)',t);
   end if;
 end loop;
end $$;
grant insert,update on public.sc_bots to authenticated;
\ir ../docs/proposals/restore-member-access.sql
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',true);
do $$begin
 if scanner.verified_account() is distinct from auth.uid() or (select count(*) from public.sc_games) <> 2
 or (select array_agg(id) from public.sc_bots) is distinct from array[2]
 or (select array_agg(id) from public.sc_picks) is distinct from array[2]
 or exists(select 1 from public.sc_consensus_weights) or exists(select 1 from public.sc_copilot_decisions)
 then raise exception 'member access / isolation failure'; end if;
 update public.sc_bots set owner=owner where id=1;
 if found then raise exception 'cross-account update'; end if;
 begin
   insert into public.sc_bots values (3,'00000000-0000-0000-0000-000000000001');
   raise exception 'cross-account insert';
 exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',true);
do $$begin
 if scanner.verified_account() is distinct from auth.uid()
 or (select count(*) from public.sc_games) <> 2
 or (select array_agg(id) from public.sc_bots) is distinct from array[1]
 or (select count(*) from public.sc_consensus_weights) <> 2
 then raise exception 'administrator regression'; end if;
end $$;
do $$
declare id text;
begin
 foreach id in array array['00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000008',''] loop
   perform set_config('request.jwt.claim.sub',id,true);
   if scanner.verified_account() is not null or exists(select 1 from public.sc_games) or exists(select 1 from public.sc_bots) then
     raise exception 'ineligible identity gained access';
   end if;
 end loop;
 perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000007',true);
 if scanner.verified_account() is distinct from auth.uid() or (select count(*) from public.sc_games) <> 2 then
   raise exception 'expired ban not accepted';
 end if;
end $$;
reset role;
set local role anon;
do $$begin
 if exists(select 1 from public.sc_games) or exists(select 1 from public.sc_bots) or has_function_privilege('scanner.verified_account()','EXECUTE') then raise exception 'guest was granted access';end if;
end $$;
reset role;
rollback;
