begin;
create table scanner.band_config(
 bot uuid references public.sc_bots(id) on delete cascade,
 dim text check(dim in ('prob','odds')), enabled boolean not null default false,
 sample int not null check(sample between 30 and 5000),
 floor_profit numeric not null check(floor_profit between 0 and 100000000),
 revision bigint not null default 1, sig text, cutoff timestamptz, seed jsonb,
 primary key(bot,dim)
);
create table scanner.band_log(
 bot uuid references public.sc_bots(id) on delete cascade, fid integer, market text,
 kick timestamptz, model text not null, sig text not null,
 observed_at timestamptz not null default now(), mask integer not null, passed integer not null,
 muted boolean not null, stake numeric not null, revisions jsonb not null,
 primary key(bot,fid,market,kick)
);
alter table scanner.band_config enable row level security;
alter table scanner.band_log enable row level security;
revoke all on scanner.band_config,scanner.band_log from public,anon,authenticated;

create function scanner.band_key(d text,p numeric,o numeric) returns int
language sql immutable set search_path='' as $$
 select case when d='prob' and p between 0 and 1 then
 width_bucket(p*100,array[40,45,50,55,60,65,70,75,80,90]::numeric[])
 when d='odds' and o>1 and o<'Infinity'::numeric then
 width_bucket(o,array[1.5,1.75,2,2.5,3,4]::numeric[]) end
$$;

create function scanner.band_seed(rows_in jsonb,d text,lim timestamptz)
returns jsonb language sql immutable set search_path='' as $$
 with raw as (
 select x->>0 fid,x->>2 m,(x->>3)::numeric net,
 scanner.band_key(d,(x->>4)::numeric,(x->9->>0)::numeric) k,
 (x->>5)::numeric kick,(x->>6)::numeric obs,(x->>7)::numeric known,
 count(*) over(partition by x->>0,x->>2) copies
 from jsonb_array_elements(rows_in) x
 ), agg as (
 select m,k,count(*) n,sum(net) net from raw
 where copies=1 and fid is not null and m is not null and k is not null and net<>0
 and obs<kick and kick<known and known<extract(epoch from lim)
 group by m,k)
 select coalesce(jsonb_agg(to_jsonb(agg)),'[]') from agg
$$;

create function scanner.band_stats(b public.sc_bots,c scanner.band_config)
returns table(m text,k int,bt bigint,live bigint,n bigint,profit numeric,y numeric,ok boolean)
language sql stable set search_path='' as $$
 with cfg as (select scanner.ev_rules_signature(to_jsonb(b)) sig),
 src as (
 select s.m,s.k,s.n bt,0::bigint live,s.net from cfg,
 jsonb_to_recordset(c.seed) s(m text,k int,n bigint,net numeric) where c.sig=cfg.sig
 union all
 select p.market,scanner.band_key(c.dim,p.prob,p.price),0,1,p.profit
 from public.sc_picks p cross join cfg
 where p.bot=b.id and p.rules->>'model'=b.model and scanner.ev_rules_signature(p.rules)=cfg.sig
 and p.created<p.entry_kick and p.eval_state='eligible' and p.profit<>0
 and (c.sig is distinct from cfg.sig or c.cutoff is null or p.entry_kick>=c.cutoff)
 and exists(select from public.sc_games g join scanner.bt_results t
 on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag
 where g.id=p.fid and g.kick=p.entry_kick and g.status in ('FT','AET','PEN')
 and t.known_at>g.kick and t.known_at<now())
 ), agg as (
 select m,k,sum(bt)::bigint bt,sum(live)::bigint live,sum(bt+live)::bigint n,sum(net) net
 from src where k is not null group by m,k)
 select m,k,bt,live,n,net*b.stake,round(100*net/n,2),
 n>=c.sample and net>0 and net*b.stake>=c.floor_profit from agg
$$;

create function scanner.band_capture() returns trigger language plpgsql security definer set search_path='' as $$
declare b public.sc_bots; c scanner.band_config; bits int:=0; accepted int:=0;
 bitval int; rev jsonb:='{}'; er bigint;
