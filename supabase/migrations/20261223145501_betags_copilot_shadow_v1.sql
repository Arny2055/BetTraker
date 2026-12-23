
-- BETAGS Copilot v1: read-only shadow evaluation; never changes Telegram delivery.
create table public.sc_copilot_decisions (
 owner uuid not null,
 modality text not null check (modality in ('prematch','live')),
 bot_key text not null,
 bot_label text not null,
 fid integer not null,
 lid integer not null,
 league text not null,
 selection text not null,
 model text not null,
 kick timestamptz not null,
 signal_at timestamptz not null,
 observed_at timestamptz not null default clock_timestamp(),
 sample integer not null check(sample>=0),
 history_profit numeric not null,
 history_yield numeric,
 lower_yield numeric,
 decision text not null check(decision in ('candidate','watch','negative')),
 reason text not null,
 primary key(owner,modality,bot_key,fid,selection,model,kick)
);
alter table public.sc_copilot_decisions enable row level security;
revoke all on public.sc_copilot_decisions from public, anon, authenticated;
grant select on public.sc_copilot_decisions to authenticated;
create policy copilot_owner_read on public.sc_copilot_decisions for select to authenticated
 using(owner=(select auth.uid()) and owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid);
create index sc_copilot_owner_recent on public.sc_copilot_decisions(owner,observed_at desc);
-- Indicative normal approximation, not an out-of-sample validation.
create function scanner.copilot_judgment(n integer, y numeric, lower_pct numeric)
returns text language sql immutable set search_path='' as $$
 select case when n<30 or y is null then 'watch'
 when y<3 then 'negative'
 when lower_pct>0 then 'candidate' else 'watch' end
$$;
revoke all on function scanner.copilot_judgment(integer,numeric,numeric) from public,anon,authenticated;
create function scanner.copilot_shadow_prematch()
returns trigger language plpgsql security definer set search_path='' as $$
declare b public.sc_bots%rowtype; l integer; ln text; m text;
 n integer; s numeric; y numeric; lower_pct numeric; verdict text;
begin
 select * into b from public.sc_bots where id=new.bot;
 if b.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then return new; end if;
 m:=new.rules->>'model';
 if m is null or new.created is null or new.eval_state<>'eligible' then return new; end if;
 select g.lid,coalesce(q.name,g.lid::text) into l,ln from public.sc_games g left join public.sc_leagues q on q.id=g.lid where g.id=new.fid;
 if l is null then return new; end if;
 -- Only outcomes already known when the scanner records this new pick.
 -- No retrospective timestamp assumptions; exclude current fixture and void/rescheduled results.
 select count(*)::int,coalesce(sum(p.profit),0),100*avg(p.profit),
 100*(avg(p.profit)-1.96*stddev_samp(p.profit)/sqrt(nullif(count(*),0)::numeric))
 into n,s,y,lower_pct
 from public.sc_picks p join public.sc_games g on g.id=p.fid
 where p.bot=new.bot and p.fid<>new.fid and g.lid=l and p.market=new.market
 and p.rules->>'model'=m and p.eval_state='eligible' and p.profit<>0 and p.created<new.created;
 verdict:=scanner.copilot_judgment(n,y,lower_pct);
 insert into public.sc_copilot_decisions(owner,modality,bot_key,bot_label,fid,lid,league,selection,model,kick,signal_at,sample,history_profit,history_yield,lower_yield,decision,reason)
 values(b.owner,'prematch',new.bot::text,b.name,new.fid,l,ln,new.market,m,new.entry_kick,new.created,n,s,y,lower_pct,verdict,
 case when n<30 then 'sample_insufficient' when y<3 then 'yield_below_threshold' when verdict='candidate' then 'candidate_requires_validation' else 'uncertainty' end)
 on conflict do nothing;
 return new;
exception when others then
 raise warning 'Copilot prematch shadow skipped: %',sqlstate;
 return new;
end $$;
revoke all on function scanner.copilot_shadow_prematch() from public,anon,authenticated;
create trigger zz_copilot_shadow_prematch after insert on public.sc_picks
 for each row execute function scanner.copilot_shadow_prematch();
create function scanner.copilot_shadow_omg()
returns trigger language plpgsql security definer set search_path='' as $$
declare n integer; s numeric; y numeric; lower_pct numeric; verdict text; ln text;
begin
 select coalesce(q.name,new.lid::text) into ln from public.sc_leagues q where q.id=new.lid;
 select count(*)::int,coalesce(sum(p.profit/nullif(p.stake,0)),0),100*avg(p.profit/nullif(p.stake,0)),
 100*(avg(p.profit/nullif(p.stake,0))-1.96*stddev_samp(p.profit/nullif(p.stake,0))/sqrt(nullif(count(*),0)::numeric))
 into n,s,y,lower_pct
 from scanner.live_paper_picks p
 where p.fid<>new.fid and p.lid=new.lid and p.model=new.model and p.period=new.period
 and p.selection=new.selection and p.result_state in ('won','lost') and p.profit<>0 and p.stake>0
 and p.settled_at<new.recorded_at;
 verdict:=scanner.copilot_judgment(n,y,lower_pct);
 insert into public.sc_copilot_decisions(owner,modality,bot_key,bot_label,fid,lid,league,selection,model,kick,signal_at,sample,history_profit,history_yield,lower_yield,decision,reason)
 values('725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,'live','omg:'||new.period||':'||new.model,'One More Goal '||new.period,new.fid,new.lid,coalesce(ln,new.lid::text),'OMG '||new.period||' '||new.selection,new.model,new.kick,new.recorded_at,n,s,y,lower_pct,verdict,
 case when n<30 then 'sample_insufficient' when y<3 then 'yield_below_threshold' when verdict='candidate' then 'candidate_requires_validation' else 'uncertainty' end)
 on conflict do nothing;
 return new;
exception when others then
 raise warning 'Copilot OMG shadow skipped: %',sqlstate;
 return new;
end $$;
revoke all on function scanner.copilot_shadow_omg() from public,anon,authenticated;
create trigger zz_copilot_shadow_omg after insert on scanner.live_paper_picks
 for each row execute function scanner.copilot_shadow_omg();
