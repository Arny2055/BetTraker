-- Disable only the arbitrage scanner; preserve stored history and user bots.
SELECT cron.unschedule(j.jobid) FROM cron.job j WHERE j.jobname='betags-v60-arbitrage-minute';
REVOKE EXECUTE ON FUNCTION public.betags_v60_read_arbitrage() FROM authenticated;
-- Restore index.html to V59 when rolling back the UI. Do not drop schema or evidence.
