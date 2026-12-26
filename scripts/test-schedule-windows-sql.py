#!/usr/bin/env python3
"""Execute docs/schedule-windows-reconciliation.sql verbatim against synthetic tables in ephemeral localhost PostgreSQL."""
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
        sys.exit(f"Refused: invalid ephemeral TEST_DATABASE_URL")

    recon = (ROOT / "docs" / "schedule-windows-reconciliation.sql").read_text(encoding="utf-8")
    # Strip trailing semicolon and inject fixed cutoff clock (no logic changes).
    recon = recon.strip().rstrip(";")
    needle = "select now() as as_of"
    if recon.count(needle) != 1:
        sys.exit("Expected exactly one 'select now() as as_of' in docs/schedule-windows-reconciliation.sql")
    recon_fixed = recon.replace(needle, "select '2026-12-26T18:00:00Z'::timestamptz as as_of")
    # Remove outer ORDER BY inside subquery? PostgreSQL permits ORDER BY in subquery.
    suite = (ROOT / "tests" / "schedule-windows.sql").read_text(encoding="utf-8")
    if suite.count("__RECON_SQL__") != 1:
        sys.exit("Expected exactly one __RECON_SQL__ marker in tests/schedule-windows.sql")
    sql = suite.replace("__RECON_SQL__", recon_fixed)

    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    env["PGOPTIONS"] = "-c plpgsql.check_asserts=on"
    proc = subprocess.run(["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-f", "-"], input=sql, text=True, capture_output=True, env=env)
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr + "\n" + proc.stdout + "\n")
        sys.exit(proc.returncode)
    print(proc.stdout.strip())

if __name__ == "__main__":
    main()
