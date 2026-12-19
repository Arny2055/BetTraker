-- Append CMP columns to existing board, leaving all four original model expressions intact.
CREATE OR REPLACE VIEW public.sc_board WITH (security_invoker=true) AS  WITH league_stats AS MATERIALIZED (
         SELECT sc_form.lid,
            sc_form.season,
            jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) FILTER (WHERE sc_form.side = 'H'::text) AS home_stats,
            jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) FILTER (WHERE sc_form.side = 'A'::text) AS away_stats,
            sum(sc_form.gf * sc_form.n::numeric) FILTER (WHERE sc_form.side = 'H'::text) / NULLIF(sum(sc_form.n) FILTER (WHERE sc_form.side = 'H'::text), 0::numeric) AS mu_home,
            sum(sc_form.gc * sc_form.n::numeric) FILTER (WHERE sc_form.side = 'H'::text) / NULLIF(sum(sc_form.n) FILTER (WHERE sc_form.side = 'H'::text), 0::numeric) AS mu_away
           FROM sc_form
          GROUP BY sc_form.lid, sc_form.season
        )
 SELECT g.id,
    g.lid,
    g.season,
    g.kick,
    g.status,
    g.h,
    g.a,
    g.home,
    g.away,
    g.hg,
    g.ag,
    hh.n AS hn,
    aa.n AS an,
    z.x,
    z.y,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.x, z.y)
            ELSE NULL::jsonb
        END AS probs,
    ( SELECT jsonb_object_agg(sc_prices.market, jsonb_build_array(sc_prices.price, sc_prices.book, sc_prices.seen)) AS jsonb_object_agg
           FROM sc_prices
          WHERE sc_prices.fid = g.id) AS prices,
    z.fx AS force_home,
    z.fy AS force_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.fx, z.fy)
            ELSE NULL::jsonb
        END AS force_probs,
    lg.mu_home,
    lg.mu_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.home_lambda
            ELSE NULL::double precision
        END AS maher_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.away_lambda
            ELSE NULL::double precision
        END AS maher_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN mp.probs
            ELSE NULL::jsonb
        END AS maher_probs,
    mp.home_n AS maher_home_n,
    mp.away_n AS maher_away_n,
    mp.trained_at AS maher_trained_at,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick THEN dp.home_lambda
            ELSE NULL::double precision
        END AS dixon_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick THEN dp.away_lambda
            ELSE NULL::double precision
        END AS dixon_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND dp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN dp.probs
            ELSE NULL::jsonb
        END AS dixon_probs,
    dp.home_n AS dixon_home_n,
    dp.away_n AS dixon_away_n,
    dp.rho AS dixon_rho,
    dp.trained_at AS dixon_trained_at,
    dp.source_maher_at AS dixon_source_maher_at,
    CASE WHEN g.status='NS' AND g.kick>now() AND cp.trained_at<g.kick THEN cp.home_mean END AS cmp_home,
    CASE WHEN g.status='NS' AND g.kick>now() AND cp.trained_at<g.kick THEN cp.away_mean END AS cmp_away,
    CASE WHEN g.status='NS' AND g.kick>now() AND cp.trained_at<g.kick AND hh.n>=4 AND aa.n>=4 THEN cp.probs END AS cmp_probs,
    cp.home_n AS cmp_home_n, cp.away_n AS cmp_away_n, cp.nu AS cmp_nu,
    cp.trained_at AS cmp_trained_at, cp.source_maher_at AS cmp_source_maher_at
   FROM sc_games g
     JOIN sc_leagues l ON l.id = g.lid AND l.season = g.season AND l.active
     LEFT JOIN league_stats lg ON lg.lid = g.lid AND lg.season = g.season
     CROSS JOIN LATERAL ( SELECT ((lg.home_stats -> g.h::text) ->> 0)::bigint AS n,
            ((lg.home_stats -> g.h::text) ->> 1)::numeric AS gf,
            ((lg.home_stats -> g.h::text) ->> 2)::numeric AS gc) hh
     CROSS JOIN LATERAL ( SELECT ((lg.away_stats -> g.a::text) ->> 0)::bigint AS n,
            ((lg.away_stats -> g.a::text) ->> 1)::numeric AS gf,
            ((lg.away_stats -> g.a::text) ->> 2)::numeric AS gc) aa
     CROSS JOIN LATERAL ( SELECT sqrt(hh.gf * aa.gc)::double precision AS x,
            sqrt(aa.gf * hh.gc)::double precision AS y,
            (hh.gf * aa.gc / NULLIF(lg.mu_home, 0::numeric))::double precision AS fx,
            (aa.gf * hh.gc / NULLIF(lg.mu_away, 0::numeric))::double precision AS fy) z
     LEFT JOIN sc_maher_predictions mp ON mp.lid = g.lid AND mp.season = g.season AND mp.h = g.h AND mp.a = g.a
     LEFT JOIN public.sc_dixon_predictions dp ON dp.lid = g.lid AND dp.season = g.season AND dp.h = g.h AND dp.a = g.a
     LEFT JOIN public.sc_cmp_predictions cp ON cp.lid=g.lid AND cp.season=g.season AND cp.h=g.h AND cp.a=g.a AND cp.source_maher_at=mp.trained_at;
