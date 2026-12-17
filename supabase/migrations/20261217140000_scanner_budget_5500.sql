-- Raise only the rolling 24-hour budget, preserving the installed sync logic.
do $migration$
declare
  definition text := pg_get_functiondef('public.sc_sync(text,text,jsonb)'::regprocedure);
  old_limit text := $old$from scanner.log where ts>now()-interval '24 hours')>=2500$old$;
  new_limit text := $new$from scanner.log where ts>now()-interval '24 hours')>=5500$new$;
begin
  if strpos(definition,old_limit)>0 then
    execute replace(definition,old_limit,new_limit);
  elsif strpos(definition,new_limit)=0 then
    raise exception 'Unexpected sc_sync budget definition';
  end if;
end
$migration$;