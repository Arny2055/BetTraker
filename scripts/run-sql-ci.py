#!/usr/bin/env python3
"""Run isolated behavioral SQL tests against an ephemeral localhost PostgreSQL 15 instance.

Safety: refuses any connection URL whose host is not localhost / 127.0.0.1 / ::1.
Extracts verbatim function definitions directly from supabase/migrations/*.sql so CI tests
the exact repository SQL without duplicating logic or accessing production.
"""
import os
import pathlib
import re
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
MIGRATIONS = ROOT / "supabase" / "migrations"
TESTS = ROOT / "tests"

ALLOWED_HOSTS = {"localhost", "127.0.0.1", "::1"}

BOOTSTRAP_TYPES = """
create schema if not exists scanner;
create table if not exists public.sc_bots (
  id uuid,
  freq_over_min numeric,
  freq_over_max numeric,
  freq_under_min numeric,
  freq_under_max numeric,
  freq_yes_min numeric,
  freq_yes_max numeric,
  freq_no_min numeric,
  freq_no_max numeric
);
create table if not exists scanner.live_paper_picks (
  fid integer,
  lid integer,
  period text,
  kick timestamptz,
  home_name text,
  away_name text,
  hg integer,
  ag integer,
  minute integer,
  line numeric,
  price numeric,
  probability double precision,
  ev double precision
);
"""

FUNCTION_SOURCES = [
    ("20261218051132_betags_bot_venue_frequency_rules.sql", "scanner.frequency_rules_enabled"),
    ("20261218051132_betags_bot_venue_frequency_rules.sql", "scanner.frequency_pass"),
    ("20261220043440_live_paper_bots_owner_trial.sql", "scanner.live_paper_result"),
    ("20261220044057_live_paper_adjustable_minutes_and_prices.sql", "scanner.live_paper_offer"),
    ("20261220044952_owner_live_paper_phone_notifications.sql", "scanner.live_paper_push_payload"),
]

TIER_A_SUITES = [
    "venue_frequency.sql",
    "live-paper.sql",
    "live-paper-push.sql",
]


def extract_function(filename: str, qualified_name: str) -> str:
    text = (MIGRATIONS / filename).read_text(encoding="utf-8")
    pattern = re.compile(
        rf"create\s+(?:or\s+replace\s+)?function\s+{re.escape(qualified_name)}\s*\(",
        re.IGNORECASE,
    )
    match = pattern.search(text)
    if not match:
        raise RuntimeError(f"Could not find {qualified_name} in {filename}")
    start = match.start()
    dollar_match = re.search(r"as\s+(\$[a-zA-Z0-9_]*\$)", text[start:], re.IGNORECASE)
    if not dollar_match:
        raise RuntimeError(f"Could not find dollar-quoted body for {qualified_name} in {filename}")
    tag = dollar_match.group(1)
    body_start = start + dollar_match.end()
    body_end = text.find(tag, body_start)
    if body_end < 0:
        raise RuntimeError(f"Unterminated dollar-quoted body {tag} for {qualified_name}")
    semi = text.find(";", body_end + len(tag))
    if semi < 0:
        raise RuntimeError(f"Missing trailing semicolon for {qualified_name}")
    return text[start : semi + 1]


def run_psql(dsn: str, sql: str, label: str) -> None:
    proc = subprocess.run(
        ["psql", dsn, "-v", "ON_ERROR_STOP=1", "-q", "-f", "-"],
        input=sql,
        text=True,
        capture_output=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(f"FAIL {label}:\n{proc.stderr}\n{proc.stdout}\n")
        sys.exit(1)
    print(f"PASS {label}")


def check_static_balance() -> None:
    sql_files = sorted(TESTS.glob("*.sql"))
    if len(sql_files) != 11:
        print(f"NOTE: found {len(sql_files)} SQL files in tests/")
    for p in sql_files:
        text = p.read_text(encoding="utf-8")
        if not text.strip():
            raise RuntimeError(f"Empty SQL test file: {p.name}")
        has_begin = bool(re.search(r"^\s*begin\s*;", text, re.I | re.M))
        has_rollback = bool(re.search(r"\brollback\s*;", text, re.I))
        if has_begin and not has_rollback:
            raise RuntimeError(f"Unclosed BEGIN transaction in {p.name} (missing ROLLBACK;)")
    print(f"CHECK static hygiene (non-empty + BEGIN/ROLLBACK balance) on {len(sql_files)} SQL test files")


def main() -> None:
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    if not dsn:
        sys.stderr.write("ERROR: TEST_DATABASE_URL must be set to a localhost ephemeral PostgreSQL URL.\n")
        sys.exit(2)
    parsed = urllib.parse.urlparse(dsn)
    if parsed.scheme not in {"postgres", "postgresql"} or parsed.hostname not in ALLOWED_HOSTS:
        sys.stderr.write(f"REFUSED: TEST_DATABASE_URL host {parsed.hostname!r} is not localhost.\n")
        sys.exit(2)

    check_static_balance()

    run_psql(dsn, BOOTSTRAP_TYPES, "bootstrap minimal composite row types")
    for filename, fn_name in FUNCTION_SOURCES:
        ddl = extract_function(filename, fn_name)
        run_psql(dsn, ddl, f"load {fn_name} from {filename}")

    for suite in TIER_A_SUITES:
        sql = (TESTS / suite).read_text(encoding="utf-8")
        run_psql(dsn, sql, f"Tier A suite tests/{suite}")

    print(f"SQL CI OK: {len(TIER_A_SUITES)} behavioral suites executed on ephemeral PostgreSQL.")


if __name__ == "__main__":
    main()
