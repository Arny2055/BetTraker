-- Review candidate, not an automatically applied migration. See mobile-live-data.md.
begin;
create schema betags_live_board;
revoke all on schema betags_live_board from public;
grant usage on schema betags_live_board to authenticated;

create function betags_live_board.quotes()
returns jsonb language plpgsql stable security definer
set search_path = ''
as $$
declare
  t timestamptz := statement_timestamp();
  feed scanner.live_research_feed%rowtype;
  result jsonb;
begin
  if auth.uid() is null or scanner.verified_account() is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  -- Latest completed attempt, including failures. Never fall back to older odds.
  select f.* into feed from scanner.live_research_feed f
  where f.kind='odds' and f.claimed_at >= t-interval '5 minutes'
    and f.claimed_at <= t and f.finished_at is not null
  order by f.claimed_at desc, f.id desc limit 1;
  if not found or feed.error is not null or feed.finished_at > t or feed.finished_at < feed.claimed_at
     or feed.claimed_at < t-interval '120 seconds'
     or feed.payload->'paging' is distinct from '{"current":1,"total":1}'::jsonb
     or jsonb_typeof(feed.payload->'response') is distinct from 'array'
  then return '[]'::jsonb; end if;
  if jsonb_array_length(feed.payload->'response')>2000 then return '[]'::jsonb; end if;
  with entries as (
    select x, x->'fixture'->>'id' as fid
    from jsonb_array_elements(feed.payload->'response') x
  ), unique_entries as (
    select jsonb_agg(x)->0 as x, fid from entries group by fid having count(*)=1
  ), eligible as (
    select g.id,g.kick,x,
      case when x->>'update' ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$'
        and pg_input_is_valid(x->>'update','timestamp with time zone')
        then (x->>'update')::timestamptz end as source_at
    from unique_entries e
    join public.sc_games g on g.id=case when e.fid ~ '^[1-9][0-9]{0,9}$'
        and pg_input_is_valid(e.fid,'integer') then e.fid::integer end
    where g.status in ('1H','HT','2H','ET','BT','P','LIVE')
      and g.kick between t-interval '6 hours' and t
      and x->'teams'->'home'->>'id'=g.h::text
      and x->'teams'->'away'->>'id'=g.a::text
    order by g.id limit 500
  ), valid as (
    select * from eligible where source_at between greatest(kick,t-interval '120 seconds') and least(t,feed.finished_at)
  ), markets as (
    select v.*, m.market, m.n
    from valid v cross join lateral (
      select count(*) n,(jsonb_agg(b)->0) market
      from jsonb_array_elements(case when jsonb_typeof(v.x->'odds')='array' then v.x->'odds' else '[]'::jsonb end) b
      where b->>'id'='59' and b->>'name'='Fulltime Result'
    ) m
  ), normalized as (
    select m.*, q.nq,q.h,q.d,q.a,q.suspended
    from markets m cross join lateral (
      select count(*) nq,
        max(price) filter(where label='Home') h,
        max(price) filter(where label='Draw') d,
        max(price) filter(where label='Away') a,
        bool_or(suspended is distinct from 'false'::jsonb) suspended
      from (
        select z->>'value' label,z->'suspended' suspended,
          case when z->>'odd' ~ '^[0-9]{1,5}(\.[0-9]{1,6})?$'
            then (z->>'odd')::numeric end price
        from jsonb_array_elements(case when jsonb_typeof(m.market->'values')='array'
          then m.market->'values' else '[]'::jsonb end) z
        where z->>'value' in ('Home','Draw','Away') and z->'handicap'='null'::jsonb
      ) prices
    ) q
  ), states as (
    select *, case
      when x->'status'->'blocked' is distinct from 'false'::jsonb
        or x->'status'->'stopped' is distinct from 'false'::jsonb
        or x->'status'->'finished' is distinct from 'false'::jsonb
        or suspended then 'suspended'
      when n=1 and nq=3 and h>1 and d>1 and a>1 then 'available'
      else 'unavailable' end as state
    from normalized
  )
  select coalesce(jsonb_agg(jsonb_build_object('fid',id,'kick',kick,'state',state,
    'expires_at',least(source_at,feed.claimed_at)+interval '120 seconds',
    'prices',case when state='available' then jsonb_build_array(h,d,a) else null end)), '[]'::jsonb)
  into result from states;
  return result;
end;
$$;
revoke all on function betags_live_board.quotes() from public, anon, authenticated;
grant execute on function betags_live_board.quotes() to authenticated;
create function public.sc_live_board_quotes()
returns jsonb language sql stable security invoker
set search_path = ''
as $$ select betags_live_board.quotes() $$;
revoke all on function public.sc_live_board_quotes() from public, anon, authenticated;
grant execute on function public.sc_live_board_quotes() to authenticated;
commit;
