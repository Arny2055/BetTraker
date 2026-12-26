#!/usr/bin/env python3
"""Verify supabase/migrations/20261226213000_match_stats_stage2_terminal_policy.sql
and its transactional rollback on a FRESH EMPTY ephemeral PG17 DB.
Optionally exercises REAL PostgREST HTTP RPC calls (--postgrest-url + --jwt-secret)
for both v7 (5-key JSON) and Stage 2 (7-key JSON), plus NOTIFY pgrst schema reload after rollback.
Refuses any non-empty database; NEVER runs DROP ... CASCADE.
"""
import base64
import hashlib
import hmac
import json
import os
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

ROOT = pathlib.Path(__file__).resolve().parent.parent
MIGRATION = ROOT / "supabase/migrations/20261226213000_match_stats_stage2_terminal_policy.sql"
ROLLBACK = ROOT / "docs/proposals/match-stats-stage2-rollback.sql"
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = ("PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE", "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING")
TOK = "synthetic-stage2-token"

def psql(dsn: str, sql: str, single_tx: bool = False, check: bool = True) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    cmd = ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-qAt"]
    if single_tx:
        cmd.append("--single-transaction")
    cmd.extend(["-f", "-"])
    r = subprocess.run(cmd, input=sql, text=True, capture_output=True, env=env)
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

def make_jwt(role: str, secret: str) -> str:
    b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode("ascii")
    h = b64(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
    p = b64(json.dumps({"role": role, "exp": int(time.time()) + 3600}, separators=(",", ":")).encode())
    sig = hmac.new(secret.encode(), f"{h}.{p}".encode(), hashlib.sha256).digest()
    return f"{h}.{p}.{b64(sig)}"

def http_rpc(base_url: str, fn: str, payload: dict, token: str) -> tuple[int, str]:
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/rpc/{fn}",
        data=json.dumps(payload).encode("utf-8"),
        method="POST",
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {token}",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, resp.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8")

def wait_postgrest(base_url: str, jwt: str) -> None:
    for _ in range(40):
        try:
            req = urllib.request.Request(f"{base_url.rstrip('/')}/", headers={"Authorization": f"Bearer {jwt}"})
            with urllib.request.urlopen(req, timeout=2) as r:
                if r.status == 200:
                    return
        except Exception:
            time.sleep(0.25)
    raise RuntimeError("PostgREST did not become ready")

