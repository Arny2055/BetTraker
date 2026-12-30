-- Remove only the newly added read-only endpoint, after reverting the frontend panels.
begin;
drop function public.sc_band_possibles_today(text,uuid);
notify pgrst, 'reload schema';
commit;
