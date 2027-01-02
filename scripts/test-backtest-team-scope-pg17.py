#!/usr/bin/env python3
"""Issue #154: Isolated PG17 + real PostgREST HTTP RPC + idempotent rollback verifier
for Backtesting profitable teams filter (docs/proposals/backtest-team-scope.sql).
Refuses any non-empty database; zero production data.
"""
import argparse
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
SQL_TEST = ROOT / "tests/backtest-team-scope.sql"
ROLLBACK = ROOT / "docs/proposals/backtest-team-scope-rollback.sql"
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = ("PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE", "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING")
ACCT_A = "22222222-2222-4222-8222-222222222222"
ACCT_B = "33333333-3333-4333-8333-333333333333"
BOT_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154"


def clean_env() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}


def psql_file(dsn: str, path: pathlib.Path) -> subprocess.CompletedProcess[str]:
    r = subprocess.run(
        ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-f", str(path)],
        cwd=str(ROOT), text=True, capture_output=True, env=clean_env()
    )
    if r.returncode != 0:
        raise RuntimeError(f"psql {path.name} failed:\nSTDOUT:\n{r.stdout}\nSTDERR:\n{r.stderr}")
    return r


def psql_sql(dsn: str, sql: str) -> str:
    r = subprocess.run(
        ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-qAt", "-f", "-"],
        input=sql, cwd=str(ROOT), text=True, capture_output=True, env=clean_env()
    )
    if r.returncode != 0:
        raise RuntimeError(f"psql query failed:\nSTDOUT:\n{r.stdout}\nSTDERR:\n{r.stderr}")
    return r.stdout.strip()


def assert_empty_db(dsn: str) -> None:
    cnt = psql_sql(dsn, """
      select count(*) from (
        select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
         where n.nspname in ('public','scanner','auth','vault') and c.relkind in ('r','p','v','m','S','f')
        union all
        select 1 from pg_namespace where nspname='scanner'
      ) t;
    """)
    if int(cnt or "0") != 0:
        sys.exit(f"Refused: target database is NOT empty ({cnt} pre-existing objects).")


def make_jwt(role: str, secret: str, sub: str | None = None) -> str:
    b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode("ascii")
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
    claims = {"role": role, "exp": int(time.time()) + 3600}
    if sub:
        claims["sub"] = sub
    payload = b64(json.dumps(claims, separators=(",", ":")).encode())
    sig = hmac.new(secret.encode(), f"{header}.{payload}".encode(), hashlib.sha256).digest()
    return f"{header}.{payload}.{b64(sig)}"


def http_rpc(base_url: str, fn: str, payload: dict, token: str) -> tuple[int, str]:
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/rpc/{fn}",
        data=json.dumps(payload).encode("utf-8"),
        method="POST",
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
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
    raise RuntimeError("PostgREST did not become ready in time")


def run_postgrest_http_checks(dsn: str, base_url: str, jwt_secret: str) -> None:
    anon_jwt = make_jwt("anon", jwt_secret)
    jwt_a = make_jwt("authenticated", jwt_secret, sub=ACCT_A)
    jwt_b = make_jwt("authenticated", jwt_secret, sub=ACCT_B)
    wait_postgrest(base_url, jwt_a)
    psql_sql(dsn, "notify pgrst, 'reload schema';")
    time.sleep(0.8)

    # 1. anon MUST be denied
    code, body = http_rpc(base_url, "sc_bt_team_scope", {"target": BOT_A, "operation": "get"}, anon_jwt)
    assert code in (401, 403), f"Expected anon 401/403, got {code}: {body}"

    # 2. Cross-account authenticated B MUST be denied (42501 -> 403)
    code, body = http_rpc(base_url, "sc_bt_team_scope", {"target": BOT_A, "operation": "get"}, jwt_b)
    assert code == 403, f"Expected cross-account 403, got {code}: {body}"

    # 3. Authenticated owner A calls real POST /rpc/sc_backtest_prices -> 200 with team_report
    code, body = http_rpc(base_url, "sc_backtest_prices", {
        "target": BOT_A, "first_day": "2026-01-01", "last_day": "2026-01-31", "house": None, "page_no": 0
    }, jwt_a)
    assert code == 200, f"PostgREST sc_backtest_prices failed: {code} {body}"
    rep = json.loads(body)
    assert rep["team_report"]["coverage"]["resolved_signals"] == 61
    assert rep["team_report"]["coverage"]["excluded_missing_id"] == 1
    assert rep["team_scope"]["permitted"] is True
    cur_rev = int(rep["team_scope"]["revision"])
    cur_lg_rev = int(rep["team_report"]["league_revision"])

    # 4. Authenticated owner A calls real POST /rpc/sc_bt_team_scope (apply mode='any') -> 200
    code, body = http_rpc(base_url, "sc_bt_team_scope", {
        "target": BOT_A,
        "operation": "apply",
        "first_day": "2026-01-01",
        "last_day": "2026-01-31",
        "house": None,
        "snapshot": rep["league_snapshot"],
        "team_snapshot": rep["team_report"]["team_snapshot"],
        "signature": rep["league_scope"]["signature"],
        "expected_revision": cur_rev,
        "expected_league_revision": cur_lg_rev,
        "match_mode": "any",
        "selected": [{"lid": 101, "market": "O", "team_id": 501, "side": "home"}],
        "min_sample": 2,
        "min_profit": 1.0,
        "min_yield": 10,
    }, jwt_a)
    assert code == 200, f"PostgREST sc_bt_team_scope apply failed: {code} {body}"
    applied = json.loads(body)
    assert applied["enabled"] is True and applied["effective_state"] == "active" and applied["match_mode"] == "any"
    assert int(applied["revision"]) == cur_rev + 1

    # 5. Authenticated owner A calls real POST /rpc/sc_bt_team_scope (reset) -> 200, preserves bt_league_scope!
    code, body = http_rpc(base_url, "sc_bt_team_scope", {
        "target": BOT_A, "operation": "reset", "expected_revision": applied["revision"]
    }, jwt_a)
    assert code == 200, f"PostgREST sc_bt_team_scope reset failed: {code} {body}"
    reset_st = json.loads(body)
    assert reset_st["enabled"] is False and reset_st["effective_state"] == "off"

    code, body = http_rpc(base_url, "sc_bt_league_scope", {"target": BOT_A, "operation": "get"}, jwt_a)
    assert code == 200 and json.loads(body)["selection"] == {"O": [101]}, f"League scope altered after team reset: {body}"


