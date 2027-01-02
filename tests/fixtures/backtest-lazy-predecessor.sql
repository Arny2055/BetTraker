-- Test-only synthetic predecessor of the current public Backtesting contract.
-- All tables, functions, roles, matches and accounts below are fabricated for CI.
-- The full public RPC body is mirrored so output parity includes every JSON key.
do $$ begin
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
end $$;
create schema scanner;
create table public.sc_bots(
 id uuid primary key, owner uuid not null, deleted_at timestamptz, model text not null,
 bookmaker text, leagues integer[] not null, markets text[] not null,
 frequency_rules jsonb not null default '{}', poisson_window integer not null,
 scan_mode text not null default 'hours', scan_hours integer[] not null default array[1],
 mode text not null default 'all', pmin numeric not null default 0, pmax numeric not null default 100,
 emin numeric not null default -100, emax numeric not null default 100, omin numeric not null default 1,
 omax numeric not null default 100, stake numeric not null default 1, stake_unit text not null default 'u'
);
create table public.sc_games(id integer primary key,lid integer,kick timestamptz,home text,away text,hg integer,ag integer,status text);
create table scanner.market_history(
 fid integer,lid integer,kick timestamptz,observed timestamptz,seen timestamptz,slot integer,
 market text,prob numeric,lo numeric,hi numeric,cnt integer,book text,price numeric,
 in_window boolean,home_n bigint,away_n bigint,frequency_snapshot jsonb,model text
);
create table scanner.r2_blocks(t timestamptz,model text,kick timestamptz,payload text,primary key(t,model,kick));
create table scanner.odds_checks(
 fid integer,kickoff timestamptz,finished timestamptz,error text,provider_checked timestamptz,
 provider_updated_at timestamptz,book_prices jsonb,model_snapshot jsonb,quotes jsonb,
 minutes_before integer,requested timestamptz,target timestamptz
);
create table scanner.bt_results(fid integer,kick timestamptz,hg integer,ag integer,known_at timestamptz,source text);
create function scanner.verified_account() returns uuid language sql stable
as $$ select nullif(current_setting('test.uid',true),'')::uuid $$;
create function scanner.has_access(account_id uuid, feature text) returns boolean language sql stable
as $$ select current_setting('test.access',true)='on' $$;
create function scanner.model_history_key(model text,w integer) returns text language sql immutable
as $$ select case when w=0 then model else model||':'||w end $$;
create function scanner.model_min_samples(w integer) returns integer language sql immutable
as $$ select 4 $$;
create function scanner.r2_require_market(p_start timestamptz,p_end timestamptz) returns void language plpgsql stable
as $$ begin return; end $$;
create function scanner.odds_source_usable(p_checked timestamptz,p_updated timestamptz,p_finished timestamptz,p_as_of timestamptz)
returns boolean language sql immutable as $$ select p_finished<=p_as_of and (p_updated is null or p_updated<=p_as_of) $$;
create function scanner.history_slot_match(hours integer[],slot integer,p_fid integer,p_kick timestamptz,p_seen timestamptz,p_observed timestamptz)
returns boolean language sql stable as $$ select slot=any(hours) $$;
create function scanner.frequency_pass_v2(rules jsonb,market text,snapshot jsonb) returns boolean
language sql immutable as $$ select coalesce(snapshot->>'allow'='yes' and snapshot->'nested'->>'x'='7',false) $$;
create function scanner.book_price(book_prices jsonb,quotes jsonb,book text,market text) returns numeric
language sql immutable as $$ select (book_prices->book->>market)::numeric $$;
create function scanner.bt_scope_status(b public.sc_bots) returns jsonb language sql stable
as $$ select jsonb_build_object('signature',md5(to_jsonb(b)::text),'permitted',true) $$;

