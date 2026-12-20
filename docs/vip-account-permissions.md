# BETAGS account access

The verified administrator manages account permissions under Mi cuenta → Usuarios, permisos y pagos.
A private RLS-protected account_access row stores seven independent booleans. Missing row = all false for a normal account. The administrator retains the existing 50 bot slots and multiple selections. VIP raises the normal limit from 2 to 10; all other switches are discretionary, and single-selection enforcement is unchanged. Payments remain independent.
Server-side checks protect account writes, bot creation/activation and premium model use. Comparison reports include only authorized models; frequency comparison requires both permissions. League profit is a UI report derived from the user's own picks; historical picks are not withheld. Live research remains administrator-only.
Revocation pauses incompatible bots and expires unclaimed queued alerts. If active count exceeds the new limit, all active bots for that account are paused to avoid selecting arbitrary survivors; the user can reactivate allowed bots up to the new limit. No historical data or bot configuration is deleted. No new bot can be created while occupied slots exceed capacity. Restoring a permission does not auto-resume a bot.
Updates use optimistic revisions. The owner-only RPC validates identity and exact boolean fields.
Audit: transaction rollback tested self-escalation denial, 10/11 bot cap, one selection per bot, independent feature grants, five/six model comparator access, revocation and reactivation cap. Test transactions did not leave temporary bots or grants.