begin
 if not exists(select from scanner.band_config where bot=new.bot and enabled)
 and not exists(select from scanner.bot_ev_filter where bot=new.bot and enabled) then return new; end if;
 select * into strict b from public.sc_bots where id=new.bot;
 select revision into er from scanner.bot_ev_filter where bot=b.id and enabled;
 if found then
  bits:=1; rev:=jsonb_build_object('ev',er);
  if not scanner.ev_range_silent(b,b.model,new.ev) then accepted:=1; end if;
 end if;
 for c in select * from scanner.band_config where bot=b.id and enabled loop
  bitval:=case c.dim when 'prob' then 2 else 4 end;
  bits:=bits | bitval; rev:=rev||jsonb_build_object(c.dim,c.revision);
  if scanner.has_access(b.owner,'ev_filter') and exists(
   select from scanner.band_stats(b,c) s where s.m=new.market and s.ok
   and s.k=scanner.band_key(c.dim,new.prob,new.price)) then accepted:=accepted | bitval; end if;
 end loop;
 insert into scanner.band_log(bot,fid,market,kick,model,sig,mask,passed,muted,stake,revisions)
 values(b.id,new.fid,new.market,new.entry_kick,b.model,scanner.ev_rules_signature(new.rules),
 bits,accepted,b.telegram_muted,b.stake,rev) on conflict do nothing;
 return new;
exception when others then
 -- Preserve the underlying pick. Missing decisions fail closed in band_block.
 raise warning 'band_capture failed (%)',sqlstate;
 return new;
end $$;
create trigger record_band_decision after insert on public.sc_picks
 for each row execute function scanner.band_capture();

create function scanner.band_block(b public.sc_bots,a scanner.alerts)
returns boolean language plpgsql stable set search_path='' as $$
declare c scanner.band_config; d scanner.band_log; flag int;
begin
 if not exists(select from scanner.band_config where bot=b.id and enabled) then return false; end if;
 if scanner.has_access(b.owner,'ev_filter') is not true or b.model is distinct from a.model then return true; end if;
 select * into d from scanner.band_log where bot=b.id and fid=a.fid and market=a.market and kick=a.kick;
 if not found or d.muted or d.model<>a.model or d.sig is distinct from scanner.ev_rules_signature(to_jsonb(b))
 or not exists(select from public.sc_picks p where p.bot=b.id and p.fid=a.fid and p.market=a.market
 and p.entry_kick=a.kick and p.eval_state='eligible' and p.profit is null and p.price=a.price
 and p.prob is not distinct from a.prob and p.ev is not distinct from a.ev
 and p.seen is not distinct from a.seen and p.book is not distinct from a.book) then return true; end if;
 if exists(select from scanner.bot_ev_filter ev where ev.bot=b.id and ev.enabled
  and ((d.passed & 1)=0 or (d.revisions->>'ev')::bigint is distinct from ev.revision)) then return true; end if;
 for c in select * from scanner.band_config where bot=b.id and enabled loop
  flag:=case c.dim when 'prob' then 2 else 4 end;
  if (d.passed & flag)=0 or (d.revisions->>c.dim)::bigint is distinct from c.revision then return true; end if;
 end loop;
 return false;
end $$;

-- Keep the deployed dispatcher's other branches, ownership and grants intact.
do $patch$
declare fn regprocedure:='public.sc_telegram(text,text,bigint,bigint,integer)'::regprocedure;
 src text:=pg_get_functiondef(fn); anchor text:='perform scanner.copilot_block_prematch();';
begin
 if split_part(src,anchor,2)='' or array_length(string_to_array(src,anchor),1)<>2
 or strpos(src,'scanner.ev_gate_observed(b,a)')=0 or strpos(src,'scanner.band_block')>0 then
 raise exception 'Revisar versión del despachador'; end if;
 execute replace(src,anchor,$gate$update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);
 perform scanner.copilot_block_prematch();$gate$);
end $patch$;

create function public.sc_bot_bands(target uuid,dim_name text default null,op text default 'get',
 turn_on boolean default null,minimum int default 30,profit_min numeric default 5,
 expected bigint default null,first_day date default null,last_day date default null,house text default null,
 signature text default null)
returns jsonb language plpgsql security definer set search_path='' set statement_timeout='30s' as $$
declare uid uuid:=scanner.verified_account(); b public.sc_bots; sig_now text;
 report jsonb; history jsonb; lim timestamptz; cfg jsonb; stats jsonb;
