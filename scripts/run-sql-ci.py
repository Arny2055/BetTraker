#!/usr/bin/env python3
"""Run isolated behavioral SQL tests against an ephemeral localhost PostgreSQL instance.

Safety:
- Refuses any URL with non-localhost host, query string, fragment, or libpq redirection env vars.
- Never use against SSH tunnels, proxies, or persistent local databases.
- Runs psql with -X (no .psqlrc) and plpgsql.check_asserts=on so ASSERT statements always execute.
- Verifies that every extracted function comes from the LATEST migration defining it in the repo.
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
BLOCKED_PG_ENV = (
    "PGHOST",
    "PGHOSTADDR",
    "PGSERVICE",
    "PGSERVICEFILE",
    "PGPASSFILE",
    "PGPORT",
    "PGDATABASE",
    "PGOPTIONS",
    "PGSYSCONFDIR",
    "PGCLIENTENCODING",
)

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
  model text,
  kick timestamptz,
  home_name text,
  away_name text,
  hg integer,
  ag integer,
  minute integer,
  line numeric,
  price numeric,
  probability double precision,
  ev double precision,
  provider_at timestamptz,
  captured_at timestamptz,
  recorded_at timestamptz
);
"""

# Exactly 5 functions extracted verbatim from their latest repository migrations:
# (4 tested functions + 1 helper dependency: scanner.frequency_rules_enabled).
FUNCTION_SOURCES = [
    ("20261218051132_betags_bot_venue_frequency_rules.sql", "scanner.frequency_rules_enabled"),
    ("20261218051132_betags_bot_venue_frequency_rules.sql", "scanner.frequency_pass"),
    ("20261220043440_live_paper_bots_owner_trial.sql", "scanner.live_paper_result"),
    ("20261220044057_live_paper_adjustable_minutes_and_prices.sql", "scanner.live_paper_offer"),
    ("20261220232403_live_owner_pilot_models_all_leagues.sql", "scanner.live_paper_push_payload"),
]

TIER_A_SUITES = [
    "venue_frequency.sql",
    "live-paper.sql",
    "live-paper-push.sql",
]


def find_defining_migrations(qualified_name: str) -> list[str]:
    pattern = re.compile(
        rf"create\s+(?:or\s+replace\s+)?function\s+{re.escape(qualified_name)}\s*\(",
        re.IGNORECASE,
    )
    hits = []
    for p in sorted(MIGRATIONS.glob("*.sql")):
        if pattern.search(p.read_text(encoding="utf-8")):
            hits.append(p.name)
    return hits


def assert_latest_sources() -> None:
    for filename, fn_name in FUNCTION_SOURCES:
        hits = find_defining_migrations(fn_name)
        if not hits:
            raise RuntimeError(f"No migration defines {fn_name}")
        if hits[-1] != filename:
            raise RuntimeError(
                f"Stale source for {fn_name}: configured {filename}, latest migration is {hits[-1]}"
            )
    print(f"CHECK latest-migration guard passed for {len(FUNCTION_SOURCES)} extracted functions")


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


def validate_ephemeral_target(dsn: str, env: dict[str, str]) -> None:
    for key in BLOCKED_PG_ENV:
        if env.get(key):
            raise ValueError(f"Refused: environment variable {key} is set and could redirect libpq.")
    if not dsn or any(ch.isspace() for ch in dsn) or ";" in dsn:
        raise ValueError("Refused: empty or malformed TEST_DATABASE_URL.")
    parsed = urllib.parse.urlparse(dsn)
    if parsed.scheme not in {"postgres", "postgresql"}:
        raise ValueError(f"Refused: scheme {parsed.scheme!r} is not postgres/postgresql.")
    if parsed.hostname not in ALLOWED_HOSTS:
        raise ValueError(f"Refused: host {parsed.hostname!r} is not localhost.")
    if parsed.query or parsed.fragment or parsed.params:
        raise ValueError("Refused: query strings, params, and fragments are forbidden in TEST_DATABASE_URL.")
    if parsed.port is None:
        raise ValueError("Refused: explicit port required in TEST_DATABASE_URL.")
    if parsed.path not in {"/postgres", "/test"}:
        raise ValueError(f"Refused: unexpected database name {parsed.path!r} (expected /postgres or /test).")


