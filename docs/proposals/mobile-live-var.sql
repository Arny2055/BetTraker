-- Candidate extension to the deployed read-only board contract. No raw feed grants.
begin;
create function betags_live_board.var_events()
returns jsonb language plpgsql stable security definer
set search_path = ''
as $$
declare t timestamptz:=statement_timestamp(); result jsonb;
begin
  if auth.uid() is null or scanner.verified_account() is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  with captures as materialized (
    select f.id,f.claimed_at,f.finished_at,f.payload
    from scanner.live_research_feed f
    where f.kind in ('stats','results') and f.claimed_at between t-interval '5 minutes' and t
      and f.finished_at between f.claimed_at and t and f.error is null
      and jsonb_typeof(f.payload->'response')='array'
    order by f.claimed_at desc,f.id desc limit 30
  ), items as (
    select f.id,f.claimed_at,x,x->'fixture'->>'id' as fid
    from captures f cross join lateral jsonb_array_elements(
      case when jsonb_array_length(f.payload->'response')<=2000 then f.payload->'response' else '[]'::jsonb end) x
  ), latest as (
    -- Newest returned snapshot per fixture; duplicate entries fail closed.
    select distinct on (fid) fid,claimed_at,(jsonb_agg(x)->0) x,count(*) as duplicates
    from items group by fid,claimed_at,id
    order by fid,claimed_at desc,id desc
  ), eligible as (
    select g.id,g.kick,g.h,g.a,g.elapsed,x,l.claimed_at
    from latest l join public.sc_games g on g.id=case when l.fid ~ '^[1-9][0-9]{0,9}$'
      and pg_input_is_valid(l.fid,'integer') then l.fid::integer end
    where l.duplicates=1 and g.kick between t-interval '6 hours' and t
      and g.status in ('1H','HT','2H','ET','BT','P','LIVE')
      and g.elapsed between 0 and 130
      and x->'fixture'->>'timestamp'=extract(epoch from g.kick)::bigint::text
      and x->'fixture'->'status'->>'short' in ('1H','HT','2H','ET','BT','P','LIVE')
      and x->'teams'->'home'->>'id'=g.h::text and x->'teams'->'away'->>'id'=g.a::text
    order by g.id limit 500
  ), events as (
    select g.*,e->>'detail' as detail,
      case when e->'time'->>'elapsed' ~ '^[0-9]{1,3}$' then (e->'time'->>'elapsed')::integer end as minute,
      case when e->'team'->>'id'=g.h::text then g.h when e->'team'->>'id'=g.a::text then g.a end as team
    from eligible g cross join lateral jsonb_array_elements(
      case when jsonb_typeof(g.x->'events')='array' then g.x->'events' else '[]'::jsonb end) e
    where lower(e->>'type')='var' and e->>'detail' in ('Goal cancelled','Goal confirmed','Penalty cancelled','Penalty confirmed')
  ), recent as (
    select distinct id,kick,claimed_at,detail,minute,team
    from events where team is not null and minute between greatest(0,elapsed-5) and elapsed
  ), ranked as (
    select *,dense_rank() over(partition by id order by minute desc) as rank,
      count(*) over(partition by id,minute) as alternatives from recent
  ), newest as (
    select id,kick,claimed_at,detail,minute,team from ranked where rank=1 and alternatives=1
  )
  select coalesce(jsonb_agg(jsonb_build_object('fid',id,'kick',kick,
    'var_event',jsonb_build_object('detail',detail,'minute',minute,'team',team,
      'expires_at',claimed_at+interval '5 minutes'))),'[]'::jsonb) into result from newest;
  return result;
end;
$$;
revoke all on function betags_live_board.var_events() from public, anon, authenticated;
grant execute on function betags_live_board.var_events() to authenticated;
-- Existing public wrapper retains signature, security invoker and ACL. The two
-- data sources are independent: stale odds cannot suppress a verified VAR event.
create or replace function public.sc_live_board_quotes()
returns jsonb language sql stable security invoker
set search_path = ''
as $$
 with q as materialized (select x from jsonb_array_elements(betags_live_board.quotes()) x),
      v as materialized (select x from jsonb_array_elements(betags_live_board.var_events()) x)
 select coalesce(jsonb_agg(coalesce(q.x,jsonb_build_object('fid',v.x->'fid','kick',v.x->'kick',
  'state','unavailable','expires_at',null,'prices',null)) || coalesce(v.x,'{}'::jsonb)),'[]'::jsonb)
 from q full join v on q.x->'fid'=v.x->'fid' and q.x->'kick'=v.x->'kick';
$$;
revoke all on function public.sc_live_board_quotes() from public, anon, authenticated;
grant execute on function public.sc_live_board_quotes() to authenticated;
commit;
