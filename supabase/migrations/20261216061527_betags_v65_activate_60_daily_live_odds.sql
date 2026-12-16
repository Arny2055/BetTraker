DO $activate$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM betags_live_goals.control WHERE singleton AND NOT odds_enabled AND daily_limit=0) THEN RAISE EXCEPTION 'Activation precondition'; END IF;
 IF EXISTS(SELECT 1 FROM cron.job WHERE jobname='betags-v65-live-odds') THEN RAISE EXCEPTION 'Unexpected existing odds cron'; END IF;
 UPDATE betags_live_goals.control SET odds_enabled=true,daily_limit=60,min_interval_seconds=60,configured_at=clock_timestamp(),valid_until=clock_timestamp()+interval '30 days' WHERE singleton;
 PERFORM cron.schedule('betags-v65-live-odds','30 seconds','select betags_live_goals.queue_odds()');
END $activate$;