def verify_postgrest_after_rollback(dsn: str, base_url: str, jwt_secret: str) -> None:
    jwt_a = make_jwt("authenticated", jwt_secret, sub=ACCT_A)
    psql_sql(dsn, "notify pgrst, 'reload schema';")
    time.sleep(1.0)
    code, body = http_rpc(base_url, "sc_bt_team_scope", {"target": BOT_A, "operation": "get"}, jwt_a)
    assert code == 404, f"Expected 404 on sc_bt_team_scope after rollback reload, got {code}: {body}"
    code, body = http_rpc(base_url, "sc_bt_league_scope", {"target": BOT_A, "operation": "get"}, jwt_a)
    assert code == 200 and json.loads(body)["selection"] == {"O": [101]}, f"Expected league scope intact after rollback: {code} {body}"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--with-postgrest", action="store_true")
    parser.add_argument("--jwt-secret", default="synthetic-ci-jwt-secret-32-chars-ok")
    parser.add_argument("--postgrest-port", type=int, default=3005)
    args = parser.parse_args()

    dsn = os.environ.get("TEST_DATABASE_URL", "")
    if not dsn:
        sys.exit("TEST_DATABASE_URL is required (must point to an empty local PG17 DB)")
    parsed = urllib.parse.urlparse(dsn)
    if parsed.hostname not in ALLOWED_HOSTS:
        sys.exit(f"Refused non-local host: {parsed.hostname}")

    assert_empty_db(dsn)
    res = psql_file(dsn, SQL_TEST)
    for line in (res.stderr + "\n" + res.stdout).splitlines():
        if "TIMING:" in line or "Execution Time:" in line or "Planning Time:" in line or "Index Scan" in line:
            print(line)

    pgrst_name = f"pgrst-ci-teamscope-{uuid.uuid4().hex[:8]}"
    pgrst_started = False
    base_url = f"http://127.0.0.1:{args.postgrest_port}"
    if args.with_postgrest:
        subprocess.run([
            "docker", "run", "-d", "--rm", "--name", pgrst_name, "--network", "host",
            "-e", f"PGRST_DB_URI=postgres://authenticator:authenticator_test@127.0.0.1:{parsed.port or 5432}{parsed.path}",
            "-e", "PGRST_DB_SCHEMAS=public",
            "-e", "PGRST_DB_ANON_ROLE=anon",
            "-e", f"PGRST_JWT_SECRET={args.jwt_secret}",
            "-e", "PGRST_DB_CHANNEL=pgrst",
            "-e", f"PGRST_SERVER_PORT={args.postgrest_port}",
            "postgrest/postgrest:v12.2.3",
        ], check=True, stdout=subprocess.DEVNULL)
        pgrst_started = True

    try:
        if args.with_postgrest:
            run_postgrest_http_checks(dsn, base_url, args.jwt_secret)

        # Idempotent rollback (execute TWICE!)
        psql_file(dsn, ROLLBACK)
        psql_file(dsn, ROLLBACK)

        assert psql_sql(dsn, "select to_regclass('scanner.bt_team_scope') is null;") == "t"
        assert psql_sql(dsn, "select to_regprocedure('public.sc_bt_team_scope(uuid,text,date,date,text,text,text,text,bigint,bigint,text,jsonb,integer,numeric,numeric)') is null;") == "t"
        assert psql_sql(dsn, "select count(*) from information_schema.columns where table_schema='scanner' and table_name='account_access' and column_name='team_scope';") == "0"
        assert psql_sql(dsn, f"select selection::text from scanner.bt_league_scope where bot='{BOT_A}';") == '{"O": [101]}'
        assert psql_sql(dsn, f"select profit from public.sc_picks where bot='{BOT_A}' and fid=999001;") == "1.10"

        if args.with_postgrest:
            verify_postgrest_after_rollback(dsn, base_url, args.jwt_secret)
            print("ISSUE #154 PG17 + REAL POSTGREST HTTP RPC + DOUBLE ROLLBACK OK")
        else:
            print("ISSUE #154 PG17 + DOUBLE ROLLBACK OK")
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
