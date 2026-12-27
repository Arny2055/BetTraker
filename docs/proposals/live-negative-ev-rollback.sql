-- Roll back #58 only. Restore UI separately; refuse if any saved rule uses a negative EV.
-- Do not silently rewrite a user's rule. Resolve intentionally configured negatives first.
do $guard$
begin
  if exists(select 1 from scanner.live_paper_bots where min_ev < 0) then
    raise exception 'Negative EV configurations exist; rollback refused';
  end if;
end $guard$;
alter table scanner.live_paper_bots drop constraint live_paper_bots_min_ev_check;
alter table scanner.live_paper_bots add constraint live_paper_bots_min_ev_check check (min_ev between 0 and 100);
do $ev_patch$
declare
  sig text;
  ddl text;
  old_guard constant text := 'p_min_ev not between -100 and 100';
  new_guard constant text := 'p_min_ev not between 0 and 100';
begin
  foreach sig in array array[
    'public.sc_live_paper_config(text,boolean,numeric)',
    'public.sc_live_paper_config_v2(text,boolean,numeric,integer,integer,numeric,numeric,timestamptz)',
    'public.sc_live_paper_config_v3(text,numeric,text,boolean,numeric,integer,integer,numeric,numeric,timestamptz)'
  ] loop
    ddl := pg_get_functiondef(sig::regprocedure);
    if (length(ddl)-length(replace(ddl,old_guard,'')))/length(old_guard) <> 1
       or strpos(ddl,new_guard)>0 then
      raise exception 'Unexpected EV config guard in %; refused',sig;
    end if;
    execute replace(ddl,old_guard,new_guard);
  end loop;
end $ev_patch$;

notify pgrst, 'reload schema';
