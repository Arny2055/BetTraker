create table scanner.league_favorites(
 account_id uuid not null references auth.users(id) on delete cascade,
 league_id bigint not null references public.sc_leagues(id) on delete cascade,
 primary key(account_id,league_id)
);
alter table scanner.league_favorites enable row level security;
revoke all on scanner.league_favorites from public,anon,authenticated;
create function public.sc_favorites() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(league_id order by league_id),'[]'::jsonb)
 from scanner.league_favorites where account_id=(select auth.uid())
$$;
create function public.sc_set_favorite(lid bigint, favorite boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=scanner.verified_account();
begin
 if actor is null then raise insufficient_privilege; end if;
 if favorite then
 insert into scanner.league_favorites(account_id,league_id)
 select actor,id from public.sc_leagues where id=lid and active on conflict do nothing;
 if not exists(select from scanner.league_favorites where account_id=actor and league_id=lid) then raise exception 'Liga no disponible';end if;
 else
 delete from scanner.league_favorites where account_id=actor and league_id=lid;
 end if;
 return public.sc_favorites();
end $$;
revoke all on function public.sc_favorites(),public.sc_set_favorite(bigint,boolean) from public,anon;
grant execute on function public.sc_favorites(),public.sc_set_favorite(bigint,boolean) to authenticated;
notify pgrst,'reload schema';