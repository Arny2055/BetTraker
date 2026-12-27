-- Rollback proposal for 20261227003500_match_prematch_and_frequency_rpc.sql
-- Purely removes the read-only RPC and its two internal helpers; touches zero tables or data.

drop function if exists public.sc_match_prematch(integer);
drop function if exists scanner.match_prematch_snapshot(integer, boolean);
drop function if exists scanner.match_frequency_snapshot(integer, timestamptz);

notify pgrst, 'reload schema';
