#!/usr/bin/env python3
"""Isolated PostgreSQL 17 migration replay diagnostic harness (Issue #21 / T1).

Safety:
- Refuses non-localhost hosts, query strings, fragments, missing ports, and libpq redirect env vars.
- Refuses non-empty / reused databases (checks pg_class, pg_proc, and scanner schema before loading stubs).
- Runs psql -X --single-transaction -v ON_ERROR_STOP=1.
- Never edits applied migrations or removes guards.
- Stubs/synthetic seeds are strictly for replay dependency mapping, NOT parity proof.
- With --check-baseline, fails CI on ANY new or changed migration failure while logging improvements.
"""
import json
import os
import pathlib
import re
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
    "20261217021600_scanner_private_telegram.sql": (
        "insert into public.sc_bots(browser_id, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, active) "
        "values ('synthetic-browser-seed', 'Synthetic Seed', array[39], array['1'], 55, 100, 1.01, 100, 0, 1000, 'all', false);"
    ),
}

def normalize_error(line: str) -> str:
    m = re.search(r"(ERROR:.*)", line)
    return m.group(1).strip() if m else line.strip()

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

def psql(dsn: str, sql: str, single_tx: bool = False, tuples_only: bool = False) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    cmd = ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1"]
    if tuples_only:
        cmd.extend(["-t", "-A"])
    else:
        cmd.append("-q")
    if single_tx:
        cmd.append("--single-transaction")
    cmd.extend(["-f", "-"])
    return subprocess.run(cmd, input=sql, text=True, capture_output=True, env=env)

def assert_empty_ephemeral_db(dsn: str) -> None:
    check_sql = """
    select count(*) from (
      select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
       where n.nspname in ('public', 'scanner', 'auth', 'vault', 'net', 'cron')
         and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
      union all
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname in ('public', 'scanner') and p.prokind = 'f'
      union all
      select 1 from pg_namespace where nspname = 'scanner'
    ) existing;
    """
    r = psql(dsn, check_sql, tuples_only=True)
    if r.returncode != 0:
        raise RuntimeError(f"Failed to verify empty ephemeral database:\n{r.stderr}")
    existing = int((r.stdout or "0").strip() or "0")
    if existing != 0:
        raise ValueError(f"Refused: target database is NOT empty ({existing} pre-existing objects/schemas found).")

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

def compare_baseline(actual_fails: list[tuple[str, str, str]], baseline_data: dict) -> tuple[list[str], list[str], list[str]]:
    known = baseline_data["known_failures"]
    actual_map = {name: {"category": cat, "error": normalize_error(err)} for name, cat, err in actual_fails}
    regressions = []
    changed = []
    improved = []
    for name, info in sorted(actual_map.items()):
        if name not in known:
            regressions.append(f"NEW FAILURE [{info['category']}] {name}: {info['error']}")
        elif known[name]["category"] != info["category"] or known[name]["error"] != info["error"]:
            changed.append(
                f"CHANGED FAILURE {name}:\n  expected: [{known[name]['category']}] {known[name]['error']}\n"
                f"  actual:   [{info['category']}] {info['error']}"
            )
    for name in sorted(known):
        if name not in actual_map:
            improved.append(f"IMPROVED (now passes): {name}")
    return regressions, changed, improved

def run_replay(dsn: str, seeded: bool) -> tuple[int, list[tuple[str, str, str]]]:
    assert_empty_ephemeral_db(dsn)
    stub = psql(dsn, FIXTURES.read_text(encoding="utf-8"))
    if stub.returncode != 0:
        sys.exit(f"Stub load failed:\n{stub.stderr}")
    ok = 0
    fails: list[tuple[str, str, str]] = []
    for f in sorted(MIGRATIONS.glob("*.sql")):
        if seeded and f.name in SEED_BEFORE:
            sr = psql(dsn, SEED_BEFORE[f.name], single_tx=True)
            if sr.returncode != 0:
                sys.stderr.write(f"FAIL seed for {f.name}: {sr.stderr.strip()}\n")
                sys.exit(1)
        r = psql(dsn, f.read_text(encoding="utf-8", errors="ignore"), single_tx=True)
        if r.returncode == 0:
            ok += 1
        else:
            line = next((ln.strip() for ln in r.stderr.splitlines() if "ERROR:" in ln), r.stderr.strip())
            fails.append((f.name, classify(line), normalize_error(line)))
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
    assert normalize_error("psql:<stdin>:12: ERROR:  boom") == "ERROR:  boom"
    # Baseline comparator checks: exact match, new regression, changed error, improvement.
    sample = {"known_failures": {"a.sql": {"category": "version_guard", "error": "ERROR:  old"}}}
    assert compare_baseline([("a.sql", "version_guard", "ERROR:  old")], sample) == ([], [], [])
    reg, chg, imp = compare_baseline([("a.sql", "version_guard", "ERROR:  new"), ("b.sql", "other", "ERROR:  x")], sample)
    assert len(reg) == 1 and len(chg) == 1 and len(imp) == 0
    reg2, chg2, imp2 = compare_baseline([], sample)
    assert len(reg2) == 0 and len(chg2) == 0 and len(imp2) == 1
    print("SELF-TEST OK: isolated PG17 replay guards + empty-DB contract + baseline comparator verified.")

def main() -> None:
    if "--self-test" in sys.argv:
        self_test()
        return
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    validate_target(dsn, dict(os.environ))
    seeded = "--seeded" in sys.argv
    baseline_path = None
    if "--check-baseline" in sys.argv:
        idx = sys.argv.index("--check-baseline")
        baseline_path = pathlib.Path(sys.argv[idx + 1])

    ok, fails = run_replay(dsn, seeded=seeded)
    mode = "SEEDED" if seeded else "RAW"
    print(f"PG17 REPLAY ({mode}): ok={ok}, fail={len(fails)}, total={ok + len(fails)}")
    for name, cat, line in fails:
        print(f"  [{cat}] {name}: {line}")

    if baseline_path is not None:
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        regressions, changed, improved = compare_baseline(fails, baseline)
        for line in improved:
            print(line)
        if regressions or changed:
            for line in regressions + changed:
                sys.stderr.write(line + "\n")
            sys.exit(1)
        print(f"BASELINE CHECK OK: 0 new regressions, 0 changed errors, {len(improved)} improved.")

if __name__ == "__main__":
    main()
