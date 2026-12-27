#!/usr/bin/env python3
"""Execute docs/validation-prospective-readiness.sql verbatim inside a FRESH DISPOSABLE empty localhost DB."""
import os
import pathlib
import subprocess
import sys
import urllib.parse
import uuid

ROOT = pathlib.Path(__file__).resolve().parent.parent
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = ("PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE", "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING")

def run_psql(dsn: str, sql: str, extra_opts: str | None = None, tuples_only: bool = False) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    if extra_opts:
        env["PGOPTIONS"] = extra_opts
    cmd = ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1"]
    if tuples_only:
        cmd.extend(["-t", "-A"])
    cmd.extend(["-f", "-"])
    return subprocess.run(cmd, input=sql, text=True, capture_output=True, env=env)

def main() -> None:
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    for k in BLOCKED_ENV:
        if os.environ.get(k):
            sys.exit(f"Refused: {k} is set")
    p = urllib.parse.urlparse(dsn)
    if p.scheme not in {"postgres", "postgresql"} or p.hostname not in ALLOWED_HOSTS or p.query or p.fragment or p.port is None or p.path not in {"/postgres", "/test"}:
        sys.exit("Refused: invalid ephemeral TEST_DATABASE_URL")

    q = (ROOT / "docs" / "validation-prospective-readiness.sql").read_text(encoding="utf-8").strip().rstrip(";")
    suite = (ROOT / "tests" / "validation-prospective-readiness.sql").read_text(encoding="utf-8")
    if suite.count("__READINESS_SQL__") != 7:
        sys.exit("Expected 7 __READINESS_SQL__ markers in tests/validation-prospective-readiness.sql")
    sql = suite.replace("__READINESS_SQL__", q)

    temp_db = f"ci_val_ready_{uuid.uuid4().hex[:8]}"
    temp_dsn = urllib.parse.urlunparse(p._replace(path=f"/{temp_db}"))
    cr = run_psql(dsn, f"create database {temp_db};")
    if cr.returncode != 0:
        sys.exit(f"Failed creating disposable DB: {cr.stderr}")
    try:
        chk = run_psql(temp_dsn, "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','p','v','m');", tuples_only=True)
        if chk.returncode != 0 or int((chk.stdout or "0").strip()) != 0:
            sys.exit(f"Refused: disposable DB {temp_db} is not empty")
        proc = run_psql(temp_dsn, sql, extra_opts="-c plpgsql.check_asserts=on")
        if proc.returncode != 0:
            sys.stderr.write(proc.stderr + "\n" + proc.stdout + "\n")
            sys.exit(proc.returncode)
        print(f"VALIDATION PROSPECTIVE READINESS SQL TEST OK (disposable DB {temp_db}: row-derived common_cohort, null-row safe, per-decision delivery_gap/multi-delivery/orphans, period filter, shared identity conflict, snapshot-only NO_EVIDENCE, repeat pair dedup, min>=50, gates=false)")
    finally:
        run_psql(dsn, f"drop database if exists {temp_db} with (force);")

if __name__ == "__main__":
    main()
