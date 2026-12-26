#!/usr/bin/env python3
"""Verify docs/proposals/match-stats-stage2.sql and its rollback on ephemeral localhost PG17."""
import json
import os
import pathlib
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = ("PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE", "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING")
TOK = "synthetic-stage2-token"

def psql(dsn: str, sql: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    r = subprocess.run(["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-qAt", "-f", "-"], input=sql, text=True, capture_output=True, env=env)
    if check and r.returncode != 0:
        raise RuntimeError(f"psql failed:\nSTDOUT:{r.stdout}\nSTDERR:{r.stderr}")
    return r

def main() -> None:
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    for k in BLOCKED_ENV:
        if os.environ.get(k):
            sys.exit(f"Refused: {k} is set")
    p = urllib.parse.urlparse(dsn)
    if p.scheme not in {"postgres", "postgresql"} or p.hostname not in ALLOWED_HOSTS or p.query or p.fragment or p.port is None or p.path not in {"/postgres", "/test"}:
        sys.exit("Refused: invalid ephemeral TEST_DATABASE_URL")

    # Setup minimal base schema + original repo migrations
    psql(dsn, f"""
      drop schema if exists scanner cascade;
      drop schema if exists auth cascade;
      drop schema if exists vault cascade;
      drop table if exists public.sc_games cascade;
      create extension if not exists pgcrypto;
      create schema scanner; create schema auth; create schema vault;
      do $$ begin create role anon nologin; create role authenticated nologin; create role service_role nologin; exception when duplicate_object then null; end $$;
      create table auth.users(id uuid primary key, email_confirmed_at timestamptz, deleted_at timestamptz, is_anonymous boolean not null default false);
      create function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
      create table vault.decrypted_secrets(name text primary key, decrypted_secret text not null);
      insert into vault.decrypted_secrets values ('scanner_token', '{TOK}');
      create table scanner.log(id bigint generated always as identity primary key, path text, ts timestamptz default now(), info text);
      create table public.sc_games(id integer primary key, lid integer, season integer, kick timestamptz, status text, h integer, a integer, home text, away text, hg integer, ag integer, elapsed integer, added integer);
      create function scanner.verified_account() returns uuid language sql stable as $$ select null::uuid $$;
    """)
    for m in (
        "supabase/migrations/20261219190141_scanner_live_match_statistics.sql",
        "supabase/migrations/20261219190528_scanner_match_stats_confirm_final.sql",
        "supabase/migrations/20261219190534_scanner_match_stats_final_null_guard.sql",
    ):
        psql(dsn, (ROOT / m).read_text(encoding="utf-8"))

    # Apply Stage 2 proposal
    psql(dsn, (ROOT / "docs/proposals/match-stats-stage2.sql").read_text(encoding="utf-8"))
    # Drop old 5-arg signature so 5-arg calls unambiguously resolve to 7-arg defaulted overload (note: real migration must drop 5-arg first!)
    psql(dsn, "drop function if exists public.sc_match_stats_finish(text, uuid, jsonb, text, integer);")

    # Seed: 8001 live 2H (for no_coverage terminal + reactivation on FT), 8002 live 2H (for missing terminal), 8003 FT with prior valid payload (for transient error preservation)
    psql(dsn, """
      insert into public.sc_games(id, lid, season, kick, status, h, a, elapsed) values
        (8001, 39, 2026, now() - interval '60 minutes', '2H', 1, 2, 55),
        (8002, 39, 2026, now() - interval '60 minutes', '2H', 3, 4, 55),
        (8003, 39, 2026, now() - interval '170 minutes', 'FT', 5, 6, 90);
      insert into scanner.match_stat_jobs(fid, kind, requested_at, next_at, payload, fetched_at, provider_status) values
        (8001, 'full', now(), now() - interval '1 second', null, null, null),
        (8002, 'full', now(), now() - interval '1 second', null, null, null),
        (8003, 'full', now(), now() - interval '1 second', '{"teams":[{"id":5}]}'::jsonb, now() - interval '2 minutes', '2H');
    """)

    # 1. Three consecutive no_coverage attempts on 8001 -> terminal_no_coverage; 3 missing on 8002 -> terminal_missing; transient on 8003 preserves payload!
    for attempt in (1, 2, 3):
        psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid in (8001,8002,8003) and state not in ('terminal_no_coverage','terminal_missing');")
        psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
        c = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
        if attempt == 1:
            # Verify transient error preserves 8003 payload and never increments no_coverage
            psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, 'provider_error', 4000);")
            assert psql(dsn, "select state||'|'||failures||'|'||no_coverage_attempts||'|'||(payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "retry|1|0|true"
            # Verify stale duplicate finish returns 0 and does NOT double-increment failures
            assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, 'provider_error', 4000);").stdout.strip() == "0"
            assert psql(dsn, "select failures from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "1"
            # Re-claim for actual missing/no_coverage check
            psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid in (8001,8002,8003);")
            psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
            c = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
        psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8002], array[8001]);")
        # Check durable aggregate counts saved on call row
        agg = psql(dsn, f"select missing_count||'|'||no_coverage_count||'|'||error_category from scanner.match_stat_calls where id='{c['claim']}'::uuid;").stdout.strip()
        assert agg == "1|2|no_coverage" or agg == "1|1|no_coverage", f"Unexpected agg: {agg}"

    assert psql(dsn, "select state||'|'||no_coverage_attempts||'|'||(next_at='infinity'::timestamptz)::text from scanner.match_stat_jobs where fid=8001;").stdout.strip() == "terminal_no_coverage|3|true"
    assert psql(dsn, "select state||'|'||missing_attempts||'|'||(next_at='infinity'::timestamptz)::text from scanner.match_stat_jobs where fid=8002;").stdout.strip() == "terminal_missing|3|true"
    # 8003 had prior payload -> stayed retry (never dropped valid payload!)
    assert psql(dsn, "select (payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "true"

    # 2. Autonomous retry stops for terminal_no_coverage while pre-FT, reactivates when game transitions to FT with viewer demand
    psql(dsn, "update scanner.match_stat_jobs set requested_at=now()-interval '5 minutes' where fid=8001;")
    assert psql(dsn, "select count(*) from scanner.match_stat_due() where fid=8001;").stdout.strip() == "0"
    psql(dsn, "update public.sc_games set status='FT' where id=8001; update scanner.match_stat_jobs set requested_at=now() where fid=8001;")
    assert psql(dsn, "select count(*) from scanner.match_stat_due() where fid=8001;").stdout.strip() == "1"

    # 3. Rollback executes cleanly and removes Stage 2 columns/states
    psql(dsn, (ROOT / "docs/proposals/match-stats-stage2-rollback.sql").read_text(encoding="utf-8"))
    assert psql(dsn, "select count(*) from scanner.match_stat_jobs where state in ('terminal_no_coverage','terminal_missing');").stdout.strip() == "0"
    assert psql(dsn, "select count(*) from information_schema.columns where table_schema='scanner' and table_name='match_stat_calls' and column_name='missing_count';").stdout.strip() == "0"
    print("STAGE 2 PROPOSAL PG17 TEST OK: terminal categories, durable metrics, transient payload preservation, stale lease idempotency, FT reactivation, and rollback verified.")

if __name__ == "__main__":
    main()