def run_postgrest_checks(dsn: str, base_url: str, jwt_secret: str) -> None:
    srv_jwt = make_jwt("service_role", jwt_secret)
    anon_jwt = make_jwt("anon", jwt_secret)
    wait_postgrest(base_url, srv_jwt)
    # Trigger schema reload so PostgREST sees Stage 2 RPC right away.
    psql(dsn, "notify pgrst, 'reload schema';")
    time.sleep(0.8)

    # 1. anon role MUST be rejected (403/401).
    code, body = http_rpc(base_url, "sc_match_stats_claim", {"p_token": TOK}, anon_jwt)
    assert code in (401, 403), f"Expected anon 401/403, got {code}: {body}"

    # 2. Seed fresh fixture 8101 & 8102 for PostgREST HTTP RPC checks.
    psql(dsn, """
      insert into public.sc_games(id, lid, season, kick, status, h, a, elapsed) values
        (8101, 39, 2026, now() - interval '60 minutes', '2H', 11, 12, 55),
        (8102, 39, 2026, now() - interval '60 minutes', '2H', 13, 14, 55);
      insert into scanner.match_stat_jobs(fid, kind, requested_at, next_at) values
        (8101, 'full', now(), now() - interval '1 second'),
        (8102, 'full', now(), now() - interval '1 second');
      update scanner.match_stat_calls set finished_at = now() - interval '61 minutes';
    """)

    # 3. Real HTTP claim + literal v7 5-key JSON finish -> 200, unclassified_no_data.
    code, body = http_rpc(base_url, "sc_match_stats_claim", {"p_token": TOK}, srv_jwt)
    assert code == 200, f"PostgREST claim failed: {code} {body}"
    claim_v7 = json.loads(body)
    code, body = http_rpc(base_url, "sc_match_stats_finish", {
        "p_token": TOK,
        "p_claim": claim_v7["claim"],
        "p_items": [],
        "p_error": None,
        "p_remaining": 3500,
    }, srv_jwt)
    assert code == 200 and body.strip() == "0", f"PostgREST v7 5-arg finish failed: {code} {body}"
    assert psql(dsn, f"select error_category||'|'||unclassified_count from scanner.match_stat_calls where id='{claim_v7['claim']}'::uuid;").stdout.strip() == "unclassified_no_data|2"

    # 4. Real HTTP Stage 2 7-key JSON finish: invalid overlap -> 400 (22023), valid disjoint -> 200 (mixed_no_data).
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid in (8101,8102);")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    code, body = http_rpc(base_url, "sc_match_stats_claim", {"p_token": TOK}, srv_jwt)
    assert code == 200
    claim_s2 = json.loads(body)
    code_bad, body_bad = http_rpc(base_url, "sc_match_stats_finish", {
        "p_token": TOK, "p_claim": claim_s2["claim"], "p_items": [], "p_error": None, "p_remaining": 3499,
        "p_missing_fids": [8101], "p_no_coverage_fids": [8101],
    }, srv_jwt)
    assert code_bad == 400 and "22023" in body_bad, f"Expected 400/22023 overlap, got {code_bad}: {body_bad}"

    code_ok, body_ok = http_rpc(base_url, "sc_match_stats_finish", {
        "p_token": TOK, "p_claim": claim_s2["claim"], "p_items": [], "p_error": None, "p_remaining": 3498,
        "p_missing_fids": [8101], "p_no_coverage_fids": [8102],
    }, srv_jwt)
    assert code_ok == 200 and body_ok.strip() == "0", f"Stage 2 7-arg finish failed: {code_ok} {body_ok}"
    assert psql(dsn, f"select missing_count||'|'||no_coverage_count||'|'||error_category from scanner.match_stat_calls where id='{claim_s2['claim']}'::uuid;").stdout.strip() == "1|1|mixed_no_data"

def verify_postgrest_after_rollback(dsn: str, base_url: str, jwt_secret: str) -> None:
    srv_jwt = make_jwt("service_role", jwt_secret)
    # Wait for PostgREST to process NOTIFY pgrst, 'reload schema' emitted by rollback SQL.
    reloaded = False
    for _ in range(25):
        code, body = http_rpc(base_url, "sc_match_stats_finish", {
            "p_token": TOK, "p_claim": "00000000-0000-4000-8000-000000000000", "p_items": [], "p_error": None,
            "p_remaining": 3000, "p_missing_fids": [8101], "p_no_coverage_fids": None,
        }, srv_jwt)
        if code == 404 and "PGRST202" in body:
            reloaded = True
            break
        time.sleep(0.25)
    assert reloaded, "PostgREST did not reload schema after rollback NOTIFY pgrst"

    # Literal v7 5-key JSON call MUST succeed (200) on real PostgREST after rollback!
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid=8101;")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    code, body = http_rpc(base_url, "sc_match_stats_claim", {"p_token": TOK}, srv_jwt)
    assert code == 200, f"Post-rollback claim failed: {code} {body}"
    rb_claim = json.loads(body)
    code, body = http_rpc(base_url, "sc_match_stats_finish", {
        "p_token": TOK, "p_claim": rb_claim["claim"], "p_items": [], "p_error": None, "p_remaining": 3400,
    }, srv_jwt)
    assert code == 200 and body.strip() == "0", f"Post-rollback v7 5-arg HTTP call failed: {code} {body}"

