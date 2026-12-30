-- Apply only to the current compatible RPC, preserving ownership, grants and settings.
begin;
do $patch$
declare fn regprocedure:='public.sc_bot_possibles(uuid)'::regprocedure;
 src text:=pg_get_functiondef(fn);
 old_cte text:=$old$    from (select scanner.ev_bucket_key(ev) as bucket,min(ev) as ev from eligible group by 1) k
  )
  select coalesce(jsonb_agg(jsonb_build_object($old$;
 new_cte text:=$new$    from (select scanner.ev_bucket_key(ev) as bucket,min(ev) as ev from eligible group by 1) k
  ), band_gates as materialized (
    -- Reuse the same current interval gate as Telegram, once per active dimension and bucket.
    select k.dim,k.bucket,scanner.band_range_silent(b,k.dim,b.model,k.prob,k.price) as blocked
    from (
      select c.dim,scanner.band_key(c.dim,r.prob,r.price) as bucket,min(r.prob) as prob,min(r.price) as price
      from eligible r cross join scanner.band_config c
      where c.bot=b.id and c.enabled
      group by 1,2
    ) k
  )
  select coalesce(jsonb_agg(jsonb_build_object($new$;
 old_where text:=$old$  where not y.blocked and not e.blocked;$old$;
 new_where text:=$new$  where not y.blocked and not e.blocked
    and not exists (
      select 1 from band_gates bg
      where bg.blocked and bg.bucket is not distinct from scanner.band_key(bg.dim,r.prob,r.price)
    );$new$;
begin
 if array_length(string_to_array(src,old_cte),1) is distinct from 2
 or array_length(string_to_array(src,old_where),1) is distinct from 2 then
   raise exception 'Revisar versión de sc_bot_possibles';
 end if;
 execute replace(replace(src,old_cte,new_cte),old_where,new_where);
end $patch$;
commit;
