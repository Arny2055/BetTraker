#!/usr/bin/env python3
"""Verify docs/proposals/match-stats-stage2.sql and its transactional rollback on a FRESH EMPTY ephemeral PG17 DB.
Refuses any non-empty database; NEVER runs DROP ... CASCADE.
"""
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

def assert_empty_db(dsn: str) -> None:
    cnt = psql(dsn, """
      select count(*) from (
        select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
         where n.nspname in ('public','scanner','auth','vault') and c.relkind in ('r','p','v','m','S','f')
        union all
        select 1 from pg_namespace where nspname='scanner'
      ) t;
    """).stdout.strip()
    if int(cnt or "0") != 0:
        sys.exit(f"Refused: target database is NOT empty ({cnt} pre-existing objects found). Create a fresh disposable DB first.")

def main() -> None:
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    for k in BLOCKED_ENV:
        if os.environ.get(k):
            sys.exit(f"Refused: {k} is set")
    p = urllib.parse.urlparse(dsn)
    if p.scheme not in {"postgres", "postgresql"} or p.hostname not in ALLOWED_HOSTS or p.query or p.fragment or p.port is None or p.path not in {"/postgres", "/test"}:
        sys.exit("Refused: invalid ephemeral TEST_DATABASE_URL")

    assert_empty_db(dsn)

    psql(dsn, f"""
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

    psql(dsn, (ROOT / "docs/proposals/match-stats-stage2.sql").read_text(encoding="utf-8"))

    # Seed:
    # 8001 live 2H -> tests alternating missing/no_coverage hitting total budget=3, then single bounded FT reactivation (budget=2)
    # 8002 live 2H -> tests literal 5-arg v7 call (unclassified_no_data, NOT false no_coverage)
    # 8003 FT with prior valid payload -> tests transient preservation AND terminal freeze WITH payload preserved
    # 8004 live 2H -> tests mixed batch validation (valid item + missing + no_coverage + unclassified)
    psql(dsn, """
      insert into public.sc_games(id, lid, season, kick, status, h, a, elapsed) values
        (8001, 39, 2026, now() - interval '60 minutes', '2H', 1, 2, 55),
        (8002, 39, 2026, now() - interval '60 minutes', '2H', 3, 4, 55),
        (8003, 39, 2026, now() - interval '170 minutes', 'FT', 5, 6, 90),
        (8004, 39, 2026, now() - interval '60 minutes', '2H', 7, 8, 55);
      insert into scanner.match_stat_jobs(fid, kind, requested_at, next_at, payload, fetched_at, provider_status) values
        (8001, 'full', now(), now() - interval '1 second', null, null, null),
        (8002, 'full', now(), now() - interval '1 second', null, null, null),
        (8003, 'full', now(), now() - interval '1 second', '{"teams":[{"id":5}]}'::jsonb, now() - interval '2 minutes', '2H'),
        (8004, 'full', now(), now() - interval '1 second', null, null, null);
    """)

    # 1. Validation: overlapping / out-of-claim arrays MUST raise 22023 and leave claim open.
    c = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8001], array[8001]);", check=False).returncode != 0
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000, array[9999], null);", check=False).returncode != 0

    # 2. Literal 5-arg v7 call: MUST classify as 'unclassified_no_data', NEVER 'no_coverage' or 'missing'.
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000);")
    assert psql(dsn, "select no_coverage_attempts||'|'||missing_attempts||'|'||unclassified_attempts||'|'||no_data_total_attempts from scanner.match_stat_jobs where fid=8002;").stdout.strip() == "0|0|1|1"
    assert psql(dsn, f"select error_category||'|'||unclassified_count from scanner.match_stat_calls where id='{c['claim']}'::uuid;").stdout.strip() == "unclassified_no_data|4"
    # Stale duplicate finish returns 0 and does not double-increment.
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000);").stdout.strip() == "0"
    assert psql(dsn, "select unclassified_attempts from scanner.match_stat_jobs where fid=8002;").stdout.strip() == "1"

    # 3. Attempt 2: mixed batch with alternating categories (8001->missing, 8003->no_coverage, 8004->valid item, 8002->omitted/unclassified)
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now();")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    c2 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    # First check transient error keeps prior payload on 8003 and doesn't consume no_data_total_attempts.
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c2['claim']}'::uuid, '[]'::jsonb, 'rate_limited', 500);")
    assert psql(dsn, "select state||'|'||failures||'|'||no_data_total_attempts||'|'||(payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "retry|1|1|true"
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now();")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    c3 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c3['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8001], array[8003,8004]);")
    assert psql(dsn, f"select missing_count||'|'||no_coverage_count||'|'||unclassified_count||'|'||error_category from scanner.match_stat_calls where id='{c3['claim']}'::uuid;").stdout.strip() == "1|2|1|mixed_no_data"

    # 4. Attempt 3: total cap = 3 freezes ALL four (including 8003 WITH valid payload preserved as 'ready' + fetch_frozen=true!)
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now();")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    c4 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c4['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8002,8004], array[8001,8003]);")
    assert psql(dsn, "select state||'|'||fetch_frozen::text||'|'||(next_at='infinity'::timestamptz)::text from scanner.match_stat_jobs where fid=8001;").stdout.strip() == "terminal_no_coverage|true|true"
    assert psql(dsn, "select state||'|'||fetch_frozen::text||'|'||(payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "ready|true|true"
    # Even with viewer demand, 8003 (frozen at FT) and 8001 (frozen pre-FT) are NOT due.
    assert psql(dsn, "select count(*) from scanner.match_stat_due();").stdout.strip() == "0"

    # 5. Single bounded FT reactivation on 8001 (budget=2 -> freezes permanently after 2 attempts, reactivation_count=1).
    psql(dsn, "update public.sc_games set status='FT' where id=8001; update scanner.match_stat_jobs set requested_at=now() where fid=8001;")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    assert psql(dsn, "select count(*) from scanner.match_stat_due() where fid=8001;").stdout.strip() == "1"
    r1 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{r1['claim']}'::uuid, '[]'::jsonb, null, 4000, null, array[8001]);")
    assert psql(dsn, "select reactivation_count||'|'||fetch_frozen::text from scanner.match_stat_jobs where fid=8001;").stdout.strip() == "1|false"
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid=8001;")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    r2 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{r2['claim']}'::uuid, '[]'::jsonb, null, 4000, null, array[8001]);")
    assert psql(dsn, "select reactivation_count||'|'||fetch_frozen::text||'|'||state from scanner.match_stat_jobs where fid=8001;").stdout.strip() == "1|true|terminal_no_coverage"
    # Second reactivation MUST be refused!
    assert psql(dsn, "select count(*) from scanner.match_stat_due() where fid=8001;").stdout.strip() == "0"

    # 6. Full transactional rollback restores 5-arg finish, match_stat_due(), ACLs, and claim/due/finish behavior!
    psql(dsn, (ROOT / "docs/proposals/match-stats-stage2-rollback.sql").read_text(encoding="utf-8"))
    assert psql(dsn, "select has_function_privilege('anon', 'public.sc_match_stats_finish(text,uuid,jsonb,text,integer)', 'execute');").stdout.strip() == "f"
    assert psql(dsn, "select has_function_privilege('authenticated', 'public.sc_match_stats_finish(text,uuid,jsonb,text,integer)', 'execute');").stdout.strip() == "f"
    assert psql(dsn, "select has_function_privilege('service_role', 'public.sc_match_stats_finish(text,uuid,jsonb,text,integer)', 'execute');").stdout.strip() == "t"
    assert psql(dsn, "select has_function_privilege('authenticated', 'scanner.match_stat_due()', 'execute');").stdout.strip() == "f"
    # Real claim + due + 5-arg finish round-trip after rollback!
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid=8002;")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    rb_c = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{rb_c['claim']}'::uuid, '[]'::jsonb, null, 4000);").stdout.strip() == "0"
    assert psql(dsn, "select count(*) from information_schema.columns where table_schema='scanner' and table_name='match_stat_calls' and column_name='unclassified_count';").stdout.strip() == "0"
    print("STAGE 2 PROPOSAL PG17 TEST OK: empty-DB preflight, neutral 5-arg v7 compat, disjoint/claim validation, mixed batch, payload-preserving freeze, alternating budget cap, single FT reactivation, and full transactional rollback + ACLs verified.")

if __name__ == "__main__":
    main()
