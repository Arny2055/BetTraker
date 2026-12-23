
-- BETAGS Copilot v3: one verified, replaceable pre-match backtest seed per bot.
-- Never inserts into public.sc_picks, never changes league scope, never changes Telegram mode.
create table scanner.copilot_seed_runs (
 bot uuid primary key references public.sc_bots(id) on delete cascade,
 owner uuid not null,
 strategy_signature text not null,
 model text not null,
 house text,
 first_day date not null,
 last_day date not null check(first_day<=last_day),
 source_snapshot text not null,
 seeded_at timestamptz not null,
 report_total integer not null check(report_total>=0)
);
alter table scanner.copilot_seed_runs enable row level security;
revoke all on scanner.copilot_seed_runs from public,anon,authenticated;
create table scanner.copilot_seed_picks (
 bot uuid not null references scanner.copilot_seed_runs(bot) on delete cascade,
 strategy_signature text not null,
 fid integer not null,
 lid integer not null,
 selection text not null,
 model text not null,
 kick timestamptz not null,
 observed_at timestamptz not null check(observed_at<kick),
 known_at timestamptz not null check(known_at>kick),
 price numeric not null check(price>1),
 hg integer not null,
 ag integer not null,
 profit numeric not null check(profit<>0),
 primary key(bot,fid,selection)
);
alter table scanner.copilot_seed_picks enable row level security;
revoke all on scanner.copilot_seed_picks from public,anon,authenticated;
create index copilot_seed_scope on scanner.copilot_seed_picks(bot,lid,selection,strategy_signature);
alter table public.sc_copilot_decisions
 add column backtest_sample integer check(backtest_sample>=0),
 add column operational_sample integer check(operational_sample>=0),
 add column backtest_profit numeric,
 add column operational_profit numeric,
 add column seed_at timestamptz,
 add constraint copilot_source_count_consistent check(backtest_sample is null or operational_sample is null or sample=backtest_sample+operational_sample);
-- Strategy only: changing name/stake, pause, mute or Copilot mode does not invalidate the seed.
create function scanner.copilot_strategy_signature(rules jsonb)
returns text language sql immutable set search_path='' as $$
 select md5(jsonb_build_object(
 'leagues',rules->'leagues','markets',rules->'markets','pmin',rules->'pmin','pmax',rules->'pmax',
 'omin',rules->'omin','omax',rules->'omax','emin',rules->'emin','emax',rules->'emax',
 'mode',rules->'mode','scan_mode',rules->'scan_mode','scan_hours',rules->'scan_hours',
 'model',rules->'model','bookmaker',rules->'bookmaker','frequency_rules',coalesce(rules->'frequency_rules','{}'::jsonb)
 )::text)
$$;
revoke all on function scanner.copilot_strategy_signature(jsonb) from public,anon,authenticated;
-- Returns unit-normalized, as-of history, excluding any duplicate fixture/selection.
-- Historical outcomes must already be confirmed; exact fixture schedule and strategy must match.
create function scanner.copilot_prematch_stats(p_bot uuid,p_fid integer,p_lid integer,p_market text,p_model text,p_signature text,p_asof timestamptz)
returns table(n integer,backtest_n integer,operational_n integer,backtest_profit numeric,operational_profit numeric,total_profit numeric,yield_pct numeric,lower_pct numeric,seeded_at timestamptz)
language sql stable set search_path='' as $$
 with seed as (
  select s.seeded_at from scanner.copilot_seed_runs s where s.bot=p_bot and s.strategy_signature=p_signature and s.model=p_model and s.seeded_at<=p_asof
 ), operative as (
  select distinct on (p.fid) p.fid,p.profit
  from public.sc_picks p join public.sc_games g on g.id=p.fid and g.kick=p.entry_kick
  join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>g.kick and t.known_at<=p_asof
  where p.bot=p_bot and p.fid<>p_fid and g.lid=p_lid and p.market=p_market and p.rules->>'model'=p_model
  and scanner.copilot_strategy_signature(p.rules)=p_signature and p.eval_state='eligible' and p.profit<>0
  and p.created<p_asof and g.status in ('FT','AET','PEN')
  order by p.fid,p.created desc,p.entry_kick desc
 ), simulated as (
  select s.fid,s.profit
  from scanner.copilot_seed_picks s join seed z on true
  join public.sc_games g on g.id=s.fid and g.lid=s.lid and g.kick=s.kick and g.hg=s.hg and g.ag=s.ag
  join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>g.kick and t.known_at<=p_asof
  where s.bot=p_bot and s.strategy_signature=p_signature and s.fid<>p_fid and s.lid=p_lid and s.selection=p_market and s.model=p_model
  and s.known_at<=p_asof and s.observed_at<s.kick and g.status in ('FT','AET','PEN')
  -- Operational evidence takes priority, even if its settlement is still awaiting confirmation.
  and not exists(select 1 from public.sc_picks p where p.bot=p_bot and p.fid=s.fid and p.market=p_market
   and p.rules->>'model'=p_model and p.eval_state='eligible' and p.created<p_asof and scanner.copilot_strategy_signature(p.rules)=p_signature)
 ), combined as (
  select o.profit,false as is_sim from operative o union all select s.profit,true from simulated s
 )
 select count(*)::int,count(*) filter(where is_sim)::int,count(*) filter(where not is_sim)::int,
 coalesce(sum(profit) filter(where is_sim),0),coalesce(sum(profit) filter(where not is_sim),0),coalesce(sum(profit),0),
 100*avg(profit),100*(avg(profit)-1.96*stddev_samp(profit)/sqrt(nullif(count(*),0)::numeric)),
 (select z.seeded_at from seed z)
 from combined
