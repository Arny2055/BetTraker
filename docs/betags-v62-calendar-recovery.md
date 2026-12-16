# BETAGS V62 — Calendar rejected-dispatch recovery

Applied 2026-12-16 UTC. A signed calendar dispatch was stuck in ENCOLADA after a confirmed 503 CONTROL_NO_DISPONIBLE response from hyper-processor v1.9 with zero external calls, before authorization. A database lock timeout was recorded in the same window; the exact lock owner is not proven.

This patch is additive and limited to calendar reconciliation. It keeps the original dispatch and request ID, closes only the exact documented response with no authorization, expected state, provider evidence, timeout, pending HTTP request, or duplicate response. The original reservation counts toward existing daily dispatch limits; no quota is refunded. Audit evidence persists in a private RLS table. Unknown versions, missing HTTP evidence, ambiguous outcomes and authorized attempts remain pending for intervention.

New cron runs every five minutes on offset minute 1. No HTTP requests are issued by the reconciliation function. Calendar, director, bot, Telegram and existing recovery cron schedules are untouched. Normal calendar updates resume using their original budget and safeguards. Manual recovery is restricted to postgres.

The migration includes synthetic acceptance/rejection tests. To pause the new automatic recovery without deleting evidence or restoring a known-closed dispatch, run the rollback SQL. No Edge Function or frontend modification.
