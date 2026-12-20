create table scanner.live_research_feed (
  id bigint primary key, kind text not null check(kind in ('catalog','odds')),
  claimed_at timestamptz not null default now(), finished_at timestamptz, remaining integer,
  error text, payload jsonb
);
alter table scanner.live_research_feed enable row level security;
revoke all on scanner.live_research_feed from public,anon,authenticated;
create function public.sc_live_research_feed_claim(p_token text,p_kind text) returns bigint language plpgsql security definer set search_path='' as $$
declare cid bigint;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 if p_kind not in ('catalog','odds') then raise exception 'Bad kind';end if;
 perform pg_advisory_xact_lock(712091);
 if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=45
 or (select count(*) from scanner.live_research_feed where claimed_at>now()-interval '24 hours')>=60
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '60 minutes' and (remaining<1000 or error='rate_limited'))
 or exists(select 1 from scanner.live_research_feed where claimed_at>now()-interval '90 seconds' and finished_at is null) then return null;end if;
 if p_kind='catalog' and exists(select 1 from scanner.live_research_feed where kind='catalog' and claimed_at>now()-interval '7 days') then return null;end if;
 if p_kind='odds' and (exists(select from scanner.live_research_feed where kind='odds' and claimed_at>now()-interval '60 seconds')
  or not exists(select from public.sc_games g join public.sc_leagues l on l.id=g.lid and l.active and l.season=g.season
    where ((g.status='1H' and g.elapsed between 30 and 40) or (g.status='2H' and g.elapsed between 70 and 80))
    and g.lid in (39,140,135,78,61,40,94,88)
    and g.kick between now()-interval '4 hours' and now()
    and exists(select from scanner.odds_checks c where c.fid=g.id and c.kickoff=g.kick and c.finished<g.kick and c.error is null and (c.model_snapshot->>'home_n')::int>=4 and (c.model_snapshot->>'away_n')::int>=4))) then return null;end if;
 insert into scanner.log(path) values('research:live:'||p_kind) returning id into cid;
 insert into scanner.live_research_feed(id,kind) values(cid,p_kind);return cid;
end $$;
create function public.sc_live_research_feed_finish(p_token text,p_claim bigint,p_payload jsonb,p_error text,p_remaining integer) returns boolean language plpgsql security definer set search_path='' as $$
declare n integer;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
 perform pg_advisory_xact_lock(712091);
 update scanner.live_research_feed set finished_at=now(),payload=case when p_error is null then p_payload end,error=p_error,remaining=p_remaining where id=p_claim and finished_at is null;
 get diagnostics n=row_count;
 if n=1 then update scanner.log set info=coalesce(p_error,case when p_remaining<1000 then 'low_remaining' else 'ok' end) where id=p_claim and path like 'research:live:%';end if;
 return n=1;
end $$;
revoke all on function public.sc_live_research_feed_claim(text,text),public.sc_live_research_feed_finish(text,bigint,jsonb,text,integer) from public,anon,authenticated;
grant execute on function public.sc_live_research_feed_claim(text,text),public.sc_live_research_feed_finish(text,bigint,jsonb,text,integer) to service_role;
notify pgrst,'reload schema';
