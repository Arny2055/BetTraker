// Regression test for migration 20261226112238:
// 1. Telegram claim & dispatch skip chats in scanner.telegram_agenda_blocked without deleting data.
// 2. Copilot V2 quote_quality ignores prematch signals before provider_checked instrumentation (2026-12-21 14:40Z)
//    and divides verified_n by quality_n instead of total signals.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const migPath = path.join(__dirname, '..', 'supabase', 'migrations', '20261226112238_fix_telegram_blocked_skip_and_copilot_quote_quality.sql')
const sql = fs.readFileSync(migPath, 'utf8')
const lower = sql.toLowerCase()

// No destructive deletes on sports/user/alert/pick tables.
for (const tbl of ['sc_picks', 'sc_bots', 'sc_games', 'alerts', 'telegram_links', 'telegram_agendas']) {
  assert.ok(!new RegExp(`\\bdelete\\s+from\\s+(?:public\\.|scanner\\.)?${tbl}\\b`, 'i').test(lower), `migration must not delete from ${tbl}`)
}

// sc_telegram skips blocked recipients while keeping the existing 10-minute 403 cooldown.
const scTelStart = lower.indexOf('create or replace function public.sc_telegram')
const dispatchStart = lower.indexOf('create or replace function scanner.telegram_dispatch')
const viewStart = lower.indexOf('create or replace view scanner.copilot_v2_health')
assert.ok(scTelStart >= 0 && dispatchStart > scTelStart && viewStart > dispatchStart, 'expected sections missing or out of order')

const scTelSql = lower.slice(scTelStart, dispatchStart)
assert.ok(
  /not\s+exists\s*\(\s*select\s+1\s+from\s+scanner\.telegram_agenda_blocked\s+blk\s+where\s+blk\.account_id\s*=\s*b\.owner\s+and\s+blk\.chat_id\s*=\s*s\.chat_id\s*\)/.test(scTelSql),
  'sc_telegram must skip chats present in scanner.telegram_agenda_blocked'
)
assert.ok(scTelSql.includes("interval '10 minutes'"), 'sc_telegram should preserve the 10-minute 403 cooldown as defense in depth')
assert.ok(scTelSql.includes("set search_path to ''"), 'sc_telegram must keep empty search_path')

// telegram_dispatch does not wake the worker solely for queued alerts belonging to blocked chats.
const dispatchSql = lower.slice(dispatchStart, viewStart)
assert.ok(
  /from\s+scanner\.alerts\s+a\s+join\s+public\.sc_bots\s+b\s+on\s+b\.id\s*=\s*a\.bot\s+join\s+scanner\.telegram_links\s+s\s+on\s+s\.account_id\s*=\s*b\.owner[\s\S]*?not\s+exists\s*\(\s*select\s+1\s+from\s+scanner\.telegram_agenda_blocked\s+blk\s+where\s+blk\.account_id\s*=\s*b\.owner\s+and\s+blk\.chat_id\s*=\s*s\.chat_id\s*\)/.test(dispatchSql),
  'telegram_dispatch must filter out blocked chats when deciding to wake scanner-telegram'
)
assert.ok(dispatchSql.includes("set search_path to ''"), 'telegram_dispatch must keep empty search_path')

// copilot_v2_health ignores prematch signals before 2026-12-21 14:40Z and uses quality_n denominator.
const viewSql = lower.slice(viewStart)
assert.ok(viewSql.includes('with (security_invoker=true)'), 'copilot_v2_health must keep security_invoker=true')
assert.ok(
  viewSql.includes("when x.signal_at < '2026-12-21 14:40:00+00'::timestamptz then null::boolean"),
  'copilot_v2_health must exclude prematch signals before provider_checked instrumentation'
)
assert.ok(
  viewSql.includes('100::numeric * m.verified_n::numeric / nullif(m.quality_n, 0)::numeric'),
  'copilot_v2_health quote_quality must divide verified_n by quality_n'
)
assert.ok(
  !viewSql.includes('100::numeric * m.verified_n::numeric / nullif(m.signals, 0)::numeric'),
  'copilot_v2_health must no longer divide verified_n by total signals'
)
assert.ok(
  viewSql.includes('revoke all on scanner.copilot_v2_health from public, anon, authenticated;'),
  'copilot_v2_health must keep public/anon/authenticated revoked'
)

console.log('telegram-and-copilot-fixes: ok')
