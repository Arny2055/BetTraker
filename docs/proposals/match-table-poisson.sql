-- #137: read-only extension, preserve function signature, owner, security and ACL.
-- Apply only after review and authorization; no changes to stored data.
begin;
do $patch$
declare
  src text := pg_get_functiondef('scanner.match_prematch_snapshot(integer,boolean)'::regprocedure);
  before_models text := $a$'dixon_coles_poisson_v1', 'cmp_poisson_v1', 'consensus_v1'$a$;
  after_models text := $a$'dixon_coles_poisson_v1', 'cmp_poisson_v1', 'consensus_v1', 'table_poisson_v1'$a$;
  before_prices text := $a$from latest_rows
      where price > 1$a$;
  after_prices text := $a$from latest_rows
      where price > 1 and model <> 'table_poisson_v1'$a$;
begin
  if strpos(src,after_models)>0 or strpos(src,after_prices)>0 or
     cardinality(string_to_array(src,before_models)) <> 2 or
     cardinality(string_to_array(src,before_prices)) <> 2 then
    raise exception 'Unexpected prematch snapshot definition; review before applying';
  end if;
  execute replace(replace(src,before_models,after_models),before_prices,after_prices);
end
$patch$;
notify pgrst, 'reload schema';
commit;
