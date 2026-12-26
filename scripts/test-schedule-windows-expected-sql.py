#!/usr/bin/env python3
"""Execute docs/schedule-windows-expected.sql verbatim against synthetic tables in ephemeral localhost PostgreSQL."""
import os
import pathlib
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}
BLOCKED_ENV = ("PGHOST", "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGPASSFILE", "PGPORT", "PGDATABASE", "PGOPTIONS", "PGSYSCONFDIR", "PGCLIENTENCODING")

def main() -> None:
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    for k in BLOCKED_ENV:
        if os.environ.get(k):
            sys.exit(f"Refused: {k} is set")
    parsed = urllib.parse.urlparse(dsn)
    if parsed.scheme not in {"postgres", "postgresql"} or parsed.hostname not in ALLOWED_HOSTS or parsed.query or parsed.fragment or parsed.port is None or parsed.path not in {"/postgres", "/test"}:
        sys.exit("Refused: invalid ephemeral TEST_DATABASE_URL")

    q = (ROOT / "docs" / "schedule-windows-expected.sql").read_text(encoding="utf-8").strip().rstrip(";")
    needle = "now() as as_of"
    if q.count(needle) != 1:
        sys.exit("Expected exactly one 'select now() as as_of' in docs/schedule-windows-expected.sql")
    q_fixed = q.replace(needle, "'2026-12-26T18:00:00Z'::timestamptz as as_of").replace("(now() - interval '14 days')", "('2026-12-26T18:00:00Z'::timestamptz - interval '14 days')").replace("(now() + interval '48 hours')", "('2026-12-26T18:00:00Z'::timestamptz + interval '48 hours')").replace("(now() - interval '15 days')", "('2026-12-26T18:00:00Z'::timestamptz - interval '15 days')")
    suite = (ROOT / "tests" / "schedule-windows-expected.sql").read_text(encoding="utf-8")
    if suite.count("__EXPECTED_SQL__") != 1:
        sys.exit("Expected exactly one __EXPECTED_SQL__ marker")
    sql = suite.replace("__EXPECTED_SQL__", q_fixed)

    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    env["PGOPTIONS"] = "-c plpgsql.check_asserts=on"
    proc = subprocess.run(["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-f", "-"], input=sql, text=True, capture_output=True, env=env)
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr + "\n" + proc.stdout + "\n")
        sys.exit(proc.returncode)
    print(proc.stdout.strip())

if __name__ == "__main__":
    main()
