alter table scanner.odds_checks add column if not exists provider_checked boolean not null default false, add column if not exists provider_updated_at timestamptz;
create or replace function scanner.odds_provider_timestamp(data jsonb) returns timestamptz
language plpgsql immutable set search_path='' as $$
declare v text:=data->>'provider_at'; t timestamptz;
begin
 if data->>'provider_checked' is distinct from 'true' or v is null or v !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$' then return null; end if;
 begin t:=v::timestamptz; exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then return null; end;
 return t;
end $$;
create or replace function scanner.odds_source_usable(checked boolean, source_at timestamptz, captured_at timestamptz, reference_at timestamptz) returns boolean
language sql immutable set search_path='' as $$
select coalesce(captured_at<=reference_at and captured_at>reference_at-interval '6 hours' and (
 not coalesce(checked,false) or (source_at is not null and source_at<=captured_at+interval '1 minute' and source_at>reference_at-interval '6 hours')
),false)
$$;
revoke all on function scanner.odds_provider_timestamp(jsonb) from public,anon,authenticated;
revoke all on function scanner.odds_source_usable(boolean,timestamptz,timestamptz,timestamptz) from public,anon,authenticated;
do $patch$ declare ddl text:=pg_get_functiondef('public.sc_sync(text,text,jsonb)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$and pick.close_kick is null;$old$,'')))/length($old$and pick.close_kick is null;$old$)<>1 then raise exception 'Unexpected function version: public.sc_sync(text,text,jsonb)'; end if;
execute replace(ddl,$old$and pick.close_kick is null;$old$,$new$and pick.close_kick is null
and scanner.odds_source_usable(coalesce(data->>'provider_checked'='true',false),scanner.odds_provider_timestamp(data),now(),now())
and (scanner.odds_provider_timestamp(data) is null or scanner.odds_provider_timestamp(data)<=slot.kickoff);$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('public.sc_sync(text,text,jsonb)'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$set finished=now(),error=null,quotes=data->'rows',book_prices=data->'books'$old$,'')))/length($old$set finished=now(),error=null,quotes=data->'rows',book_prices=data->'books'$old$)<>1 then raise exception 'Unexpected function version: public.sc_sync(text,text,jsonb)'; end if;
execute replace(ddl,$old$set finished=now(),error=null,quotes=data->'rows',book_prices=data->'books'$old$,$new$set finished=now(),error=null,quotes=data->'rows',book_prices=data->'books',provider_checked=coalesce(data->>'provider_checked'='true',false),provider_updated_at=scanner.odds_provider_timestamp(data)$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('scanner.scan()'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$s.error is null and scanner.book_price(s.book_prices,s.quotes,p.book,p.market)=p.price$old$,'')))/length($old$s.error is null and scanner.book_price(s.book_prices,s.quotes,p.book,p.market)=p.price$old$)<>1 then raise exception 'Unexpected function version: scanner.scan()'; end if;
execute replace(ddl,$old$s.error is null and scanner.book_price(s.book_prices,s.quotes,p.book,p.market)=p.price$old$,$new$s.error is null and scanner.odds_source_usable(s.provider_checked,s.provider_updated_at,s.finished,now()) and scanner.book_price(s.book_prices,s.quotes,p.book,p.market)=p.price$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('scanner.scan()'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$select s.finished,s.book_prices,s.frequency_snapshot from scanner.odds_checks s$old$,'')))/length($old$select s.finished,s.book_prices,s.frequency_snapshot from scanner.odds_checks s$old$)<>1 then raise exception 'Unexpected function version: scanner.scan()'; end if;
execute replace(ddl,$old$select s.finished,s.book_prices,s.frequency_snapshot from scanner.odds_checks s$old$,$new$select s.finished,s.book_prices,s.frequency_snapshot,s.provider_checked,s.provider_updated_at from scanner.odds_checks s$new$); end $patch$;
do $patch$ declare ddl text:=pg_get_functiondef('scanner.scan()'::regprocedure); begin
if (length(ddl)-length(replace(ddl,$old$where m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes$old$,'')))/length($old$where m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes$old$)<>1 then raise exception 'Unexpected function version: scanner.scan()'; end if;
execute replace(ddl,$old$where m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes$old$,$new$where scanner.odds_source_usable(c.provider_checked,c.provider_updated_at,c.finished,now()) and m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes$new$); end $patch$;

