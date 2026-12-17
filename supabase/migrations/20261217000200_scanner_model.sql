create view public.sc_form with (security_invoker=true) as
select lid,season,side,team,count(*) n,avg(gf) gf,avg(gc) gc from public.sc_games
cross join lateral(values('H',h,hg,ag),('A',a,ag,hg)) v(side,team,gf,gc)
where status in ('FT','AET','PEN') and hg is not null and ag is not null and kick<now()
group by lid,season,side,team;
grant select on public.sc_form to authenticated;
create function public.sc_poisson(x float8,y float8) returns jsonb language plpgsql immutable strict as $$
declare ph float8:=exp(-x);pa float8;w float8:=0;draw float8:=0;low float8:=exp(-x-y)*(1+x+y+(x+y)^2/2);yes float8:=(1-exp(-x))*(1-exp(-y));c float8:=0;
begin
if x<0 or y<0 or x>100 or y>100 then return null;end if;
pa:=exp(-y);
for i in 0..250 loop
w:=w+ph*c;draw:=draw+ph*pa;c:=c+pa;
ph:=ph*x/(i+1);pa:=pa*y/(i+1);
exit when i>greatest(x,y) and ph+pa<1e-15;
end loop;
return jsonb_build_object('1',w,'X',draw,'2',greatest(0,1-w-draw),'O',1-low,'U',low,'Y',yes,'N',1-yes);
end$$;
create table public.sc_bots(id uuid primary key default gen_random_uuid(),owner uuid default auth.uid() references auth.users not null,name text not null check(length(trim(name)) between 1 and 70),leagues int[] not null check(cardinality(leagues)>0),markets text[] not null check(cardinality(markets)>0 and markets<@array['1','X','2','O','U','Y','N']),pmin numeric not null,pmax numeric not null,omin numeric not null,omax numeric not null,emin numeric not null,emax numeric not null,mode text not null check(mode in ('min','max','all')),active boolean default true,check(0<=pmin and pmin<=pmax and pmax<=100 and 1<=omin and omin<=omax and emin<=emax));
create table public.sc_picks(bot uuid references public.sc_bots, fid int references public.sc_games,market text,price numeric,book text,prob numeric,ev numeric,created timestamptz default now(),seen timestamptz,rules jsonb,profit numeric,primary key(bot,fid,market));
alter table public.sc_bots enable row level security;
alter table public.sc_picks enable row level security;
revoke all on public.sc_bots,public.sc_picks from public,anon,authenticated;
grant select,insert,update on public.sc_bots to authenticated;
grant select on public.sc_picks to authenticated;
create policy own on public.sc_bots for all to authenticated using(owner=(select auth.uid())) with check(owner=(select auth.uid()));
create policy own on public.sc_picks for select to authenticated using(exists(select from public.sc_bots b where b.id=bot));
create view public.sc_board with(security_invoker=true) as
with stats as materialized (select * from public.sc_form)
select g.*,hh.n hn,aa.n an,z.x,z.y,case when g.status='NS' and g.kick>now() then public.sc_poisson(z.x,z.y) end probs,
(select jsonb_object_agg(market,jsonb_build_array(price,book,seen)) from public.sc_prices where fid=g.id) prices
from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.season=g.season and l.active
left join stats hh on hh.lid=g.lid and hh.season=g.season and hh.team=g.h and hh.side='H'
left join stats aa on aa.lid=g.lid and aa.season=g.season and aa.team=g.a and aa.side='A'
cross join lateral(select sqrt(hh.gf*aa.gc)::float8 x,sqrt(aa.gf*hh.gc)::float8 y) z;
grant select on public.sc_board to authenticated;
create function scanner.scan() returns void language plpgsql security definer set search_path='' as $$
begin
perform pg_advisory_xact_lock(712092);
update public.sc_picks p set profit=case when g.status in ('CANC','ABD','AWD','WO') then 0 when (case p.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then price-1 else -1 end
from public.sc_games g where g.id=p.fid and p.profit is null and ((g.status in ('FT','PEN','AET') and hg is not null and ag is not null) or g.status in ('CANC','ABD','AWD','WO'));
if not exists(select from public.sc_bots where active) then return;end if;
with quotes as materialized (
select g.id,g.lid,p.market,p.price,p.book,p.seen,(g.probs->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family
from public.sc_board g join public.sc_prices p on p.fid=g.id
where g.kick>now() and g.kick<=now()+interval '48 hours' and g.status='NS' and p.seen>now()-interval '6 hours' and g.probs is not null),
ranked as(select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev from quotes window w as(partition by id,family))
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules)
select b.id,r.id,market,price,book,prob,ev,seen,to_jsonb(b)-'owner' from ranked r join public.sc_bots b on b.active and r.lid=any(b.leagues) and market=any(b.markets)
where prob*100 between pmin and pmax and price between omin and omax and ev between emin and emax
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode='min' and price=lo) or (mode='max' and price=hi))))
on conflict do nothing;
end$$;
revoke all on function scanner.scan from public,anon,authenticated;
select cron.schedule('scanner-bots','* * * * *','select scanner.scan()');