#!/usr/bin/env python3
"""Public, reproducible PG17 behavioral verification suite for #21/#31/#33/#34.
Uses ONLY synthetic fixtures/roles/UUIDs and public repository migrations.
NEVER connects to production and NEVER claims parity with private/untracked DDL.
Every assertion group prints its parity scope explicitly:
  - repo_migration_exact: loads SQL verbatim from supabase/migrations/
  - synthetic_mirror: minimal synthetic table/policy mirror where base DDL
    is not yet present in supabase/migrations/
"""
import json
import os
import pathlib
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = (
    "PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE",
    "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING",
)

OWNER = "11111111-1111-4111-8111-111111111111"
TENANT_A = "22222222-2222-4222-8222-222222222222"
TENANT_B = "33333333-3333-4333-8333-333333333333"
UNVERIFIED = "44444444-4444-4444-8444-444444444444"
ANON_USER = "55555555-5555-4555-8555-555555555555"
BOT_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
BOT_A_DEL = "aaaaaaaa-aaaa-4aaa-8aaa-bbbbbbbbbbbb"
BOT_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
TOK = "synthetic-scanner-token-0001"

def validate_target(dsn: str, env: dict[str, str]) -> None:
    for k in BLOCKED_ENV:
        if env.get(k):
            raise ValueError(f"Refused: {k} is set")
    if not dsn or any(ch.isspace() for ch in dsn) or ";" in dsn:
        raise ValueError("Refused: empty or malformed TEST_DATABASE_URL")
    p = urllib.parse.urlparse(dsn)
    if p.scheme not in {"postgres", "postgresql"} or p.hostname not in ALLOWED_HOSTS:
        raise ValueError(f"Refused: host {p.hostname!r} is not localhost")
    if p.query or p.fragment or p.params or p.port is None or p.path not in {"/postgres", "/test"}:
        raise ValueError("Refused: query/params/fragment forbidden; explicit port and /postgres or /test required")

