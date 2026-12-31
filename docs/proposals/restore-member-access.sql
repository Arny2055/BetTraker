-- Proposal: restore verified-member access without changing account entitlements.
-- A separate authorized operation controls which accounts are unblocked.
-- Apply in one transaction after checking the current policy inventory.
create or replace function scanner.verified_account()
returns uuid language sql stable security definer set search_path = '' as $$
  select id from auth.users
  where id = (select auth.uid())
    and email_confirmed_at is not null
    and deleted_at is null and not is_anonymous
    and (banned_until is null or banned_until <= now())
$$;

-- Keep restrictive authenticated and guest policies. Only change eligibility
-- of the verified member; other permissive ownership/entitlement policies
-- remain independently required. Never change grants or disable RLS.
do $$
declare t text;
begin
  foreach t in array array[
    'sc_bots','sc_cmp_predictions','sc_consensus_weights','sc_copilot_decisions',
    'sc_dixon_predictions','sc_games','sc_leagues','sc_maher_predictions',
    'sc_picks','sc_prices'
  ] loop
    if not exists (
      select 1 from pg_catalog.pg_policies p
      where p.schemaname = 'public' and p.tablename = t
        and p.policyname = 'betags_private_only'
        and p.permissive = 'RESTRICTIVE' and p.cmd = 'ALL'
        and p.roles = array['authenticated']::name[]
    ) or not exists (
      select 1 from pg_catalog.pg_policies p
      where p.schemaname = 'public' and p.tablename = t
        and p.policyname = 'betags_private_no_guest'
        and p.permissive = 'RESTRICTIVE' and p.cmd = 'ALL'
        and p.roles = array['anon']::name[]
        and p.qual = 'false' and p.with_check = 'false'
    ) then
      raise exception 'Expected policy contract not found';
    end if;
    execute format('alter policy betags_private_only on public.%I using ((select scanner.verified_account()) is not null) with check ((select scanner.verified_account()) is not null)',t);
  end loop;
end $$;
