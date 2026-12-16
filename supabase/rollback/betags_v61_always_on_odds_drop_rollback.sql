-- Non-destructive rollback. Preserve all evidence and previous system bots.
SELECT cron.unschedule(j.jobid) FROM cron.job j WHERE j.jobname='betags-v61-odds-drop-minute';
REVOKE EXECUTE ON FUNCTION public.betags_v61_read_odds_drop() FROM authenticated;
-- Restore previous V60 index/frontend. Never delete the alerts history.
