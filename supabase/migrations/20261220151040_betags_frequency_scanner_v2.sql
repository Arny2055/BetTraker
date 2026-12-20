alter table public.sc_bots drop constraint sc_bots_model_check;
alter table public.sc_bots add constraint sc_bots_model_check check(model in ('geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1','frequency_pure_v1','frequency_bayes_v1'));
alter table scanner.market_history alter column prob drop not null;
CREATE OR REPLACE FUNCTION scanner.scan()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
perform pg_advisory_xact_lock(712092);
update public.sc_picks p set profit=case when g.status in ('CANC','ABD','AWD','WO') then 0 when (case p.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then price-1 else -1 end
from public.sc_games g where g.id=p.fid and p.profit is null and ((g.status in ('FT','PEN','AET') and hg is not null and ag is not null) or g.status in ('CANC','ABD','AWD','WO'));

with fresh_checks as (
update scanner.odds_checks c set evaluated_at=now()
where c.evaluated_at is null and c.finished<=now() and c.error is null
and c.minutes_before in (2880,1440,720,360,180,60)
and c.target<=now() and c.target>=now()-interval '10 minutes'
and c.requested>=c.target and c.finished>=c.requested
returning c.fid,c.kickoff,c.minutes_before,c.finished
), boards as materialized (
select id,lid,kick,probs,force_probs,maher_probs,maher_home_n,maher_away_n,dixon_probs,dixon_home_n,dixon_away_n,dixon_rho,dixon_trained_at,cmp_probs,cmp_home_n,cmp_away_n,cmp_nu,cmp_trained_at,cmp_source_maher_at,consensus_probs,consensus_weights,consensus_trained_at,hn,an from public.sc_board where kick>now() and kick<=now()+interval '48 hours' and status='NS'
), quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,m.engine,(m.pr->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family,c.frequency_snapshot
from boards g join public.sc_prices p on p.fid=g.id
left join lateral (select s.frequency_snapshot from scanner.odds_checks s where s.fid=g.id and s.kickoff=g.kick and s.finished=p.seen and s.error is null and s.frequency_snapshot is not null limit 1) c on true
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs),('consensus_v1',g.consensus_probs),('frequency_pure_v1',case when c.frequency_snapshot is not null then '{}'::jsonb end),('frequency_bayes_v1',scanner.frequency_bayes_v1(c.frequency_snapshot))) m(engine,pr)
where p.seen>now()-interval '6 hours' and m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))),
selected_houses as materialized (
select distinct bookmaker from public.sc_bots where active and deleted_at is null and bookmaker is not null
), house_quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,b.bookmaker as book,c.finished as seen,m.engine,(m.pr->>p.market)::numeric prob,
case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end family,c.frequency_snapshot,b.bookmaker as selected_house
from boards g cross join lateral (
 select s.finished,s.book_prices,s.frequency_snapshot from scanner.odds_checks s
 where s.fid=g.id and s.kickoff=g.kick and s.error is null and s.finished>now()-interval '6 hours' and s.finished<=now()
 order by s.finished desc,s.minutes_before asc limit 1
) c
cross join selected_houses b
cross join lateral (select key as market,value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
 where key in ('1','X','2','O','U','Y','N') and value::numeric>1) p
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs),('consensus_v1',g.consensus_probs),('frequency_pure_v1',case when c.frequency_snapshot is not null then '{}'::jsonb end),('frequency_bayes_v1',scanner.frequency_bayes_v1(c.frequency_snapshot))) m(engine,pr)
where m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes as (
select q.*,null::text as selected_house from quotes q
union all
select * from house_quotes
), ranked as(
select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev
from all_quotes window w as(partition by id,family,engine,selected_house))
, history_write as (
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,home_n,away_n,frequency_snapshot)
select r.id,r.lid,r.kick,r.market,r.price,r.book,r.seen,r.prob,r.lo,r.hi,r.cnt,now(),c.minutes_before,
r.kick between now()+interval '5 minutes' and now()+interval '24 hours',r.engine,case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'home_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'away_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end,r.frequency_snapshot
from ranked r join boards src on src.id=r.id left join fresh_checks c on c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
left join lateral (select h.* from scanner.market_history h where h.fid=r.id and h.kick=r.kick and h.market=r.market and h.model=r.engine order by h.observed desc limit 1) prev on true
where r.selected_house is null and r.seen<=now() and (prev.fid is null or c.fid is not null or
(prev.seen,prev.price,prev.book,prev.prob,prev.lo,prev.hi,prev.cnt,prev.frequency_snapshot,prev.in_window)
is distinct from (r.seen,r.price,r.book,r.prob,r.lo,r.hi,r.cnt,r.frequency_snapshot,r.kick between now()+interval '5 minutes' and now()+interval '24 hours'))
on conflict do nothing
), eligible as materialized (
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,to_jsonb(b)-'owner'-array['freq_over_min','freq_over_max','freq_under_min','freq_under_max','freq_yes_min','freq_yes_max','freq_no_min','freq_no_max']::text[] ||jsonb_build_object('home_n',case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'home_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,'away_n',case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'away_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end) || case when r.engine='consensus_v1' then jsonb_build_object('weights',src.consensus_weights,'trained_at',src.consensus_trained_at) when r.engine='cmp_poisson_v1' then jsonb_build_object('nu',src.cmp_nu,'trained_at',src.cmp_trained_at,'source_maher_at',src.cmp_source_maher_at) when r.engine='dixon_coles_poisson_v1' then jsonb_build_object('rho',src.dixon_rho,'trained_at',src.dixon_trained_at) else '{}'::jsonb end || case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules ? r.market then jsonb_build_object('frequency_snapshot',r.frequency_snapshot) else '{}'::jsonb end as rules,b.owner,b.telegram_muted,r.kick,r.engine from ranked r join boards src on src.id=r.id join public.sc_bots b on b.active and b.deleted_at is null and b.bookmaker is not distinct from r.selected_house and b.model=r.engine and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and (r.engine='frequency_pure_v1' or (prob*100 between pmin and pmax and ev between emin and emax)) and price between omin and omax
and scanner.frequency_pass_v2(b.frequency_rules,r.market,r.frequency_snapshot)
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode in ('min','both') and price=lo) or (mode in ('max','both') and price=hi))))
), recorded as (
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules)
select bot,fid,market,price,book,prob,ev,seen,rules from eligible on conflict do nothing returning bot,fid,market
)
insert into scanner.alerts(bot,fid,market,price,book,prob,ev,seen,kick,model)
select e.bot,e.fid,e.market,e.price,e.book,e.prob,e.ev,e.seen,e.kick,e.engine from eligible e
join recorded new_pick using(bot,fid,market)
join scanner.telegram_links s on s.account_id=e.owner
where not e.telegram_muted and not exists (
 select from public.sc_picks p where p.bot=e.bot and p.fid=e.fid and p.market=e.market
 and p.rules->>'telegram_muted'='true'
)
on conflict do nothing;
end$function$
;
CREATE OR REPLACE FUNCTION public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then raise exception 'Bot no disponible';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot)
and (h.model='frequency_pure_v1' and h.frequency_snapshot->>'version'='2' or ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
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
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,r.frequency_snapshot,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
close.price close_price,100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null
left join lateral (select scanner.book_price(c.book_prices,c.quotes,r.book,r.market) price) close on close.price>1
)
select jsonb_build_object(
'model',b.model,'frequency_rules',b.frequency_rules,'house',house,'archive_start',case when house is null then (select min(observed) from scanner.market_history where model=b.model) else (select min(h.observed) from scanner.market_history h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end,
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
-- Aggregate across all simulated results, before the page limit.
'premium_report',b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d',
'series',coalesce((select jsonb_agg(jsonb_build_array(
 r.fid,g.lid,r.market,r.profit,r.prob,extract(epoch from r.kick),extract(epoch from r.observed),
 case when b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d' then extract(epoch from t.known_at) end,
 case when b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d' then t.source end,
 case when b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d' then jsonb_build_array(r.price,r.ev,r.book) end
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
where s.fid=p.fid and s.kickoff=p.kick and s.finished<p.kick and s.error is null and v.price>1)) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
return output;
end$function$
;
CREATE OR REPLACE FUNCTION public.sc_telegram(token text, action text, item bigint, mid bigint, delay integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare payload jsonb;
begin
if token is null or token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
if action='auth' then return 'true'::jsonb;end if;
perform pg_advisory_xact_lock(712093);
if action='claim' then
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and b.auto_mute and scanner.yield_silent(b,g.lid,a.model);

if exists(select from scanner.alerts where state='sending') then return null;end if;
select jsonb_build_object('recipient',s.chat_id::text,'id',a.id,'model',a.model,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active and not b.telegram_muted
join scanner.telegram_links s on s.account_id=b.owner
join public.sc_games g on g.id=a.fid and g.kick=a.kick and g.status='NS'
join public.sc_leagues l on l.id=g.lid and l.active
where a.state='queued' and a.due<=now()
-- Keep recording every pick, but avoid hammering a recipient who has returned 403.
and not exists (
 select 1 from scanner.alerts f join public.sc_bots fb on fb.id=f.bot
 where fb.owner=b.owner and f.state='failed' and f.last_error_code=403
 and f.original_signal->>'recipient'=s.chat_id::text
 and f.due>now()-interval '10 minutes' and f.due>=s.linked_at
 and not exists(select 1 from scanner.alerts ok join public.sc_bots ob on ob.id=ok.bot
 where ob.owner=b.owner and ok.state='sent' and ok.sent_at>f.due and ok.original_signal->>'recipient'=s.chat_id::text)
)
and exists(select 1 from public.sc_picks p where p.bot=a.bot and p.fid=a.fid and p.market=a.market and
 (a.model='frequency_pure_v1' and p.rules->'frequency_rules' ? a.market and scanner.frequency_pass_v2(p.rules->'frequency_rules',a.market,p.rules->'frequency_snapshot') or (p.rules->>'home_n')::numeric>=4 and (p.rules->>'away_n')::numeric>=4 or
  (p.rules->>'home_n' is null and p.rules->>'away_n' is null and exists(
    select 1 from scanner.odds_checks c where c.fid=a.fid and c.kickoff=a.kick and c.finished=a.seen
    and c.error is null and (c.model_snapshot->>'home_n')::numeric>=4 and (c.model_snapshot->>'away_n')::numeric>=4)))) and a.kick>now() and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
order by a.kick,a.id limit 1;
if payload is not null then
update scanner.alerts set original_signal=payload,state='sending',attempts=attempts+1,due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
end if;
return payload;
elsif action='claim_result' then
 select v.body into payload from scanner.pending_results v order by v.id limit 1;
 if payload is not null then
 update scanner.alerts set result_attempts=result_attempts+1,result_due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
 end if;
 return payload;
elsif action in ('edited','edit_retry','edit_failed') then
 update scanner.alerts set
 result_at=case when action='edited' then now() end,
 result_failed=action='edit_failed' or (action='edit_retry' and result_attempts>=10),
 result_due=now()+make_interval(secs=>greatest(30,delay))
 where id=item and message_id=mid and state='sent' and result_at is null;
elsif action='sent' and mid>0 then
update scanner.alerts set state='sent',message_id=mid,sent_at=now(),last_error_code=null where id=item and state='sending';
elsif action in ('unknown','retry','expired','failed') then
update scanner.alerts set state=case when action='retry' and exists(select from public.sc_bots b where b.id=bot and b.telegram_muted) then 'expired' when action='retry' and attempts<4 then 'queued' when action='retry' then 'failed' else action end,last_error_code=case when action in ('retry','failed') and mid between 100 and 599 then mid::integer else last_error_code end,due=now()+make_interval(secs=>greatest(1,delay)) where id=item and state='sending';
else raise exception 'Bad status';end if;
return null;
end$function$
;
grant insert(frequency_rules),update(frequency_rules) on public.sc_bots to authenticated;
