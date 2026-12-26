#!/usr/bin/env python3
"""Execute query #3 of docs/capacity-and-recovery.sql verbatim against synthetic tables in ephemeral localhost PostgreSQL."""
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

    doc_sql = (ROOT / "docs" / "capacity-and-recovery.sql").read_text(encoding="utf-8")
    start = doc_sql.index("-- __ARCHIVE_SQL_START__") + len("-- __ARCHIVE_SQL_START__")
    end = doc_sql.index("-- __ARCHIVE_SQL_END__")
    snippet = doc_sql[start:end].strip()
    needle = "select now() as as_of"
    if snippet.count(needle) != 1:
        sys.exit("Expected exactly one 'select now() as as_of' in archive SQL block")
    snippet_fixed = snippet.replace(needle, "select '2026-12-26T18:00:00Z'::timestamptz as as_of")

    suite = (ROOT / "tests" / "capacity-recovery.sql").read_text(encoding="utf-8")
    sql = suite.replace("__ARCHIVE_SQL__", snippet_fixed)

    env = {k: v for k, v in os.environ.items() if k not in BLOCKED_ENV}
    env["PGOPTIONS"] = "-c plpgsql.check_asserts=on"
    proc = subprocess.run(["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-f", "-"], input=sql, text=True, capture_output=True, env=env)
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr + "\n" + proc.stdout + "\n")
        sys.exit(proc.returncode)
    print(proc.stdout.strip())

if __name__ == "__main__":
    main()
