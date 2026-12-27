-- #67 test-only fixture, used inside a rolled-back isolated PG17 replay transaction.
-- Known historic baseline lacks VIP base DDL. Functions below mirror the public predecessor
-- with synthetic owner identity; backtest is a synthetic evidence-producing fixture.
create table if not exists scanner.account_access (
 account_id uuid primary key references auth.users(id) on delete cascade,
 vip boolean not null default false,
 consensus boolean not null default false,
 frequency boolean not null default false,
 league_profit boolean not null default false,
 comparisons boolean not null default false,
 yield_filter boolean not null default false,
 league_mutes boolean not null default false,
 revision bigint not null default 1 check(revision>0),
 updated_at timestamptz not null default now(),
 updated_by uuid not null
);
alter table scanner.account_access enable row level security;
revoke all on scanner.account_access from public,anon,authenticated;

create table if not exists scanner.bt_league_scope(bot uuid primary key, selection jsonb);
create table if not exists scanner.bt_results(fid integer primary key, kick timestamptz not null, hg integer, ag integer, known_at timestamptz, source text not null);
alter table public.sc_picks add column if not exists entry_kick timestamptz default now(), add column if not exists eval_state text not null default 'eligible';
create or replace function scanner.verified_account() returns uuid language sql stable security definer set search_path='' as $$
 select nullif(current_setting('test.ev_uid',true),'')::uuid
$$;
create or replace function scanner.has_access(account_id uuid,feature text) returns boolean
language sql stable security definer set search_path='' as $$
select case when feature not in ('vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes') or feature is null then false
 when account_id='11111111-1111-4111-8111-111111111111'::uuid then true
 else coalesce((select (to_jsonb(a)->>feature)::boolean from scanner.account_access a where a.account_id=$1),false) end
$$;
create or replace function scanner.account_access_json(account_id uuid) returns jsonb
language sql stable security definer set search_path='' as $$
select jsonb_build_object('vip',scanner.has_access($1,'vip'),'consensus',scanner.has_access($1,'consensus'),
'frequency',scanner.has_access($1,'frequency'),'league_profit',scanner.has_access($1,'league_profit'),
'comparisons',scanner.has_access($1,'comparisons'),'yield_filter',scanner.has_access($1,'yield_filter'),
'league_mutes',scanner.has_access($1,'league_mutes'),'revision',coalesce((select revision from scanner.account_access a where a.account_id=$1),0))
$$;
create or replace function scanner.bot_cap(account_id uuid) returns integer
language sql stable security definer set search_path='' as $$
select case when account_id='11111111-1111-4111-8111-111111111111'::uuid then 50 when scanner.has_access(account_id,'vip') then 10 else 2 end
$$;
create or replace function scanner.bot_access_ok(b public.sc_bots) returns boolean
language sql stable security definer set search_path='' as $$
select (b.model<>'consensus_v1' or scanner.has_access(b.owner,'consensus'))
 and ((b.model not in ('frequency_pure_v1','frequency_bayes_v1') and b.frequency_rules='{}'::jsonb) or scanner.has_access(b.owner,'frequency'))
 and ((not b.auto_mute and b.mute_sample=50 and b.mute_yield=3 and b.mute_wait) or scanner.has_access(b.owner,'yield_filter'))
 and (cardinality(b.muted_leagues)=0 or scanner.has_access(b.owner,'league_mutes'))
 and (not exists(select 1 from scanner.bt_league_scope s where s.bot=b.id and s.selection is not null)
      or (scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))
$$;
create or replace function scanner.enforce_bot_access_vip() returns trigger
language plpgsql security definer set search_path='' as $$
declare cap int;
begin
 if new.deleted_at is not null then return new;end if;
 -- Revoked bots can be paused/removed without destroying their saved configuration.
 if tg_op='UPDATE' then
  if not new.active and row(new.owner,new.model,new.frequency_rules,new.auto_mute,new.mute_sample,new.mute_yield,new.mute_wait,new.muted_leagues)
    is not distinct from row(old.owner,old.model,old.frequency_rules,old.auto_mute,old.mute_sample,old.mute_yield,old.mute_wait,old.muted_leagues) then return new;end if;
 end if;
 perform pg_advisory_xact_lock(hashtextextended(new.owner::text,1));
 if not scanner.bot_access_ok(new) then raise exception 'Tu cuenta no tiene permiso para una o más funciones del bot. Edita las reglas o solicita acceso al administrador.' using errcode='42501';end if;
 if new.active and (tg_op='INSERT' or (tg_op='UPDATE' and (old.active is not true or old.deleted_at is not null or old.owner is distinct from new.owner))) then
  perform pg_advisory_xact_lock(hashtextextended(new.owner::text,1));
  cap:=scanner.bot_cap(new.owner);
  if (select count(*) from public.sc_bots where owner=new.owner and deleted_at is null and active and id is distinct from new.id)>=cap then
   raise exception 'Límite de % bots activos. Pausa otro bot antes de activarlo.',cap;
  end if;
 end if;
 return new;