def run_psql(dsn: str, sql: str, label: str) -> None:
    child_env = {k: v for k, v in os.environ.items() if k not in BLOCKED_PG_ENV}
    child_env["PGOPTIONS"] = "-c plpgsql.check_asserts=on"
    proc = subprocess.run(
        ["psql", "-X", dsn, "-v", "ON_ERROR_STOP=1", "-q", "-f", "-"],
        input=sql,
        text=True,
        capture_output=True,
        env=child_env,
    )
    if proc.returncode != 0:
        sys.stderr.write(f"FAIL {label}:\n{proc.stderr}\n{proc.stdout}\n")
        sys.exit(1)
    print(f"PASS {label}")


def check_static_balance() -> None:
    sql_files = sorted(TESTS.glob("*.sql"))
    for p in sql_files:
        text = p.read_text(encoding="utf-8")
        if not text.strip():
            raise RuntimeError(f"Empty SQL test file: {p.name}")
        has_begin = bool(re.search(r"^\s*begin\s*;", text, re.I | re.M))
        has_rollback = bool(re.search(r"\brollback\s*;", text, re.I))
        if has_begin and not has_rollback:
            raise RuntimeError(f"Unclosed BEGIN transaction in {p.name} (missing ROLLBACK;)")
    print(f"CHECK static hygiene (non-empty + BEGIN/ROLLBACK balance) on {len(sql_files)} SQL test files")


def self_test() -> None:
    assert_latest_sources()
    check_static_balance()
    for _, fn_name in FUNCTION_SOURCES:
        assert extract_function(dict((n, f) for f, n in FUNCTION_SOURCES)[fn_name], fn_name)
    # Valid ephemeral URL passes.
    validate_ephemeral_target("postgresql://postgres:test@127.0.0.1:5432/postgres", {})
    # Dangerous targets MUST be rejected without opening any connection.
    bad_cases = [
        ("postgresql://postgres:test@remote.example:5432/postgres", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres?host=remote.example", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres?service=prod", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres#frag", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/prod", {}),
        ("postgresql://postgres:test@127.0.0.1/postgres", {}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres", {"PGHOST": "remote.example"}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres", {"PGSERVICE": "prod"}),
        ("postgresql://postgres:test@127.0.0.1:5432/postgres", {"PGOPTIONS": "-c plpgsql.check_asserts=off"}),
    ]
    for dsn, env in bad_cases:
        try:
            validate_ephemeral_target(dsn, env)
        except ValueError:
            continue
        raise AssertionError(f"Expected ValueError for dsn={dsn!r}, env={env!r}")
    print("SELF-TEST OK: latest-migration guard + libpq isolation checks verified.")


def main() -> None:
    if len(sys.argv) > 1 and sys.argv[1] == "--self-test":
        self_test()
        return

    dsn = os.environ.get("TEST_DATABASE_URL", "")
    try:
        validate_ephemeral_target(dsn, dict(os.environ))
    except ValueError as exc:
        sys.stderr.write(f"{exc}\n")
        sys.exit(2)

    assert_latest_sources()
    check_static_balance()

    run_psql(dsn, BOOTSTRAP_TYPES, "bootstrap minimal composite row types")
    for filename, fn_name in FUNCTION_SOURCES:
        ddl = extract_function(filename, fn_name)
        run_psql(dsn, ddl, f"load {fn_name} from {filename}")

    for suite in TIER_A_SUITES:
        sql = (TESTS / suite).read_text(encoding="utf-8")
        run_psql(dsn, sql, f"Tier A suite tests/{suite}")

    print(
        f"SQL CI OK: {len(TIER_A_SUITES)} behavioral suites executed on ephemeral PostgreSQL "
        f"({len(FUNCTION_SOURCES)} latest repo functions loaded, plpgsql.check_asserts=on)."
    )


if __name__ == "__main__":
    main()
