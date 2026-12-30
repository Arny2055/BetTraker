-- Read-only cursor page for an enabled probability or odds range filter.
-- Reuse the current preview (all bot rules and simultaneous filters), never the dispatcher.
begin;
create function public.sc_band_possibles_today(dimension text, after_bot uuid default null)
returns jsonb
language plpgsql stable security definer
set search_path = ''
set statement_timeout = '10s'
as $$
declare
  uid uuid := scanner.verified_account();
  as_of timestamptz := now();
  ids uuid[];
  b public.sc_bots%rowtype;
  preview jsonb;
  rows_today jsonb;
begin
  if uid is null or not coalesce(scanner.has_access(uid,'ev_filter'),false) then
    raise insufficient_privilege;
  end if;
  if dimension is null or dimension not in ('prob','odds') then
    raise exception 'Dimensión no válida' using errcode='22023';
  end if;

  select array_agg(s.id order by s.id) into ids
  from (
    select x.id
    from public.sc_bots x join scanner.band_config f on f.bot=x.id and f.dim=dimension and f.enabled
    where x.owner=uid and x.deleted_at is null and x.active
      and (dimension='odds' or x.model<>'frequency_pure_v1')
      and (after_bot is null or x.id>after_bot)
      and coalesce(scanner.bot_access_ok(x),false)
    order by x.id limit 2
  ) s;
  if coalesce(cardinality(ids),0)=0 then
    return jsonb_build_object('as_of',as_of,'bot',null,'rows','[]'::jsonb,'next',null);
  end if;

  select * into b from public.sc_bots x where x.id=ids[1] and x.owner=uid;
  preview := public.sc_bot_possibles(b.id);
  select coalesce(jsonb_agg(r order by (r->>'kick')::timestamptz,(r->>'fid')::int,r->>'market'),'[]'::jsonb)
    into rows_today
  from jsonb_array_elements(preview->'rows') r
  where preview->>'state'='ok' and (r->>'day')::int=0
    and (r->>'kick')::timestamptz>as_of
    and r->>'price' is not null
    and (dimension='odds' or (r->>'prob' is not null and r->>'ev' is not null));
  return jsonb_build_object('as_of',as_of,'bot',jsonb_build_object('id',b.id,'name',b.name),
    'rows',rows_today,'next',case when cardinality(ids)>1 then b.id end);
end
$$;
revoke all on function public.sc_band_possibles_today(text,uuid) from public, anon, authenticated;
grant execute on function public.sc_band_possibles_today(text,uuid) to authenticated;
notify pgrst, 'reload schema';
commit;
