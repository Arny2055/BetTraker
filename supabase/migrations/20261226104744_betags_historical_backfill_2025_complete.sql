-- Ensure active leagues already on season 2027 (e.g. J1 League 98, NPFL 399) also include season 2025 in prev_season_fixtures_queue,
-- and sweep any newly finished FT/AET/PEN fixtures in the last 8 days without odds_checks.
insert into scanner.prev_season_fixtures_queue(lid, season)
select id, 2025 from public.sc_leagues where active and season > 2026
on conflict (lid, season) do nothing;

insert into scanner.historical_odds_backfill_queue(fid, lid, kick)
select g.id, g.lid, g.kick from public.sc_games g
join public.sc_leagues l on l.id = g.lid and l.active
where g.status in ('FT','AET','PEN') and g.kick >= now() - interval '8 days'
  and not exists (select 1 from scanner.odds_checks o where o.fid = g.id and o.error is null and o.quotes is not null)
on conflict (fid) do nothing;
