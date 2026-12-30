-- Remove only the newly introduced report endpoint, after reverting its panel.
begin;
drop function if exists public.sc_filter_combination_profit();
notify pgrst, 'reload schema';
commit;