$$;
revoke all on function scanner.copilot_prematch_stats(uuid,integer,integer,text,text,text,timestamptz) from public,anon,authenticated;
create or replace function scanner.copilot_shadow_prematch()
returns trigger language plpgsql security definer set search_path='' as $$
declare b public.sc_bots%rowtype; l integer; ln text; m text; stats record; verdict text;
begin
 select * into b from public.sc_bots where id=new.bot;
 if b.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then return new;end if;
 m:=new.rules->>'model';
 if m is null or new.created is null or new.eval_state<>'eligible' then return new;end if;
 select g.lid,coalesce(q.name,g.lid::text) into l,ln from public.sc_games g left join public.sc_leagues q on q.id=g.lid where g.id=new.fid;
 if l is null then return new;end if;
 select * into stats from scanner.copilot_prematch_stats(new.bot,new.fid,l,new.market,m,scanner.copilot_strategy_signature(new.rules),new.created);
 verdict:=scanner.copilot_judgment(stats.n,stats.yield_pct,stats.lower_pct);
 insert into public.sc_copilot_decisions(owner,modality,bot_key,bot_label,fid,lid,league,selection,model,kick,signal_at,sample,history_profit,history_yield,lower_yield,decision,reason,
 backtest_sample,operational_sample,backtest_profit,operational_profit,seed_at)
 values(b.owner,'prematch',new.bot::text,b.name,new.fid,l,ln,new.market,m,new.entry_kick,new.created,stats.n,stats.total_profit,stats.yield_pct,stats.lower_pct,verdict,
 case when stats.n<30 then 'sample_insufficient' when stats.yield_pct<3 then 'yield_below_threshold' when verdict='candidate' then 'candidate_requires_validation' else 'uncertainty' end,
 stats.backtest_n,stats.operational_n,stats.backtest_profit,stats.operational_profit,stats.seeded_at)
 on conflict do nothing;
 return new;
exception when others then
 raise warning 'Copilot prematch shadow skipped: %',sqlstate;
 return new;
end $$;
revoke all on function scanner.copilot_shadow_prematch() from public,anon,authenticated;
-- Private status; counts deduplicated history by exactly the same function used by the radar.
create function scanner.copilot_seed_status(b public.sc_bots)
returns jsonb language sql stable set search_path='' as $$
 with seed as (
  select r.*,r.strategy_signature=scanner.copilot_strategy_signature(to_jsonb(b)) as compatible from scanner.copilot_seed_runs r where r.bot=b.id
 ), groups as (
  select distinct p.lid,p.selection from scanner.copilot_seed_picks p join seed r on r.compatible and r.bot=p.bot and r.strategy_signature=p.strategy_signature
 ), stats as (
  select g.lid,g.selection,coalesce(l.name,g.lid::text) league,t.*,
   scanner.copilot_judgment(t.n,t.yield_pct,t.lower_pct) decision
  from groups g left join public.sc_leagues l on l.id=g.lid
  cross join lateral scanner.copilot_prematch_stats(b.id,-1,g.lid,g.selection,b.model,scanner.copilot_strategy_signature(to_jsonb(b)),clock_timestamp()) t
 )
 select jsonb_build_object('seed',(
  select jsonb_build_object('compatible',r.compatible,'first_day',r.first_day,'last_day',r.last_day,'house',r.house,'model',r.model,'seeded_at',r.seeded_at,
  'report_total',r.report_total,'saved',(select count(*) from scanner.copilot_seed_picks p where p.bot=b.id)) from seed r),
 'groups',(select coalesce(jsonb_agg(to_jsonb(s) order by s.selection,s.league,s.lid),'[]'::jsonb) from stats s),
 'eligible_groups',(select count(*) from stats where decision='candidate'),
 'combined_count',(select coalesce(sum(n),0) from stats),
 'backtest_count',(select coalesce(sum(backtest_n),0) from stats),
 'operational_count',(select coalesce(sum(operational_n),0) from stats))