create or replace function scanner.r2_history_for_kicks(
  p_model text,
  p_markets text[],
  p_kicks timestamptz[],
  p_include_freq boolean default false
) returns table(
  fid integer,
  lid integer,
  kick timestamptz,
  observed timestamptz,
  seen timestamptz,
  slot integer,
  market text,
  prob numeric,
  lo numeric,
  hi numeric,
  cnt integer,
  book text,
  price numeric,
  in_window boolean,
  home_n bigint,
  away_n bigint,
  frequency_snapshot jsonb
)
language plpgsql
stable
set search_path = ''
as $$
begin
  if to_regclass('scanner.r2_blocks') is null or coalesce(cardinality(p_kicks), 0) = 0 then
    return;
  end if;

  if coalesce(p_include_freq, false) then
    return query execute $q$
      select h.fid, h.lid, rb.kick, h.observed, h.seen, h.slot, h.market, h.prob,
             h.lo, h.hi, h.cnt, h.book, h.price, h.in_window, h.home_n, h.away_n,
             h.frequency_snapshot
      from scanner.r2_blocks rb
      cross join lateral json_to_recordset(rb.payload::json) as h(
        fid integer, lid integer, market text, price numeric, book text, seen timestamptz,
        prob numeric, lo numeric, hi numeric, cnt integer, observed timestamptz,
        slot integer, in_window boolean, home_n bigint, away_n bigint, frequency_snapshot jsonb
      )
      where rb.model = $1
        and rb.kick = any($3)
        and h.market = any($2)
        and h.seen <= h.observed
        and h.seen > h.observed - interval '6 hours'
        and h.observed < rb.kick
    $q$ using p_model, p_markets, p_kicks;
  else
    return query execute $q$
      select h.fid, h.lid, rb.kick, h.observed, h.seen, h.slot, h.market, h.prob,
             h.lo, h.hi, h.cnt, h.book, h.price, h.in_window, h.home_n, h.away_n,
             null::jsonb as frequency_snapshot
      from scanner.r2_blocks rb
      cross join lateral json_to_recordset(rb.payload::json) as h(
        fid integer, lid integer, market text, price numeric, book text, seen timestamptz,
        prob numeric, lo numeric, hi numeric, cnt integer, observed timestamptz,
        slot integer, in_window boolean, home_n bigint, away_n bigint
      )
      where rb.model = $1
        and rb.kick = any($3)
        and h.market = any($2)
        and h.seen <= h.observed
        and h.seen > h.observed - interval '6 hours'
        and h.observed < rb.kick
    $q$ using p_model, p_markets, p_kicks;
  end if;
end
$$;
revoke all on function scanner.r2_history_for_kicks(text, text[], timestamptz[], boolean) from public, anon, authenticated;

create or replace function scanner.archive_start_for(p_model text, p_house text default null)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  mh_min timestamptz;
  r2_min timestamptz;
begin
  if p_house is null then
    select min(h.observed) into mh_min
    from scanner.market_history h where h.model = p_model;
    if to_regclass('scanner.r2_blocks') is not null then
      execute $q$
        select min(h.observed)
        from scanner.r2_blocks b
        cross join lateral json_to_recordset(b.payload::json) h(observed timestamptz)
        where b.model = $1
      $q$ into r2_min using p_model;
    end if;
  else
    select min(h.observed) into mh_min
    from scanner.market_history h
    join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
    where h.model=p_model and (s.book_prices->p_house) ? h.market;
    if to_regclass('scanner.r2_blocks') is not null then
      execute $q$
        select min(h.observed)
        from scanner.r2_blocks b
        cross join lateral json_to_recordset(b.payload::json) h(
          fid integer, seen timestamptz, observed timestamptz, market text
        )
        where b.model=$1
          and exists (select 1 from scanner.odds_checks s
            where s.kickoff=b.kick and s.book_prices ? $2)
          and exists (select 1 from scanner.odds_checks s
            where s.fid=h.fid and s.kickoff=b.kick and s.finished=h.seen
              and (s.book_prices->$2) ? h.market)
      $q$ into r2_min using p_model,p_house;
    end if;
  end if;
  return least(mh_min,r2_min);
