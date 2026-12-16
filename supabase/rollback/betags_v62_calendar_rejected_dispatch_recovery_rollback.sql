-- Non-destructive pause. Preserve closed dispatches and audit evidence.
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname='betags-v62-close-rejected-calendar';
-- Do not reopen RECHAZADA_HTTP rows, drop their evidence or revert the status constraint.