CREATE OR REPLACE FUNCTION scanner.freeze_model()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
if new.kickoff>now() then
select b.probs,jsonb_build_object('engine','geo_poisson_v1','at',now(),'home_lambda',b.x,'away_lambda',b.y,'home_n',b.hn,'away_n',b.an,'home',b.h,'away',b.a,'lid',b.lid,'season',b.season,'force_poisson_v1',jsonb_build_object('home_lambda',b.force_home,'away_lambda',b.force_away,'mu_home',b.mu_home,'mu_away',b.mu_away,'probabilities',b.force_probs),'maher_poisson_v1',jsonb_build_object('home_lambda',b.maher_home,'away_lambda',b.maher_away,'home_n',b.maher_home_n,'away_n',b.maher_away_n,'trained_at',b.maher_trained_at,'probabilities',b.maher_probs),'dixon_coles_poisson_v1',jsonb_build_object('home_lambda',b.dixon_home,'away_lambda',b.dixon_away,'home_n',b.dixon_home_n,'away_n',b.dixon_away_n,'rho',b.dixon_rho,'trained_at',b.dixon_trained_at,'source_maher_at',b.dixon_source_maher_at,'probabilities',b.dixon_probs),'cmp_poisson_v1',jsonb_build_object('home_mean',b.cmp_home,'away_mean',b.cmp_away,'home_n',b.cmp_home_n,'away_n',b.cmp_away_n,'nu',b.cmp_nu,'trained_at',b.cmp_trained_at,'source_maher_at',b.cmp_source_maher_at,'probabilities',b.cmp_probs))
into new.probabilities,new.model_snapshot
from public.sc_board b where b.id=new.fid and b.status='NS' and b.kick=new.kickoff;
end if;
return new;
end$function$
;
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
select id,lid,kick,probs,force_probs,maher_probs,maher_home_n,maher_away_n,dixon_probs,dixon_home_n,dixon_away_n,dixon_rho,dixon_trained_at,cmp_probs,cmp_home_n,cmp_away_n,cmp_nu,cmp_trained_at,cmp_source_maher_at,hn,an from public.sc_board where kick>now() and kick<=now()+interval '48 hours' and status='NS' and hn>=4 and an>=4
), quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,m.engine,(m.pr->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family
from boards g join public.sc_prices p on p.fid=g.id
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs)) m(engine,pr)
where p.seen>now()-interval '6 hours' and m.pr is not null),
selected_houses as materialized (
select distinct bookmaker from public.sc_bots where active and deleted_at is null and bookmaker is not null
), house_quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,b.bookmaker as book,c.finished as seen,m.engine,(m.pr->>p.market)::numeric prob,
case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end family,b.bookmaker as selected_house
from boards g cross join lateral (
 select s.finished,s.book_prices from scanner.odds_checks s
 where s.fid=g.id and s.kickoff=g.kick and s.error is null and s.finished>now()-interval '6 hours' and s.finished<=now()
 order by s.finished desc,s.minutes_before asc limit 1
) c
cross join selected_houses b
cross join lateral (select key as market,value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
 where key in ('1','X','2','O','U','Y','N') and value::numeric>1) p
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs)) m(engine,pr)
where m.pr is not null
), all_quotes as (
select q.*,null::text as selected_house from quotes q
union all
select * from house_quotes
), ranked as(
select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev
from all_quotes window w as(partition by id,family,engine,selected_house))
, history_write as (
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,home_n,away_n)
select r.id,r.lid,r.kick,r.market,r.price,r.book,r.seen,r.prob,r.lo,r.hi,r.cnt,now(),c.minutes_before,
r.kick between now()+interval '5 minutes' and now()+interval '24 hours',r.engine,case when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,case when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end
from ranked r join boards src on src.id=r.id left join fresh_checks c on c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
left join lateral (select h.* from scanner.market_history h where h.fid=r.id and h.kick=r.kick and h.market=r.market and h.model=r.engine order by h.observed desc limit 1) prev on true
where r.selected_house is null and r.seen<=now() and (prev.fid is null or c.fid is not null or
(prev.seen,prev.price,prev.book,prev.prob,prev.lo,prev.hi,prev.cnt,prev.in_window)
is distinct from (r.seen,r.price,r.book,r.prob,r.lo,r.hi,r.cnt,r.kick between now()+interval '5 minutes' and now()+interval '24 hours'))
on conflict do nothing
), eligible as materialized (
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,to_jsonb(b)-'owner'-array['freq_over_min','freq_over_max','freq_under_min','freq_under_max','freq_yes_min','freq_yes_max','freq_no_min','freq_no_max']::text[] ||jsonb_build_object('home_n',case when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,'away_n',case when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end) || case when r.engine='cmp_poisson_v1' then jsonb_build_object('nu',src.cmp_nu,'trained_at',src.cmp_trained_at,'source_maher_at',src.cmp_source_maher_at) when r.engine='dixon_coles_poisson_v1' then jsonb_build_object('rho',src.dixon_rho,'trained_at',src.dixon_trained_at) else '{}'::jsonb end as rules,b.owner,b.telegram_muted,r.kick,r.engine from ranked r join boards src on src.id=r.id join public.sc_bots b on b.active and b.deleted_at is null and b.bookmaker is not distinct from r.selected_house and b.model=r.engine and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and prob*100 between pmin and pmax and price between omin and omax and ev between emin and emax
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
ALTER TABLE public.sc_bots DROP CONSTRAINT sc_bots_model_check,
 ADD CONSTRAINT sc_bots_model_check CHECK(model IN ('geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1'));
SELECT cron.schedule('scanner-cmp-refresh','3,8,13,18,23,28,33,38,43,48,53,58 * * * *','select scanner.refresh_cmp(10)');
NOTIFY pgrst,'reload schema';