begin
 if uid is null or scanner.has_access(uid,'ev_filter') is not true then raise insufficient_privilege; end if;
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null;
 if not found then raise insufficient_privilege; end if;
 sig_now:=scanner.ev_rules_signature(to_jsonb(b));
 if op is distinct from 'get' then
  if op is null or op not in ('save','seed','clear') or dim_name is null or dim_name not in ('prob','odds')
   or minimum is null or minimum not between 30 and 5000 or profit_min is null or profit_min not between 0 and 100000000
   or (op='save' and turn_on is null) or signature is distinct from sig_now then
   raise exception 'Revisa los valores o vuelve a abrir el bot.'; end if;
  if dim_name='prob' and b.model='frequency_pure_v1' and (op='seed' or turn_on) then
   raise exception 'Frecuencia pura no calcula probabilidad.'; end if;
  if op='seed' then
   if first_day is null or last_day is null or first_day>last_day or last_day>(now() at time zone 'America/Mexico_City')::date
   or nullif(house,'') is distinct from b.bookmaker then raise exception 'Revisa fechas y casa del bot.'; end if;
   lim:=least(now(),(last_day+1)::timestamp at time zone 'America/Mexico_City');
   report:=public.sc_backtest_prices(target,first_day,last_day,house,0);
   if not coalesce(report ? 'house',false) or report->>'house' is distinct from b.bookmaker
    or report->>'model' is distinct from b.model or jsonb_array_length(report->'series') is distinct from (report->>'total')::int
    then raise exception 'Backtesting incompleto o incompatible.'; end if;
   history:=scanner.band_seed(report->'series',dim_name,lim);
   if history='[]' then raise exception 'Sin resultados confirmados para estos rangos.'; end if;
  end if;
  perform pg_advisory_xact_lock(712092);
  perform pg_advisory_xact_lock(712093);
  select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null for update;
  if not found or scanner.has_access(uid,'ev_filter') is not true or scanner.ev_rules_signature(to_jsonb(b)) is distinct from sig_now
   or expected is distinct from coalesce((select revision from scanner.band_config where bot=target and dim=dim_name),0)
   then raise exception 'Configuración modificada. Actualiza el bot.'; end if;
  if op='clear' then
   update scanner.band_config set seed=null,sig=null,cutoff=null,revision=revision+1 where bot=target and dim=dim_name;
  else
   insert into scanner.band_config as old(bot,dim,enabled,sample,floor_profit,sig,cutoff,seed)
   values(target,dim_name,op='seed' or turn_on,minimum,profit_min,case when op='seed' then sig_now end,lim,history)
   on conflict(bot,dim) do update set enabled=excluded.enabled,sample=minimum,floor_profit=profit_min,
   revision=old.revision+1,sig=coalesce(excluded.sig,old.sig),cutoff=coalesce(excluded.cutoff,old.cutoff),
   seed=coalesce(excluded.seed,old.seed);
  end if;
  update scanner.alerts a set state='expired' where a.bot=target and a.state='queued' and scanner.band_block(b,a);
 end if;
 select jsonb_object_agg(c.dim,jsonb_build_object('enabled',c.enabled,'revision',c.revision,'minimum',c.sample,
 'profit_min',c.floor_profit,'cutoff',c.cutoff,'valid',c.sig=sig_now,
 'ranges',(select jsonb_agg(to_jsonb(s) order by s.m,s.k) from scanner.band_stats(b,c) s)))
 into cfg from scanner.band_config c where c.bot=target;
 with data as (
 select l.*,case when p.eval_state='eligible' and p.profit<>0 and exists(
 select from public.sc_games g join scanner.bt_results t on t.fid=g.id and t.kick=g.kick and t.hg=g.hg and t.ag=g.ag
 where g.id=l.fid and g.kick=l.kick and g.status in ('FT','PEN','AET') and t.known_at>g.kick and t.known_at<=now())
 then p.profit*l.stake end net
 from scanner.band_log l join public.sc_picks p on p.bot=l.bot and p.fid=l.fid and p.market=l.market and p.entry_kick=l.kick
 where l.bot=target and l.model=b.model and l.sig=sig_now
 ), summary as (
 select market,mask,subset, count(*) total,count(*) filter(where (passed & subset)=subset) approved,
 count(*) filter(where muted and (passed & subset)=subset) muted_pass,
 count(net) filter(where (passed & subset)=subset) settled,
 sum(net) filter(where (passed & subset)=subset) profit,sum(net) filter(where (passed & subset)<>subset) rejected_profit
 from data cross join generate_series(0,7) subset where (mask & subset)=subset group by market,mask,subset)
 select jsonb_agg(to_jsonb(s) order by market,mask,subset) into stats from summary s;
 return jsonb_build_object('signature',sig_now,'config',coalesce(cfg,'{}'),'stats',coalesce(stats,'[]'));
end $$;
revoke all on function scanner.band_key(text,numeric,numeric),scanner.band_seed(jsonb,text,timestamptz),
 scanner.band_stats(public.sc_bots,scanner.band_config),scanner.band_capture(),scanner.band_block(public.sc_bots,scanner.alerts),
 public.sc_bot_bands(uuid,text,text,boolean,int,numeric,bigint,date,date,text,text) from public,anon,authenticated;
grant execute on function public.sc_bot_bands(uuid,text,text,boolean,int,numeric,bigint,date,date,text,text) to authenticated;
notify pgrst,'reload schema';
commit;
