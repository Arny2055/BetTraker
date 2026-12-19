set local lock_timeout='3s';
create function scanner.snapshot_yield_decision() returns trigger language plpgsql security invoker set search_path='' as $$
declare decision text;
begin
 if tg_op='UPDATE' then
  if old.rules->'yield_decision' is distinct from new.rules->'yield_decision' then raise exception 'La decisión histórica del filtro es inmutable'; end if;
  return new;
 end if;
 if new.rules ? 'yield_decision' then new.rules:=new.rules-'yield_decision'; end if;
 if new.rules->>'auto_mute' is distinct from 'true' then return new; end if;
 if exists(select from public.sc_picks p where p.bot=new.bot and p.fid=new.fid and p.market=new.market) then return new;end if;
 select case when scanner.yield_silent(b,g.lid,b.model) then 'silent' else 'pass' end into decision
 from public.sc_bots b join public.sc_games g on g.id=new.fid
 where b.id=new.bot and b.auto_mute and b.model=new.rules->>'model';
 if decision is not null then new.rules:=jsonb_set(new.rules,'{yield_decision}',to_jsonb(decision));end if;
 return new;
end $$;
revoke all on function scanner.snapshot_yield_decision() from public,anon,authenticated;
create trigger snapshot_yield_decision before insert or update of rules on public.sc_picks for each row execute function scanner.snapshot_yield_decision();