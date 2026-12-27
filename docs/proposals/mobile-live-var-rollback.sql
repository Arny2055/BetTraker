-- Roll back only the additional VAR read path; keep the existing live quote reader.
begin;
create or replace function public.sc_live_board_quotes()
returns jsonb language sql stable security invoker
set search_path = ''
as $$ select betags_live_board.quotes() $$;
revoke all on function public.sc_live_board_quotes() from public, anon, authenticated;
grant execute on function public.sc_live_board_quotes() to authenticated;
drop function betags_live_board.var_events();
commit;
