#!/usr/bin/env python3
"""Isolated PostgreSQL 17 migration replay diagnostic harness (Issue #21 / T1).

Safety:
- Refuses non-localhost hosts, query strings, fragments, missing ports, and libpq redirect env vars.
- Runs psql -X --single-transaction -v ON_ERROR_STOP=1.
- Never edits applied migrations or removes guards.
- Stubs/synthetic seeds are strictly for replay dependency mapping, NOT parity proof.
"""
import os
import pathlib
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
MIGRATIONS = ROOT / "supabase" / "migrations"
FIXTURES = ROOT / "tests" / "isolated-replay-fixtures.sql"
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = (
    "PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE",
    "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING",
)

SEED_BEFORE = {
    # Exact synthetic precondition for 20261217021600 (requires 1 distinct non-null browser_id).
    "20261217021600_scanner_private_telegram.sql": (
        "insert into public.sc_bots(browser_id, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, active) "
        "values ('synthetic-browser-seed', 'Synthetic Seed', array[39], array['1'], 55, 100, 1.01, 100, 0, 1000, 'all', false);"
    ),
}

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

def psql(dsn: str, sql: str, single_tx: bool = False) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    cmd = ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-q"]
    if single_tx:
        cmd.append("--single-transaction")
    cmd.extend(["-f", "-"])
    return subprocess.run(cmd, input=sql, text=True, capture_output=True, env=env)

def classify(err: str) -> str:
    low = err.lower()
    if "ambiguous source" in low or "unrecognized configuration parameter" in low:
        return "seed_precondition"
    if "unexpected" in low and "version" in low:
        return "version_guard"
    if "does not exist" in low:
        if "relation " in low or "type " in low or "function " in low:
            return "missing_object_or_cascade"
        return "missing_column_or_constraint"
    return "other"

def run_replay(dsn: str, seeded: bool) -> tuple[int, list[tuple[str, str, str]]]:
    stub = psql(dsn, FIXTURES.read_text(encoding="utf-8"))
    if stub.returncode != 0:
        sys.exit(f"Stub load failed:\n{stub.stderr}")
    ok = 0
    fails: list[tuple[str, str, str]] = []
    for f in sorted(MIGRATIONS.glob("*.sql")):
        if seeded and f.name in SEED_BEFORE:
            sr = psql(dsn, SEED_BEFORE[f.name], single_tx=True)
            if sr.returncode != 0:
                sys.stderr.write(f"WARN seed for {f.name}: {sr.stderr.strip()}\n")
        r = psql(dsn, f.read_text(encoding="utf-8", errors="ignore"), single_tx=True)
        if r.returncode == 0:
            ok += 1
        else:
            line = next((ln.strip() for ln in r.stderr.splitlines() if "ERROR:" in ln), r.stderr.strip())
            fails.append((f.name, classify(line), line))
    return ok, fails

def self_test() -> None:
    validate_target("postgresql://postgres:test@127.0.0.1:5432/postgres", {})
    for bad_dsn, bad_env in [
        ("postgresql://postgres:test@prod.example:5432/postgres", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres?host=evil", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/prod", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres", {"PGSERVICE": "prod"}),
    ]:
        try:
            validate_target(bad_dsn, bad_env)
        except ValueError:
            continue
        raise AssertionError(f"Expected rejection for {bad_dsn!r} {bad_env!r}")
    assert FIXTURES.read_text(encoding="utf-8").strip()
    assert len(list(MIGRATIONS.glob("*.sql"))) > 0
    print("SELF-TEST OK: isolated PG17 replay guards verified.")

def main() -> None:
    if "--self-test" in sys.argv:
        self_test()
        return
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    validate_target(dsn, dict(os.environ))
    seeded = "--seeded" in sys.argv
    ok, fails = run_replay(dsn, seeded=seeded)
    mode = "SEEDED" if seeded else "RAW"
    print(f"PG17 REPLAY ({mode}): ok={ok}, fail={len(fails)}, total={ok + len(fails)}")
    for name, cat, line in fails:
        print(f"  [{cat}] {name}: {line}")

if __name__ == "__main__":
    main()
