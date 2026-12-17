create function scanner.fill_prices() returns void language plpgsql security definer set search_path='' as $$
begin
perform pg_advisory_xact_lock(712091);
delete from scanner.tasks t where path like 'odds?fixture=%' and not exists(select from public.sc_games g where g.id=split_part(t.path,'=',2)::int and g.kick>now() and g.status='NS');
insert into scanner.tasks(path)
select 'odds?fixture='||g.id from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
where g.status='NS' and g.kick between now() and now()+interval '48 hours'
and (select count(*) from public.sc_prices p where p.fid=g.id and seen>now()-interval '6 hours')<7
and not exists(select from scanner.log where ts>now()-interval '6 hours' and path='odds?fixture='||g.id)
order by g.kick,l.rank limit least(15,greatest(0,180-(select count(*) from scanner.log where ts>now()-interval '24 hours' and path like 'odds?fixture=%')-(select count(*) from scanner.tasks where path like 'odds?fixture=%'))) on conflict do nothing;
end$$;
revoke all on function scanner.fill_prices from public,anon,authenticated;
select cron.schedule('scanner-missing-prices','15,45 * * * *','select scanner.fill_prices()');
select scanner.fill_prices();