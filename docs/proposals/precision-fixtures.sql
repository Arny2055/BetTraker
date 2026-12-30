-- Proposal only. Read-only, one league, four season labels. Do not apply without owner approval.
create function public.sc_precision_fixtures(p_league integer,p_last_season integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare output jsonb; n integer;
begin
 if scanner.verified_account() is null or (public.sc_capacity()->>'manage_accounts') is distinct from 'true' then
   raise insufficient_privilege;
 end if;
 if p_league is null or p_league<=0 or p_last_season is null or p_last_season not between 1904 and 2100 then
   raise exception 'Invalid league or season' using errcode='22023';
 end if;
 with source_rows as materialized (
  select id,season,kick,status,h,a,hg,ag from public.sc_games
   where lid=p_league and season between p_last_season-3 and p_last_season
  union
  select id,season,kick,status,h,a,hg,ag from scanner.prev_season_fixtures
   where lid=p_league and season between p_last_season-3 and p_last_season
 ), conflict_ids as materialized (
  select id from source_rows group by id having count(*)>1
 ), unique_rows as materialized (
  select s.*,r.known_at from source_rows s
   left join scanner.bt_results r on r.fid=s.id
   where not exists(select 1 from conflict_ids c where c.id=s.id)
    and s.status='FT' and s.kick<=now()-interval '90 minutes'
    and s.id>0 and s.h>0 and s.a>0 and s.h<>s.a and s.hg between 0 and 30 and s.ag between 0 and 30
    and (r.fid is null or ((r.kick,r.hg,r.ag) is not distinct from (s.kick,s.hg,s.ag)
        and r.known_at>=s.kick+interval '90 minutes' and r.known_at<=now()))
   order by s.kick,s.id limit 3001
 )
 select count(*)::integer,jsonb_build_object('rows',coalesce(jsonb_agg(to_jsonb(u) order by u.kick,u.id),'[]'::jsonb),
  'conflicts',(select count(*) from conflict_ids))
 into n,output from unique_rows u;
 if n>3000 then raise exception 'Excessive sample' using errcode='22023';end if;
 return output;
end $$;
revoke all on function public.sc_precision_fixtures(integer,integer) from public,anon,authenticated;
grant execute on function public.sc_precision_fixtures(integer,integer) to authenticated;
