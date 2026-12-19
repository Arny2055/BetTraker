set local lock_timeout='3s';
alter table public.sc_bots add column muted_leagues integer[] not null default '{}';
grant insert(muted_leagues),update(muted_leagues) on public.sc_bots to authenticated;

create function scanner.validate_league_mutes() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if cardinality(new.muted_leagues)>0 then
  if new.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid or scanner.verified_account() is distinct from new.owner then
   raise exception 'Función Premium reservada al propietario' using errcode='42501';
  end if;
  if cardinality(new.muted_leagues)>100 or array_ndims(new.muted_leagues)<>1 or array_position(new.muted_leagues,null) is not null then raise exception 'Lista de ligas inválida'; end if;
  new.muted_leagues:=array(select distinct x from unnest(new.muted_leagues) x where x=any(new.leagues) order by x);
 end if;
 if tg_op='UPDATE' and new.muted_leagues is distinct from old.muted_leagues then
  perform pg_advisory_xact_lock(712092);
  perform pg_advisory_xact_lock(712093);
  update scanner.alerts a set state='expired' from public.sc_games g where a.bot=new.id and a.state='queued' and g.id=a.fid and g.lid=any(new.muted_leagues);
 end if;
 return new;
end $$;
revoke all on function scanner.validate_league_mutes() from public,anon,authenticated;
create trigger validate_league_mutes before insert or update of muted_leagues,leagues,owner on public.sc_bots for each row execute function scanner.validate_league_mutes();

create function scanner.filter_league_queue() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if exists(select from public.sc_bots b join public.sc_games g on g.id=new.fid where b.id=new.bot and g.lid=any(b.muted_leagues)) then
  if tg_op='INSERT' then return null; end if;
  new.state:='expired';
 end if;
 return new;
end $$;
revoke all on function scanner.filter_league_queue() from public,anon,authenticated;
create trigger filter_league_queue before insert or update of state on scanner.alerts for each row when (new.state='queued') execute function scanner.filter_league_queue();
notify pgrst,'reload schema';