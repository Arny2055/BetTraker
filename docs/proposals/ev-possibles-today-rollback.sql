-- Removes only the new read-only endpoint. No data or existing function is changed.
begin;
drop function if exists public.sc_ev_possibles_today(uuid);
notify pgrst, 'reload schema';
commit;
