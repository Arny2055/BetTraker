-- Revert only the aggregate endpoint; no historical rows or existing RPCs change.
begin;
drop function if exists public.sc_ev_profit_by_model();
notify pgrst, 'reload schema';
commit;