def main() -> None:
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    for k in BLOCKED_ENV:
        if os.environ.get(k):
            sys.exit(f"Refused: {k} is set")
    p = urllib.parse.urlparse(dsn)
    if p.scheme not in {"postgres", "postgresql"} or p.hostname not in ALLOWED_HOSTS or p.query or p.fragment or p.port is None or p.path not in {"/postgres", "/test"}:
        sys.exit("Refused: invalid ephemeral TEST_DATABASE_URL")

    with_postgrest = "--with-postgrest" in sys.argv
    postgrest_url = "http://127.0.0.1:3000" if with_postgrest else None
    jwt_secret = None
    if "--postgrest-url" in sys.argv:
        postgrest_url = sys.argv[sys.argv.index("--postgrest-url") + 1]
    if "--jwt-secret" in sys.argv:
        jwt_secret = sys.argv[sys.argv.index("--jwt-secret") + 1]

    assert_empty_db(dsn)

    psql(dsn, f"""
      create extension if not exists pgcrypto;
      create schema scanner; create schema auth; create schema vault;
      do $$ begin
        create role anon nologin;
        create role authenticated nologin;
        create role service_role nologin;
        create role authenticator noinherit login password 'authenticator_test';
      exception when duplicate_object then null; end $$;
      grant anon, authenticated, service_role to authenticator;
      grant usage on schema public to anon, authenticated, service_role;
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
        psql(dsn, (ROOT / m).read_text(encoding="utf-8"), single_tx=True)

    # Apply the actual Stage 2 migration transactionally!
    psql(dsn, MIGRATION.read_text(encoding="utf-8"), single_tx=True)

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

    c = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8001], array[8001]);", check=False).returncode != 0
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000, array[9999], null);", check=False).returncode != 0

    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000);")
    assert psql(dsn, "select no_coverage_attempts||'|'||missing_attempts||'|'||unclassified_attempts||'|'||no_data_total_attempts from scanner.match_stat_jobs where fid=8002;").stdout.strip() == "0|0|1|1"
    assert psql(dsn, f"select error_category||'|'||unclassified_count from scanner.match_stat_calls where id='{c['claim']}'::uuid;").stdout.strip() == "unclassified_no_data|4"
    assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c['claim']}'::uuid, '[]'::jsonb, null, 4000);").stdout.strip() == "0"

    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now();")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    c2 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c2['claim']}'::uuid, '[]'::jsonb, 'rate_limited', 500);")
    assert psql(dsn, "select state||'|'||failures||'|'||no_data_total_attempts||'|'||(payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "retry|1|1|true"
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now();")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    c3 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c3['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8001], array[8003,8004]);")
    assert psql(dsn, f"select missing_count||'|'||no_coverage_count||'|'||unclassified_count||'|'||error_category from scanner.match_stat_calls where id='{c3['claim']}'::uuid;").stdout.strip() == "1|2|1|mixed_no_data"

    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now();")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    c4 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{c4['claim']}'::uuid, '[]'::jsonb, null, 4000, array[8002,8004], array[8001,8003]);")
    assert psql(dsn, "select state||'|'||fetch_frozen::text||'|'||(next_at='infinity'::timestamptz)::text from scanner.match_stat_jobs where fid=8001;").stdout.strip() == "terminal_no_coverage|true|true"
    assert psql(dsn, "select state||'|'||fetch_frozen::text||'|'||(payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "ready|true|true"
    assert psql(dsn, "select count(*) from scanner.match_stat_due();").stdout.strip() == "0"

    psql(dsn, "update public.sc_games set status='FT' where id=8001; update scanner.match_stat_jobs set requested_at=now() where fid=8001;")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    r1 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{r1['claim']}'::uuid, '[]'::jsonb, null, 4000, null, array[8001]);")
    psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid=8001;")
    psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
    r2 = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
    psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{r2['claim']}'::uuid, '[]'::jsonb, null, 4000, null, array[8001]);")
    assert psql(dsn, "select reactivation_count||'|'||fetch_frozen::text||'|'||state from scanner.match_stat_jobs where fid=8001;").stdout.strip() == "1|true|terminal_no_coverage"
    assert psql(dsn, "select count(*) from scanner.match_stat_due() where fid=8001;").stdout.strip() == "0"

    pgrst_name = f"pgrst-ci-stage2-{uuid.uuid4().hex[:8]}"
    pgrst_started = False
    if with_postgrest:
        subprocess.run([
            "docker", "run", "-d", "--rm", "--name", pgrst_name, "--network", "host",
            "-e", f"PGRST_DB_URI=postgres://authenticator:authenticator_test@127.0.0.1:{p.port}{p.path}",
            "-e", "PGRST_DB_SCHEMAS=public",
            "-e", "PGRST_DB_ANON_ROLE=anon",
            "-e", f"PGRST_JWT_SECRET={jwt_secret}",
            "-e", "PGRST_DB_CHANNEL=pgrst",
            "-e", "PGRST_SERVER_PORT=3000",
            "postgrest/postgrest:v12.2.3",
        ], check=True)
        pgrst_started = True
    try:
        if postgrest_url and jwt_secret:
            run_postgrest_checks(dsn, postgrest_url, jwt_secret)

        # Full transactional rollback + NOTIFY pgrst, 'reload schema'
        psql(dsn, ROLLBACK.read_text(encoding="utf-8"))
        assert psql(dsn, "select has_function_privilege('anon', 'public.sc_match_stats_finish(text,uuid,jsonb,text,integer)', 'execute');").stdout.strip() == "f"
        assert psql(dsn, "select has_function_privilege('authenticated', 'public.sc_match_stats_finish(text,uuid,jsonb,text,integer)', 'execute');").stdout.strip() == "f"
        assert psql(dsn, "select has_function_privilege('service_role', 'public.sc_match_stats_finish(text,uuid,jsonb,text,integer)', 'execute');").stdout.strip() == "t"
        assert psql(dsn, "select has_function_privilege('authenticated', 'scanner.match_stat_due()', 'execute');").stdout.strip() == "f"
        # Verify frozen cached job fid=8003 (state='ready', fetch_frozen=true, next_at='infinity', final=false)
        # kept its payload AND received finite next_at from rollback, becoming eligible on demand WITHOUT manual next_at edits!
        assert psql(dsn, "select state||'|'||(payload is not null)::text||'|'||(next_at < 'infinity'::timestamptz)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "ready|true|true"
        psql(dsn, "update scanner.match_stat_jobs set requested_at=now() where fid=8003;")
        assert psql(dsn, "select count(*) from scanner.match_stat_due() where fid=8003;").stdout.strip() == "1", "Cached frozen job 8003 must be due after rollback on demand without manual next_at override"
        psql(dsn, "update scanner.match_stat_jobs set next_at=now()-interval '1 second', requested_at=now() where fid=8002;")
        psql(dsn, "update scanner.match_stat_calls set finished_at=now()-interval '61 minutes';")
        rb_c = json.loads(psql(dsn, f"select public.sc_match_stats_claim('{TOK}')::text;").stdout.strip())
        assert 8003 in [it["fid"] for it in rb_c["items"]], f"Expected cached job 8003 in post-rollback claim: {rb_c}"
        assert psql(dsn, f"select public.sc_match_stats_finish('{TOK}', '{rb_c['claim']}'::uuid, '[]'::jsonb, null, 4000);").stdout.strip() == "0"
        assert psql(dsn, "select (payload is not null)::text from scanner.match_stat_jobs where fid=8003;").stdout.strip() == "true"
        assert psql(dsn, "select count(*) from information_schema.columns where table_schema='scanner' and table_name='match_stat_calls' and column_name='unclassified_count';").stdout.strip() == "0"

        if postgrest_url and jwt_secret:
            verify_postgrest_after_rollback(dsn, postgrest_url, jwt_secret)
            print("STAGE 2 MIGRATION + REAL POSTGREST RPC + ROLLBACK SCHEMA RELOAD OK")
        else:
            print("STAGE 2 MIGRATION + ROLLBACK PG17 TEST OK")
    except Exception:
        if pgrst_started:
            lg = subprocess.run(["docker", "logs", pgrst_name], text=True, capture_output=True)
            sys.stderr.write("POSTGREST LOGS:\n" + lg.stdout + "\n" + lg.stderr + "\n")
        raise
    finally:
        if pgrst_started:
            subprocess.run(["docker", "rm", "-f", pgrst_name], capture_output=True)

if __name__ == "__main__":
    main()