$$;
revoke all on function scanner.copilot_seed_status(public.sc_bots) from public,anon,authenticated;
-- Owner explicitly imports an entire contiguous report using the bot's actual bookmaker.
-- Data is recomputed server-side; neither client profits nor arbitrary selected pairs are accepted.
create function public.sc_copilot_seed(target uuid,operation text default 'get',first_day date default null,last_day date default null,snapshot text default null,signature text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=scanner.verified_account(); b public.sc_bots%rowtype; report jsonb; sig text; imported int; imported_at timestamptz;
begin
 if uid is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege;end if;
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null;
 if not found then raise insufficient_privilege;end if;
 if operation='get' then return scanner.copilot_seed_status(b);end if;
 if operation is distinct from 'apply' then raise exception 'Acción no válida';end if;
 if first_day is null or last_day is null or first_day>last_day or last_day>(now() at time zone 'America/Mexico_City')::date then raise exception 'Revisa las fechas';end if;
 if signature is distinct from scanner.bt_scope_status(b)->>'signature' or snapshot is null then raise exception 'Las reglas cambiaron. Ejecuta de nuevo el backtesting.';end if;
 sig:=scanner.copilot_strategy_signature(to_jsonb(b));
 report:=public.sc_backtest_prices(target,first_day,last_day,null,0);
 if snapshot is distinct from report->>'league_snapshot' or signature is distinct from report->'league_scope'->>'signature' or (report->>'house') is distinct from b.bookmaker then
  raise exception 'El backtesting o la casa no coinciden con las reglas del bot. Ejecuta de nuevo la simulación con su casa configurada.';
 end if;
 -- Serialize the saving step with the radar; report computation is intentionally before the lock.
 perform pg_advisory_xact_lock(712092);
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null for update;
 if not found or signature is distinct from scanner.bt_scope_status(b)->>'signature' or sig is distinct from scanner.copilot_strategy_signature(to_jsonb(b)) then raise exception 'El bot cambió. Ejecuta de nuevo el backtesting.';end if;
 imported_at:=clock_timestamp();
 insert into scanner.copilot_seed_runs(bot,owner,strategy_signature,model,house,first_day,last_day,source_snapshot,seeded_at,report_total)
 values(target,uid,sig,b.model,b.bookmaker,first_day,last_day,snapshot,imported_at,coalesce((report->>'total')::int,0))
 on conflict(bot) do update set owner=excluded.owner,strategy_signature=excluded.strategy_signature,model=excluded.model,house=excluded.house,
 first_day=excluded.first_day,last_day=excluded.last_day,source_snapshot=excluded.source_snapshot,seeded_at=excluded.seeded_at,report_total=excluded.report_total;
 delete from scanner.copilot_seed_picks where bot=target;
 with raw as (
  select (v->>0)::int fid,(v->>1)::int lid,v->>2 selection,(v->>3)::numeric profit,
  to_timestamp((v->>5)::double precision) kick,to_timestamp((v->>6)::double precision) observed_at,
  to_timestamp((v->>7)::double precision) known_at,(v->9->>0)::numeric price
  from jsonb_array_elements(report->'series') v
  where v->>7 is not null and v->9->>0 is not null
 ), verified as (
  select distinct on (r.fid,r.selection) r.*,g.hg,g.ag
  from raw r join public.sc_games g on g.id=r.fid and g.lid=r.lid and g.kick=r.kick
  join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag and t.known_at=r.known_at
  where r.lid=any(b.leagues) and r.selection=any(b.markets) and g.status in ('FT','AET','PEN')
  and r.observed_at<r.kick and r.kick<r.known_at and r.known_at<=imported_at and r.price>1 and r.profit<>0
  and r.profit=case when (case r.selection when '1' then g.hg>g.ag when 'X' then g.hg=g.ag when '2' then g.hg<g.ag when 'O' then g.hg+g.ag>=3 when 'U' then g.hg+g.ag<=2 when 'Y' then least(g.hg,g.ag)>0 else least(g.hg,g.ag)=0 end) then r.price-1 else -1 end
  order by r.fid,r.selection,r.observed_at,r.kick,r.price
 )
 insert into scanner.copilot_seed_picks(bot,strategy_signature,fid,lid,selection,model,kick,observed_at,known_at,price,hg,ag,profit)
 select target,sig,fid,lid,selection,b.model,kick,observed_at,known_at,price,hg,ag,profit from verified;
 get diagnostics imported=row_count;
 if imported=0 then raise exception 'No hay señales con resultado confirmado y cuota verificable para importar. Se conservó la muestra anterior.';end if;
 return scanner.copilot_seed_status(b)||jsonb_build_object('imported',imported,'excluded_report_rows',greatest(0,coalesce((report->>'total')::int,0)-imported));
end $$;
revoke all on function public.sc_copilot_seed(uuid,text,date,date,text,text) from public,anon,authenticated;
grant execute on function public.sc_copilot_seed(uuid,text,date,date,text,text) to authenticated;