end
$$;
revoke all on function scanner.archive_start_for(text, text) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '25s'
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then raise exception 'Bot no disponible';end if;
can_frequency:=scanner.has_access(b.owner,'frequency');can_consensus:=scanner.has_access(b.owner,'consensus');can_comparisons:=scanner.has_access(b.owner,'comparisons');can_yield:=scanner.has_access(b.owner,'yield_filter');can_leagues:=scanner.has_access(b.owner,'league_profit');
if (b.model='consensus_v1' and not can_consensus) or ((b.model in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules<>'{}'::jsonb) and not can_frequency) then raise exception 'Esta estrategia requiere un permiso activo. Edita el bot o solicita acceso.' using errcode='42501';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
perform scanner.r2_require_market(start_at,end_at);
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), game_kicks as materialized (
select coalesce(array_agg(distinct kick),'{}'::timestamptz[]) as kicks from games
), r2_rows as materialized (
select * from scanner.r2_history_for_kicks(scanner.model_history_key(b.model,b.poisson_window),b.markets,(select kicks from game_kicks),can_frequency or b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb)
), history_src as (
select h.fid,h.lid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.in_window,h.home_n,h.away_n,h.frequency_snapshot,h.model
from games g join scanner.market_history h on h.fid=g.id and h.kick=g.kick and h.lid=g.lid and h.model=scanner.model_history_key(b.model,b.poisson_window) and h.market=any(b.markets)
where h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
union all
select r.fid,r.lid,r.kick,r.observed,r.seen,r.slot,r.market,r.prob,r.lo,r.hi,r.cnt,r.book,r.price,r.in_window,r.home_n,r.away_n,r.frequency_snapshot,scanner.model_history_key(b.model,b.poisson_window) as model
from r2_rows r join games g on g.id=r.fid and g.lid=r.lid and g.kick=r.kick
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from history_src h
where h.model=scanner.model_history_key(b.model,b.poisson_window) and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and exists(select 1 from scanner.odds_checks captured where captured.fid=h.fid and captured.kickoff=h.kick and captured.finished=h.seen and captured.error is null and scanner.odds_source_usable(captured.provider_checked,captured.provider_updated_at,captured.finished,h.observed))
and (not (coalesce(b.frequency_rules,'{}'::jsonb) ? h.market) or scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot))
and (h.model='frequency_pure_v1' and h.frequency_snapshot->>'version'='2' or ((case when b.poisson_window=0 then h.home_n>=scanner.model_min_samples(0) and h.away_n>=scanner.model_min_samples(0)
        else h.home_n=b.poisson_window and h.away_n=b.poisson_window end) or (b.model<>'table_poisson_v1' and b.poisson_window=0 and h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and scanner.history_slot_match(b.scan_hours,h.slot,h.fid,h.kick,h.seen,h.observed)))
), priced as (
select * from observations where house is null
union all
select o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric,o.frequency_snapshot
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), chosen as (
select distinct on (fid,market) * from candidates
where (b.model='frequency_pure_v1' or (prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax)) and price between b.omin and b.omax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed,seen desc,book,price desc
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,case when can_frequency then r.frequency_snapshot end as frequency_snapshot,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
close.price close_price,100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null and scanner.odds_source_usable(c.provider_checked,c.provider_updated_at,c.finished,c.finished) and (c.provider_updated_at is null or c.provider_updated_at<=r.kick)
left join lateral (select scanner.book_price(c.book_prices,c.quotes,r.book,r.market) price) close on close.price>1
)
select jsonb_build_object(
'model',b.model,'poisson_window',b.poisson_window,'frequency_rules',b.frequency_rules,'house',house,'archive_start',scanner.archive_start_for(scanner.model_history_key(b.model,b.poisson_window),house),
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
-- Aggregate across all simulated results, before the page limit.
'premium_report',can_comparisons, 'allow_yield',can_yield, 'allow_league_profit',can_leagues, 'allow_frequency',can_frequency, 'allow_consensus',can_consensus,
'series',coalesce((select jsonb_agg(jsonb_build_array(
 r.fid,g.lid,r.market,r.profit,r.prob,extract(epoch from r.kick),extract(epoch from r.observed),
 case when can_yield or scanner.has_access(b.owner,'ev_filter') then extract(epoch from t.known_at) end,
 case when can_yield or scanner.has_access(b.owner,'ev_filter') then t.source end,
 case when can_comparisons or scanner.has_access(b.owner,'ev_filter') then jsonb_build_array(r.price,r.ev,r.book) end
 ) order by r.kick,r.fid,r.market)
 from results r join games g on r.fid=g.id left join scanner.bt_results t on t.fid=g.id and t.kick=r.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>r.kick),'[]'::jsonb),
'selection_stats',coalesce((
 select jsonb_agg(jsonb_build_object(
 'market',s.market,'total',s.total,'wins',s.wins,'losses',s.total-s.wins,
 'net',s.net,'roi',s.roi,'clv',s.clv,'clv_n',s.clv_n,
 'covered',(select count(distinct cand.fid) from candidates cand where cand.market=s.market)
 ) order by s.position)
 from (
 select m.market,m.position,count(r.fid) total,count(r.fid) filter(where r.profit>0) wins,
 coalesce(sum(r.profit),0)*b.stake net,round(avg(r.profit)*100,4) roi,
 round(avg(r.clv),4) clv,count(r.clv) clv_n
 from (select u.market,min(u.position) position from unnest(b.markets) with ordinality u(market,position) group by u.market) m
 left join results r on r.market=m.market
 group by m.market,m.position
 ) s
),'[]'::jsonb),
'rows',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object('movement',(select jsonb_agg(jsonb_build_object('mins',s.minutes_before,'price',v.price,'at',s.finished) order by s.finished)
from scanner.odds_checks s cross join lateral (select scanner.book_price(s.book_prices,s.quotes,p.book,p.market) price) v
where s.fid=p.fid and s.kickoff=p.kick and s.finished<p.kick and s.error is null and scanner.odds_source_usable(s.provider_checked,s.provider_updated_at,s.finished,s.finished) and v.price>1)) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;
return output;
end$function$;

revoke all on function public.sc_backtest_prices(uuid,date,date,text,integer) from public,anon;
grant execute on function public.sc_backtest_prices(uuid,date,date,text,integer) to authenticated;
