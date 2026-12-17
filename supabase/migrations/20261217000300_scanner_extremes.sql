alter table public.sc_bots drop constraint sc_bots_mode_check, add constraint sc_bots_mode_check check(mode in ('min','max','both','all'));
create or replace function scanner.scan() returns void language plpgsql security definer set search_path='' as $$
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
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode in ('min','both') and price=lo) or (mode in ('max','both') and price=hi))))
on conflict do nothing;
end$$;
revoke all on function scanner.scan from public,anon,authenticated;
