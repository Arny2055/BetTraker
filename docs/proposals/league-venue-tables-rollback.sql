-- Issue #125 rollback: remove public.sc_league_tables(integer).
-- Leaves all existing tables, views, bots, models, and cron jobs untouched.

begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';

drop function if exists public.sc_league_tables(integer);

notify pgrst, 'reload schema';
commit;
