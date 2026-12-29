begin;
do $patch$
declare fn regprocedure:='scanner.band_block(public.sc_bots,scanner.alerts)'::regprocedure;
 src text:=pg_get_functiondef(fn); old text:=$old$  if (d.passed & flag)=0 or (d.revisions->>c.dim)::bigint is distinct from c.revision then return true; end if;$old$;
 new text:=$new$  if (d.passed & flag)=0 or (d.revisions->>c.dim)::bigint is distinct from c.revision then return true; end if;
  -- Keep the initial decision for accounting; recheck profitability before dispatch.
  if not exists(select from scanner.band_stats(b,c) s where s.m=a.market and s.ok
   and s.k=scanner.band_key(c.dim,a.prob,a.price)) then return true; end if;$new$;
begin
 if array_length(string_to_array(src,old),1) is distinct from 2 then raise exception 'Revisar versión de band_block'; end if;
 if strpos(src,'-- Keep the initial decision for accounting; recheck profitability before dispatch.')>0 then raise exception 'La actualización ya está aplicada'; end if;
 execute replace(src,old,new);
end $patch$;
commit;