create or replace function scanner.pre_quote_quality(target integer) returns jsonb
language sql stable set search_path='' as $$
with game as materialized (
 select g.id,g.kick from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
 where g.id=target and g.status='NS' and g.kick>now()
), latest as materialized (
 select s.* from game g join lateral (
 select c.* from scanner.odds_checks c where c.fid=g.id and c.kickoff=g.kick and c.finished is not null and c.error is null and c.quotes is not null
 order by c.finished desc limit 1
 ) s on true
), family(market,family,n) as (
 values ('1','1X2',3),('X','1X2',3),('2','1X2',3),('O','OU',2),('U','OU',2),('Y','BTTS',2),('N','BTTS',2)
), offers as materialized (
 select b.key book,f.market,f.family,f.n,p.value::numeric price
 from latest l cross join lateral jsonb_each(coalesce(l.book_prices,'{}')) b cross join lateral jsonb_each_text(b.value) p
 join family f on f.market=p.key
 where p.value::numeric>1
), totals as (
 select book,family,sum(1/price) implied_total from offers group by book,family,n having count(*)=n
), fair as (
 select o.market,o.family,count(*) complete_books,avg((1/o.price)/t.implied_total) fair_probability,
 percentile_cont(0.5) within group (order by t.implied_total-1) median_margin
 from offers o join totals t using(book,family) group by o.market,o.family
), offer_stats as (
 select market,count(*) book_count,min(price) min_price,max(price) max_price,percentile_cont(0.5) within group (order by price) median_price
 from offers group by market
), quote_status as (
 select p.market,p.price,p.book,p.seen,
 case when s.finished is null or not s.provider_checked then 'unverified'
 when s.provider_updated_at is null or s.provider_updated_at>s.finished+interval '1 minute' then 'unknown'
 when not scanner.odds_source_usable(s.provider_checked,s.provider_updated_at,s.finished,now()) then 'stale'
 else 'fresh' end status,s.provider_updated_at
 from game g join public.sc_prices p on p.fid=g.id
 left join lateral (select c.finished,c.provider_checked,c.provider_updated_at from scanner.odds_checks c where c.fid=g.id and c.kickoff=g.kick and c.finished=p.seen and c.error is null and scanner.book_price(c.book_prices,c.quotes,p.book,p.market)=p.price limit 1) s on true
), market_data as (
 select f.market, jsonb_build_object(
 'books',coalesce(a.book_count,0),'complete_books',coalesce(fa.complete_books,0),'fair_prob',round(fa.fair_probability,6),'margin',round(fa.median_margin::numeric,6),
 'min_price',a.min_price,'max_price',a.max_price,'median_price',round(a.median_price::numeric,3),
 'quote_status',q.status,'quote_seen',q.seen,'quote_source',q.provider_updated_at,'quote_book',q.book,'quote_price',q.price,
 'previous_price',prev.price,'previous_capture',prev.finished,
 'change_pct',case when prev.price>1 then round(100*(q.price/prev.price-1),2) end
 ) payload
 from family f left join offer_stats a using(market) left join fair fa using(market)
 left join quote_status q using(market)
 left join game g on true
 left join lateral (
 select c.finished,scanner.book_price(c.book_prices,c.quotes,q.book,q.market) price
 from scanner.odds_checks c
 where c.fid=g.id and c.kickoff=g.kick and c.finished<q.seen and c.error is null
 and scanner.book_price(c.book_prices,c.quotes,q.book,q.market)>1
 and scanner.book_price(c.book_prices,c.quotes,q.book,q.market)<>q.price
 and scanner.odds_source_usable(c.provider_checked,c.provider_updated_at,c.finished,c.finished)
 order by c.finished desc limit 1
 ) prev on true
)
select jsonb_build_object('fixture',g.id,'kickoff',g.kick,'captured_at',l.finished,'provider_at',l.provider_updated_at,
'status',case when l.finished is null then 'missing' when not l.provider_checked then 'unverified' when l.provider_updated_at is null or l.provider_updated_at>l.finished+interval '1 minute' then 'unknown' when scanner.odds_source_usable(l.provider_checked,l.provider_updated_at,l.finished,now()) then 'fresh' else 'stale' end,
'bookmakers',(select count(distinct book) from offers),'markets_found',(select count(distinct market) from offers),
'markets',(select jsonb_object_agg(market,payload) from market_data))
from game g left join latest l on true
$$;
revoke all on function scanner.pre_quote_quality(integer) from public,anon,authenticated;
create or replace function public.sc_pre_quote_quality(target integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if scanner.verified_account() is null then raise exception 'Denied' using errcode='42501'; end if;
 return scanner.pre_quote_quality(target);
end $$;
revoke all on function public.sc_pre_quote_quality(integer) from public,anon;
grant execute on function public.sc_pre_quote_quality(integer) to authenticated;
