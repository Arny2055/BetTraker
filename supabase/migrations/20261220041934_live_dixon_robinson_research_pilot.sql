-- Isolated historical pilot; no live bot, alert or pre-match mutations.
create table scanner.live_research_games (
 fid integer primary key references public.sc_games(id), lid integer not null, kick timestamptz not null,
 h integer not null,a integer not null,hg integer not null,ag integer not null,
 lambda_h double precision not null check(lambda_h>0),lambda_a double precision not null check(lambda_a>0),
 home_n integer not null check(home_n>=4),away_n integer not null check(away_n>=4),
 claim bigint, state text not null default 'pending' check(state in ('pending','claimed','ready','invalid','error')),
 captured_at timestamptz, ht_h integer,ht_a integer, goals jsonb, reason text
);
alter table scanner.live_research_games enable row level security;
revoke all on scanner.live_research_games from public,anon,authenticated;
create table scanner.live_research_fits (
 version text primary key, trained_at timestamptz not null default now(),
 status text not null check(status in ('research','rejected','validated_shadow')),
 fit jsonb not null, validation jsonb not null
);
alter table scanner.live_research_fits enable row level security;
revoke all on scanner.live_research_fits from public,anon,authenticated;
create function public.sc_live_research_claim(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare ids integer[]; claim_id bigint;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied'; end if;
 perform pg_advisory_xact_lock(712091);
 if (select count(*) from scanner.log where ts>now()-interval '24 hours')>=5100
 or (select count(*) from scanner.log where ts>now()-interval '1 minute')>=45
 or (select count(*) from scanner.log where path='research:fixtures' and ts>now()-interval '24 hours')>=40
 or exists(select 1 from scanner.log where path='research:fixtures' and ts>now()-interval '60 minutes' and info in ('rate_limited','low_remaining'))
 or exists(select 1 from scanner.live_research_games where state='claimed') then return null; end if;
 select array_agg(fid order by fid) into ids from (select fid from scanner.live_research_games where state='pending' order by kick,fid limit 20 for update skip locked) s;
 if ids is null then return null; end if;
 insert into scanner.log(path) values('research:fixtures') returning id into claim_id;
 update scanner.live_research_games set claim=claim_id,state='claimed' where fid=any(ids);
 return jsonb_build_object('claim',claim_id,'items',(select jsonb_agg(jsonb_build_object('fid',fid,'h',h,'a',a,'hg',hg,'ag',ag)) from scanner.live_research_games where claim=claim_id));
end $$;
create function public.sc_live_research_finish(p_token text,p_claim bigint,p_items jsonb,p_error text,p_remaining integer) returns integer language plpgsql security definer set search_path='' as $$
declare n integer; 
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied'; end if;
 perform pg_advisory_xact_lock(712091);
 if not exists(select from scanner.log where id=p_claim and path='research:fixtures' and info is null) then return 0;end if;
 if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items)>20 then raise exception 'Bad items';end if;
 update scanner.live_research_games r set state='ready',captured_at=now(),ht_h=t.ht_h,ht_a=t.ht_a,goals=t.goals
 from jsonb_to_recordset(p_items) t(fid int,ht_h int,ht_a int,goals jsonb)
 where r.fid=t.fid and r.claim=p_claim and r.state='claimed' and p_error is null
 and t.ht_h between 0 and r.hg and t.ht_a between 0 and r.ag 
 and jsonb_typeof(t.goals)='array' and jsonb_array_length(t.goals)=r.hg+r.ag
 and (select count(*) from jsonb_array_elements(t.goals) x where (x->>2)::int=0)=r.hg
 and (select count(*) from jsonb_array_elements(t.goals) x where (x->>2)::int=1)=r.ag
 and (select count(*) from jsonb_array_elements(t.goals) x where (x->>0)::int<=45 and (x->>2)::int=0)=t.ht_h
 and (select count(*) from jsonb_array_elements(t.goals) x where (x->>0)::int<=45 and (x->>2)::int=1)=t.ht_a
 and not exists(select from jsonb_array_elements(t.goals) x where jsonb_typeof(x)<>'array' or jsonb_array_length(x)<>3 or not ((x->>0)::int between 1 and 90 and (x->>1)::int between 0 and 30 and (x->>2)::int in (0,1)));
 get diagnostics n=row_count;
 update scanner.live_research_games set state=case when p_error is null then 'invalid' else 'error' end,reason=coalesce(p_error,'Incomplete or inconsistent official event stream'),captured_at=now() where claim=p_claim and state='claimed';
 update scanner.log set info=case when p_error is not null then left(p_error,100) when p_remaining<1000 then 'low_remaining' else 'ok' end where id=p_claim and path='research:fixtures';
 return n;
end $$;
revoke all on function public.sc_live_research_claim(text),public.sc_live_research_finish(text,bigint,jsonb,text,integer) from public,anon,authenticated;
grant execute on function public.sc_live_research_claim(text),public.sc_live_research_finish(text,bigint,jsonb,text,integer) to service_role;
notify pgrst,'reload schema';