end $$;
create or replace function public.sc_owner_permissions(target uuid,expected_revision bigint,permissions jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare current_revision bigint; paused int:=0; capacity int; paused_ids uuid[]; who uuid:=scanner.verified_account(); k text;
begin
 if who is distinct from '11111111-1111-4111-8111-111111111111'::uuid then raise insufficient_privilege;end if;
 if target is null or target=who or not exists(select from auth.users where id=target and deleted_at is null and not is_anonymous) then raise exception 'No puedes modificar esta cuenta';end if;
 if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes']) or (select count(*) from jsonb_object_keys(permissions))<>7 then raise exception 'Permisos inválidos';end if;
 foreach k in array array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes'] loop
  if jsonb_typeof(permissions->k) is distinct from 'boolean' then raise exception 'Permisos inválidos';end if;
 end loop;
 perform pg_advisory_xact_lock(hashtextextended(target::text,1));
 perform pg_advisory_xact_lock(712092);
 perform pg_advisory_xact_lock(712093);
 select coalesce((select revision from scanner.account_access where account_id=target),0) into current_revision;
 if expected_revision is distinct from current_revision then raise exception 'Los permisos cambiaron. Actualiza antes de guardar.';end if;
 insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,updated_by)
 values(target,(permissions->>'vip')::boolean,(permissions->>'consensus')::boolean,(permissions->>'frequency')::boolean,(permissions->>'league_profit')::boolean,(permissions->>'comparisons')::boolean,(permissions->>'yield_filter')::boolean,(permissions->>'league_mutes')::boolean,who)
 on conflict(account_id) do update set vip=excluded.vip,consensus=excluded.consensus,frequency=excluded.frequency,league_profit=excluded.league_profit,comparisons=excluded.comparisons,yield_filter=excluded.yield_filter,league_mutes=excluded.league_mutes,revision=scanner.account_access.revision+1,updated_at=now(),updated_by=who;
 capacity:=scanner.bot_cap(target);
 -- If too many are active, do not choose arbitrarily which survive; pause and let the user choose.
 with changed as (
 update public.sc_bots b set active=false
 where b.owner=target and b.deleted_at is null and b.active and
 (not scanner.bot_access_ok(b) or (select count(*) from public.sc_bots t where t.owner=target and t.deleted_at is null and t.active)>capacity)
 returning b.id)
 select coalesce(array_agg(id),'{}'::uuid[]) into paused_ids from changed;
 paused:=cardinality(paused_ids);
 update scanner.alerts set state='expired' where bot=any(paused_ids) and state='queued';
 return jsonb_build_object('permissions',scanner.account_access_json(target),'bot_limit',capacity,'paused',paused);
end $$;
-- Match the three production projection expressions in a controlled synthetic report.
create or replace function public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare b public.sc_bots%rowtype; can_yield boolean; can_comparisons boolean; output jsonb;
begin
 select * into b from public.sc_bots where id=target and owner=scanner.verified_account() and deleted_at is null;
 if not found then raise insufficient_privilege; end if;
 can_yield:=scanner.has_access(b.owner,'yield_filter'); can_comparisons:=scanner.has_access(b.owner,'comparisons');
 select jsonb_build_object('house',house,'allow_yield',can_yield,'premium_report',can_comparisons,
 'series',jsonb_agg(jsonb_build_array(i,39,'O',1,0.6,extract(epoch from now()-interval '3 days'),extract(epoch from now()-interval '3 days 1 hour'),
 case when can_yield then extract(epoch from t.known_at) end,
 case when can_yield then t.source end,
 case when can_comparisons then jsonb_build_array(r.price,r.ev,r.book) end)))
 into output from generate_series(1,30) i
 cross join (select now()-interval '2 days 22 hours' known_at,'synthetic'::text source) t
 cross join (select 2::numeric price,8::numeric ev,'BookA'::text book) r;
 return output;
end $$;
drop trigger if exists zz_vip_bot_guard on public.sc_bots;
create trigger zz_vip_bot_guard before insert or update on public.sc_bots for each row execute function scanner.enforce_bot_access_vip();
insert into auth.users(id,email) values
 ('11111111-1111-4111-8111-111111111111','owner67@example.invalid'),
 ('22222222-2222-4222-8222-222222222222','tenant67a@example.invalid'),
 ('33333333-3333-4333-8333-333333333333','tenant67b@example.invalid') on conflict do nothing;
insert into public.sc_bots(id,owner,name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,scan_mode,scan_hours,active)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0067','22222222-2222-4222-8222-222222222222','EV permission fixture',array[39],array['O'],50,90,1.5,4,0,200,'all','window24','{}'::int[],false);
update public.sc_bots set active=true where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0067';
insert into scanner.bot_ev_filter(bot,enabled,min_sample,seed_buckets) values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0067',true,30,'{"5_10":{"n":30,"net":6}}');