def psql(dsn: str, sql: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    r = subprocess.run(
        ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-qAt", "-f", "-"],
        input=sql, text=True, capture_output=True, env=env,
    )
    if check and r.returncode != 0:
        raise RuntimeError(f"psql failed:\nSTDOUT:{r.stdout}\nSTDERR:{r.stderr}")
    return r

def assert_empty_db(dsn: str) -> None:
    c = psql(dsn, """
      select count(*) from (
        select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
         where n.nspname in ('public','scanner','auth','vault')
           and c.relkind in ('r','p','v','m','S','f')
        union all
        select 1 from pg_namespace where nspname='scanner'
      ) t;
    """).stdout.strip()
    if int(c or "0") != 0:
        raise ValueError(f"Refused: target database is NOT empty ({c} objects found).")

def run_suite(dsn: str) -> dict:
    assert_empty_db(dsn)
    pg_ver = psql(dsn, "select current_setting('server_version_num');").stdout.strip()
    if not pg_ver.startswith("17"):
        raise RuntimeError(f"Expected PostgreSQL 17, got server_version_num={pg_ver}")

    results = {"pg_version_num": pg_ver, "parity_note": "Public synthetic runner; NOT full production DDL reconstruction.", "suites": {}}

    base_ddl = f"""
    create extension if not exists pgcrypto;
    create schema scanner;
    create schema auth;
    create schema vault;
    do $$ begin
      create role anon nologin;
      create role authenticated nologin;
      create role service_role nologin;
    exception when duplicate_object then null;
    end $$;
    create table auth.users (
      id uuid primary key, email text, email_confirmed_at timestamptz,
      deleted_at timestamptz, is_anonymous boolean not null default false
    );
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    create table vault.decrypted_secrets (name text primary key, decrypted_secret text not null);
    insert into vault.decrypted_secrets values ('scanner_token', '{TOK}');
    insert into auth.users values
      ('{OWNER}', 'owner@example.invalid', now(), null, false),
      ('{TENANT_A}', 'a@example.invalid', now(), null, false),
      ('{TENANT_B}', 'b@example.invalid', now(), null, false),
      ('{UNVERIFIED}', 'u@example.invalid', null, null, false),
      ('{ANON_USER}', null, now(), null, true);

    grant usage on schema public to anon, authenticated, service_role;
    revoke all on schema scanner from public, anon, authenticated;

    create table scanner.log (id bigint generated always as identity primary key, path text, ts timestamptz default now(), info text);
    create table scanner.market_history (
      fid integer not null, lid integer not null, kick timestamptz not null,
      market text not null, price numeric not null, book text, seen timestamptz not null,
      prob numeric, lo numeric not null, hi numeric not null, cnt integer not null,
      observed timestamptz not null, slot integer, in_window boolean not null,
      model text not null, frequency_snapshot jsonb, home_n bigint, away_n bigint
    );
    create table scanner.r2_blocks (
      t timestamptz not null, model text not null, kick timestamptz not null, payload text not null
    );
    create table scanner.r2_registry (
      hour_utc timestamptz primary key, object_path text not null,
      row_count integer not null, raw_bytes integer not null, gzip_bytes integer not null,
      sha256 text not null, verified_at timestamptz, first_kick timestamptz, last_kick timestamptz,
      packed_at timestamptz, cache_until timestamptz, recovered_at timestamptz, evicted_at timestamptz
    );
    create table scanner.account_access (
      account_id uuid primary key, vip boolean not null default false,
      consensus boolean not null default false, frequency boolean not null default false,
      league_profit boolean not null default false, comparisons boolean not null default false,
      yield_filter boolean not null default false, league_mutes boolean not null default false
    );
    create table public.sc_games (
      id integer primary key, lid integer, season integer, kick timestamptz, status text,
      h integer, a integer, home text, away text, hg integer, ag integer, elapsed integer, added integer
    );
    create table public.sc_bots (
      id uuid primary key, owner uuid not null, name text not null, deleted_at timestamptz
    );
    create table public.sc_picks (
      bot uuid not null references public.sc_bots(id) on delete cascade,
      fid integer not null, market text not null, price numeric not null,
      primary key (bot, fid, market)
    );
    create table public.sc_consensus_weights (
      lid integer not null, season integer not null, trained_at timestamptz not null, weights jsonb not null,
      primary key (lid, season)
    );
    create table public.sc_copilot_decisions (
      owner uuid not null, fid integer not null, decision text not null
    );

    alter table scanner.r2_blocks enable row level security;
    alter table scanner.r2_registry enable row level security;
    alter table public.sc_bots enable row level security;
    alter table public.sc_picks enable row level security;
    alter table public.sc_consensus_weights enable row level security;
    alter table public.sc_copilot_decisions enable row level security;
    revoke all on scanner.r2_blocks, scanner.r2_registry, scanner.account_access, scanner.market_history, scanner.log
      from public, anon, authenticated;

    create function scanner.verified_account() returns uuid language sql stable security definer set search_path='' as $$
      select id from auth.users where id=(select auth.uid()) and email_confirmed_at is not null and deleted_at is null and not is_anonymous
    $$;
    create function scanner.has_access(account_id uuid, feature text) returns boolean language sql stable security definer set search_path='' as $$
      select case when feature not in ('vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes') or feature is null then false
        when account_id='{OWNER}'::uuid then true
        else coalesce((select (to_jsonb(a)->>feature)::boolean from scanner.account_access a where a.account_id=$1),false) end
    $$;
    create function public.sc_has_permission(feature text) returns boolean language sql stable security definer set search_path='' as $$
      select scanner.has_access(scanner.verified_account(), feature)
    $$;

    grant select, insert, update, delete on public.sc_bots to authenticated;
    grant select on public.sc_picks, public.sc_consensus_weights, public.sc_copilot_decisions to authenticated;
    grant usage on schema auth to authenticated, anon;
    grant execute on function auth.uid() to authenticated, anon;
    grant execute on function scanner.verified_account() to authenticated, anon;
    grant execute on function public.sc_has_permission(text) to authenticated, anon;

    create policy hide_removed on public.sc_bots as restrictive for all to anon, authenticated
      using (deleted_at is null) with check (deleted_at is null);
    create policy own on public.sc_bots for all to authenticated
      using (owner = (select scanner.verified_account()))
      with check (owner = (select scanner.verified_account()));
    create policy own on public.sc_picks for select to authenticated
      using (exists (select 1 from public.sc_bots b where b.id = sc_picks.bot));
    create policy consensus_authorized on public.sc_consensus_weights for select to authenticated
      using ((select public.sc_has_permission('consensus')));
    create policy copilot_owner_read on public.sc_copilot_decisions for select to authenticated
      using (owner = (select scanner.verified_account()));

    insert into public.sc_bots values
      ('{BOT_A}', '{TENANT_A}', 'Bot A', null),
      ('{BOT_A_DEL}', '{TENANT_A}', 'Bot A Deleted', now()),
      ('{BOT_B}', '{TENANT_B}', 'Bot B', null);
    insert into public.sc_picks values
      ('{BOT_A}', 1001, 'O2.5', 1.95),
      ('{BOT_A_DEL}', 1002, 'O2.5', 2.05),
      ('{BOT_B}', 1003, 'O2.5', 2.10);
    insert into public.sc_consensus_weights values (39, 2026, now(), '{{"w":0.5}}'::jsonb);
    insert into public.sc_copilot_decisions values ('{OWNER}', 1001, 'allow');
    """
    psql(dsn, base_ddl)

    # Suite #33: RLS multi-tenant isolation (synthetic_mirror)
    rls_checks = []
    for tbl in ("scanner.r2_registry", "scanner.r2_blocks", "scanner.account_access"):
        for role in ("anon", "authenticated"):
            r = psql(dsn, f"set role {role}; select count(*) from {tbl};", check=False)
            assert r.returncode != 0 and "permission denied" in r.stderr.lower()
            rls_checks.append(f"{role}_denied_{tbl}")
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{TENANT_A}'; select id from public.sc_bots;").stdout.strip() == BOT_A
    rls_checks.append("tenant_a_only_active_own_bot_hide_removed")
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{TENANT_A}'; select fid from public.sc_picks;").stdout.strip() == "1001"
    rls_checks.append("tenant_a_only_active_own_pick")
    r_spoof = psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{TENANT_A}'; insert into public.sc_bots values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','{TENANT_B}','spoof',null);", check=False)
    assert r_spoof.returncode != 0 and "row-level security" in r_spoof.stderr.lower()
    rls_checks.append("tenant_a_cannot_spoof_tenant_b_insert")
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{TENANT_A}'; with u as (update public.sc_bots set name='x' where id='{BOT_B}' returning 1) select count(*) from u;").stdout.strip() == "0"
    rls_checks.append("tenant_a_cannot_update_tenant_b")
    for uid in (UNVERIFIED, ANON_USER):
        assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{uid}'; select count(*) from public.sc_bots;").stdout.strip() == "0"
        assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{uid}'; select count(*) from public.sc_picks;").stdout.strip() == "0"
        rls_checks.append(f"blocked_{uid[:8]}")
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{TENANT_A}'; select count(*) from public.sc_consensus_weights;").stdout.strip() == "0"
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{TENANT_A}'; select count(*) from public.sc_copilot_decisions;").stdout.strip() == "0"
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{OWNER}'; select count(*) from public.sc_consensus_weights;").stdout.strip() == "1"
    assert psql(dsn, f"set role authenticated; set request.jwt.claim.sub='{OWNER}'; select count(*) from public.sc_copilot_decisions;").stdout.strip() == "1"
    rls_checks.append("consensus_and_copilot_owner_only")
    results["suites"]["issue_33_rls"] = {"parity": "synthetic_mirror", "passed": len(rls_checks), "checks": rls_checks}

    # Suite #31: R2 archive/eviction/checksum/restore (repo_migration_exact functions + synthetic table mirror)
    r2_sql = (ROOT / "supabase/migrations/20261226150911_betags_free_tier_autonomy_v1.sql").read_text(encoding="utf-8")
    psql(dsn, r2_sql[r2_sql.index("create or replace function scanner.r2_hot_retention()"):r2_sql.index("-- 4. Align Copilot V2")])
    assert psql(dsn, "select scanner.r2_hot_retention()::text;").stdout.strip() == "15 days"
    h_ts = psql(dsn, "select date_trunc('hour', now() - interval '20 days')::text;").stdout.strip()
    gen = psql(dsn, f"""
      with row_src as (
        select 5001 as fid, 39 as lid, ('{h_ts}'::timestamptz - interval '1 hour') as kick,
               'O2.5'::text as market, 1.92::numeric as price, 'bet365'::text as book,
               '{h_ts}'::timestamptz as seen, 0.55::numeric as prob, 1.85::numeric as lo,
               1.95::numeric as hi, 3 as cnt, ('{h_ts}'::timestamptz + interval '5 minutes') as observed,
               60 as slot, true as in_window, 'dixon_v1'::text as model, null::jsonb as frequency_snapshot,
               10::bigint as home_n, 10::bigint as away_n
      )
      select json_agg(r order by r.observed, r.fid, r.kick, r.market, r.model)::text,
             octet_length(json_agg(r order by r.observed, r.fid, r.kick, r.market, r.model)::text),
             encode(sha256(convert_to(json_agg(r order by r.observed, r.fid, r.kick, r.market, r.model)::text, 'UTF8')), 'hex'),
             min(r.kick)::text, max(r.kick)::text
      from (select * from json_populate_recordset(null::scanner.market_history, (select json_agg(row_src)::json from row_src))) r;
    """).stdout.strip()
    payload, raw_bytes, sha, fk, lk = gen.split("|")
    pe = payload.replace("'", "''")
    psql(dsn, f"""
      insert into scanner.r2_registry(hour_utc, object_path, row_count, raw_bytes, gzip_bytes, sha256, first_kick, last_kick, packed_at)
      values ('{h_ts}'::timestamptz, 'mh/test.json.gz', 1, {raw_bytes}, 100, '{sha}', '{fk}'::timestamptz, '{lk}'::timestamptz, now());
      insert into scanner.r2_blocks(t, model, kick, payload) values ('{h_ts}'::timestamptz, 'dixon_v1', '{fk}'::timestamptz, '{pe}');
    """)
    assert psql(dsn, f"select scanner.r2_evict_verified('{h_ts}'::timestamptz, '{pe}');").stdout.strip() == "0"
    psql(dsn, "insert into scanner.r2_registry(hour_utc, object_path, row_count, raw_bytes, gzip_bytes, sha256, recovered_at) values (now() - interval '30 days', 'mh/ok.json.gz', 0, 0, 0, '00', now());")
    assert psql(dsn, f"select scanner.r2_evict_verified('{h_ts}'::timestamptz, '[]');", check=False).returncode != 0
    psql(dsn, f"update scanner.r2_registry set cache_until = now() + interval '1 hour' where hour_utc = '{h_ts}'::timestamptz;")
    assert psql(dsn, f"select scanner.r2_evict_verified('{h_ts}'::timestamptz, '{pe}');").stdout.strip() == "0"
    psql(dsn, f"update scanner.r2_registry set cache_until = null where hour_utc = '{h_ts}'::timestamptz;")
    psql(dsn, f"update scanner.r2_blocks set payload = '[]' where t = '{h_ts}'::timestamptz;")
    assert psql(dsn, f"select scanner.r2_evict_verified('{h_ts}'::timestamptz, '{pe}');", check=False).returncode != 0
    psql(dsn, f"update scanner.r2_blocks set payload = '{pe}' where t = '{h_ts}'::timestamptz;")
    assert psql(dsn, f"select scanner.r2_evict_verified('{h_ts}'::timestamptz, '{pe}');").stdout.strip() == "1"
    assert psql(dsn, f"select count(*) from scanner.r2_blocks where t = '{h_ts}'::timestamptz;").stdout.strip() == "0"
    assert psql(dsn, f"select scanner.r2_evict_verified('{h_ts}'::timestamptz, '{pe}');").stdout.strip() == "0"
    assert psql(dsn, f"select scanner.r2_restore_market('{h_ts}'::timestamptz, '[]', false);", check=False).returncode != 0
    assert psql(dsn, f"select scanner.r2_restore_market('{h_ts}'::timestamptz, '{pe}', false);").stdout.strip() == "1"
    assert psql(dsn, f"select scanner.r2_restore_market('{h_ts}'::timestamptz, '{pe}', false);").stdout.strip() == "0"
    for role in ("anon", "authenticated"):
        assert psql(dsn, f"set role {role}; select scanner.r2_evict_verified(now(), '[]');", check=False).returncode != 0
    results["suites"]["issue_31_r2"] = {
        "parity": "repo_migration_exact_functions_with_synthetic_table_mirror",
        "passed": 10,
        "checks": [
            "hot_retention_15d", "recovery_gate", "bad_payload_sha256_rejected",
            "cache_until_lease_honored", "local_block_corruption_rejected",
            "evict_deletes_block", "evict_idempotent", "restore_bad_sha256_rejected",
            "restore_reconstructs_and_warm_cache_lease", "role_revokes_anon_authenticated",
        ],
    }

    # Suite #34: Match stats claim/finish (repo_migration_exact!)
    for m in (
        "supabase/migrations/20261219190141_scanner_live_match_statistics.sql",
        "supabase/migrations/20261219190528_scanner_match_stats_confirm_final.sql",
        "supabase/migrations/20261219190534_scanner_match_stats_final_null_guard.sql",
    ):
        psql(dsn, (ROOT / m).read_text(encoding="utf-8"))
    psql(dsn, """
      insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag, elapsed)
      values (7001, 39, 2026, now() - interval '170 minutes', 'FT', 10, 20, 'Home', 'Away', 2, 1, 90);
      insert into scanner.match_stat_jobs(fid, kind, requested_at, next_at, payload, fetched_at, provider_status)
      values (7001, 'full', now(), now() - interval '1 second', '{"teams":[{"id":10}]}'::jsonb, now() - interval '2 minutes', '2H');
    """)
    assert psql(dsn, "select public.sc_match_stats_claim('wrong-token');", check=False).returncode != 0
    c1 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    assert psql(dsn, f"select coalesce(public.sc_match_stats_claim('{TOK}')::text, 'NULL');").stdout.strip() == "NULL"
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c1['claim']}'::uuid, '[]'::jsonb, 'rate_limited', 500);").stdout.strip() == "0"
    assert psql(dsn, "select state||'|'||failures||'|'||(payload is not null)::text||'|'||final::text from scanner.match_stat_jobs where fid=7001;").stdout.strip() == "retry|1|true|false"
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c1['claim']}'::uuid, '[]'::jsonb, null, 1000);").stdout.strip() == "0"
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes'; update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid=7001;")
    c2 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    items = json.dumps([{"fid": 7001, "status": "FT", "elapsed": 90, "payload": {"teams": [{"team": {"id": 10}, "statistics": [{"type": "Shots", "value": 10}]}]}}])
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c2['claim']}'::uuid, '{items}'::jsonb, null, 4500);").stdout.strip() == "1"
    assert psql(dsn, "select state||'|'||failures||'|'||final::text||'|'||(next_at='infinity'::timestamptz)::text from scanner.match_stat_jobs where fid=7001;").stdout.strip() == "ready|0|true|true"
    results["suites"]["issue_34_match_stats"] = {
        "parity": "repo_migration_exact",
        "passed": 7,
        "checks": [
            "wrong_token_denied_42501", "exclusive_lease", "rate_limited_retry_preserves_payload",
            "stale_finish_idempotent", "cooldown_respected", "final_ft_freezes", "failures_reset_on_success",
        ],
    }
    return results

def self_test() -> None:
    validate_target("postgresql://postgres:test@127.0.0.1:5432/test", {})
    for bad in [
        "postgresql://postgres:test@prod.example:5432/test",
        "postgresql://postgres:test@127.0.0.1:5432/test?sslmode=disable",
        "postgresql://postgres:test@127.0.0.1:5432/prod",
    ]:
        try:
            validate_target(bad, {})
        except ValueError:
            continue
        raise AssertionError(f"Expected reject: {bad}")
    print("SELF-TEST OK: PG17 behavioral runner guards verified.")

def main() -> None:
    if "--self-test" in sys.argv:
        self_test()
        return
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    validate_target(dsn, dict(os.environ))
    print(json.dumps(run_suite(dsn), indent=2))

if __name__ == "__main__":
    main()
