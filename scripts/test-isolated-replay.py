#!/usr/bin/env python3
"""Isolated PG17 migration replay harness (diagnostic only; stubs != parity).
Never touches production; enforces strict localhost-only DSN, clean libpq env,
an empty ephemeral target database, full migration inventory verification, and
a versioned baseline failure check so missing migrations or new/changed
failures fail CI.
"""
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.parse
import uuid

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
    if p.query or p.fragment or p.params or p.port is None or (p.path not in {"/postgres", "/test"} and not re.fullmatch(r"/ci_nonempty_sentinel_[0-9a-f]{8}", p.path)):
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

def compare_baseline(
    actual_migrations: list[str],
    actual_ok: int,
    actual_fails: list[tuple[str, str, str]],
    baseline_data: dict,
) -> tuple[list[str], list[str], list[str]]:
    known = baseline_data["known_failures"]
    expected_migrations = baseline_data.get("expected_migrations")
    expected_total = baseline_data.get("expected_total")
    expected_ok = baseline_data.get("expected_ok")
    actual_set = set(actual_migrations)
    actual_map = {name: {"category": cat, "error": normalize_error(err)} for name, cat, err in actual_fails}
    regressions = []
    changed = []
    improved = []

    if expected_migrations is not None:
        exp_set = set(expected_migrations)
        missing = sorted(exp_set - actual_set)
        for name in missing:
            regressions.append(f"MISSING MIGRATION (inventory mismatch, NOT an improvement): {name}")
        expected_sha = baseline_data.get("expected_migrations_sha256")
        if expected_sha and not missing and actual_set == exp_set:
            actual_sha = hashlib.sha256("\n".join(sorted(actual_migrations)).encode("utf-8")).hexdigest()
            if actual_sha != expected_sha:
                regressions.append(f"INVENTORY SHA256 MISMATCH: expected={expected_sha} actual={actual_sha}")
    elif expected_total is not None and len(actual_migrations) < expected_total:
        regressions.append(f"MIGRATION COUNT DROP: expected>={expected_total} actual={len(actual_migrations)}")

    if actual_ok + len(actual_fails) != len(actual_migrations):
        regressions.append(
            f"ARITHMETIC MISMATCH: ok({actual_ok}) + fail({len(actual_fails)}) != total({len(actual_migrations)})"
        )

    for name, info in sorted(actual_map.items()):
        if name not in known:
            regressions.append(f"NEW FAILURE [{info['category']}] {name}: {info['error']}")
        elif known[name]["category"] != info["category"] or known[name]["error"] != info["error"]:
            changed.append(
                f"CHANGED FAILURE {name}:\n  expected: [{known[name]['category']}] {known[name]['error']}\n"
                f"  actual:   [{info['category']}] {info['error']}"
            )
    for name in sorted(known):
        # A missing migration must NEVER be reported as improved.
        if name not in actual_set:
            continue
        if name not in actual_map:
            improved.append(f"IMPROVED (now passes): {name}")

    if expected_total is not None and expected_ok is not None and expected_migrations is not None:
        added_passing = len([m for m in (actual_set - set(expected_migrations)) if m not in actual_map])
        missing_count = len(set(expected_migrations) - actual_set)
        if missing_count == 0 and not changed:
            expected_actual_ok = expected_ok + len(improved) - len([r for r in regressions if r.startswith("NEW FAILURE")]) + added_passing
            if actual_ok != expected_actual_ok:
                regressions.append(
                    f"EXPECTED_OK MISMATCH: baseline expected_ok={expected_ok}, derived={expected_actual_ok}, actual={actual_ok}"
                )

    return regressions, changed, improved

# Function definitions, ACLs and configuration before each migration; used only
# in the already guarded disposable replay. No application data is collected.
BACKTEST_SNAPSHOT_SQL = """
select jsonb_object_agg(sig, case when p.oid is null then null else
    jsonb_build_object('ddl',pg_get_functiondef(p.oid),'acl',p.proacl,'owner',p.proowner) end)
from (values ('public.sc_backtest_prices(uuid,date,date,text,integer)'),
             ('public.sc_compare_six(uuid,date,date,text)'),
             ('public.sc_compare_frequency(uuid,date,date,text)'),
             ('scanner.archive_start_for(text,text)'),
             ('scanner.r2_history_for_kicks(text,text[],timestamp with time zone[],boolean)')) v(sig)
left join pg_proc p on p.oid=to_regprocedure(sig);
"""

def backtest_snapshot(dsn: str, prefix: str = "", suffix: str = "") -> dict:
    r = psql(dsn, prefix + "\n" + BACKTEST_SNAPSHOT_SQL + "\n" + suffix, tuples_only=True)
    if r.returncode != 0:
        raise RuntimeError(f"Backtest rollback verification failed: {r.stderr}")
    return json.loads(next(line for line in r.stdout.splitlines() if line.startswith("{")))

def verify_backtest_rollbacks(dsn: str, snapshots: dict) -> None:
    for migration, rollback_name in (
        ("20261227025500_backtest_archive_parity.sql", "backtest-archive-parity-rollback.sql"),
        ("20261227015000_backtest_perf_and_timeout.sql", "backtest-perf-and-timeout-rollback.sql"),
    ):
        rollback_sql = (ROOT / "docs" / "proposals" / rollback_name).read_text(encoding="utf-8")
        actual = backtest_snapshot(dsn, "begin;\n" + rollback_sql, "rollback;")
        if actual != snapshots[migration]:
            raise RuntimeError(f"FAIL rollback {rollback_name}: definition, privileges or configuration differ")
        print(f"PASS rollback {rollback_name}: exact pre-migration definitions, ACLs and config; transaction rolled back")

def verify_r2_backtest_rollback_path(dsn: str, snapshots: dict) -> None:
    # The replay does not contain the deployed history_all view. Exercise the
    # identical archive-aware function text using a synthetic view in a rolled
    # back transaction; behavioral row parity is tested separately.
    base_name = "20261227015000_backtest_perf_and_timeout.sql"
    parity_name = "20261227025500_backtest_archive_parity.sql"
    sig = "public.sc_backtest_prices(uuid,date,date,text,integer)"
    rollback_dir = ROOT / "docs" / "proposals"
    full_rollback = (rollback_dir / "backtest-perf-and-timeout-rollback.sql").read_text(encoding="utf-8")
    parity_rollback = (rollback_dir / "backtest-archive-parity-rollback.sql").read_text(encoding="utf-8")
    base_ddl = snapshots[base_name][sig]["ddl"].replace("scanner.market_history", "scanner.history_all")
    prefix = ("begin;\n" + full_rollback
              + "\ncreate view scanner.history_all as select * from scanner.market_history;\n"
              + base_ddl + ";\n")
    original = backtest_snapshot(dsn, prefix, "rollback;")
    base_patch = (MIGRATIONS / base_name).read_text(encoding="utf-8")
    parity_patch = (MIGRATIONS / parity_name).read_text(encoding="utf-8")
    patched = backtest_snapshot(dsn, prefix + base_patch, "rollback;")
    corrected_prefix = prefix + base_patch + parity_patch
    corrected = backtest_snapshot(dsn, corrected_prefix, "rollback;")
    assert "scanner.r2_history_for_kicks(" in corrected[sig]["ddl"]
    assert "can_frequency or b.model=" in corrected[sig]["ddl"]
    assert "when can_frequency and p.frequency_snapshot is null" not in corrected[sig]["ddl"]
    assert backtest_snapshot(dsn, corrected_prefix + parity_rollback, "rollback;") == patched
    assert backtest_snapshot(dsn, corrected_prefix + full_rollback, "rollback;") == original
    print("PASS archive-aware R2 patch and both exact rollback paths (synthetic view; no RPC parity claim)")

def run_replay(dsn: str, seeded: bool, snapshots: dict | None = None, isolated_names: set[str] | None = None) -> tuple[list[str], int, list[tuple[str, str, str]]]:
    assert_empty_ephemeral_db(dsn)
    stub = psql(dsn, FIXTURES.read_text(encoding="utf-8"))
    if stub.returncode != 0:
        sys.exit(f"Stub load failed:\n{stub.stderr}")
    files = sorted(MIGRATIONS.glob("*.sql"))
    if isolated_names:
        if not isolated_names <= {f.name for f in files}:
            raise ValueError("Missing dedicated fixture migration")
        for name in sorted(isolated_names):
            print(f"DEFERRED historical replay {name}: exact file must pass dedicated behavioral suite")
        files = [f for f in files if f.name not in isolated_names]
    names = [f.name for f in files]
    ok = 0
    fails: list[tuple[str, str, str]] = []
    for f in files:
        if seeded and f.name in SEED_BEFORE:
            sr = psql(dsn, SEED_BEFORE[f.name], single_tx=True)
            if sr.returncode != 0:
                sys.stderr.write(f"FAIL seed for {f.name}: {sr.stderr.strip()}\n")
                sys.exit(1)
        if snapshots is not None and f.name in ("20261227015000_backtest_perf_and_timeout.sql", "20261227025500_backtest_archive_parity.sql"):
            snapshots[f.name] = backtest_snapshot(dsn)
        r = psql(dsn, f.read_text(encoding="utf-8", errors="ignore"), single_tx=True)
        if r.returncode == 0:
            ok += 1
        else:
            line = next((ln.strip() for ln in r.stderr.splitlines() if "ERROR:" in ln), r.stderr.strip())
            fails.append((f.name, classify(line), normalize_error(line)))
    return names, ok, fails

def test_nonempty_rejection(dsn: str) -> None:
    """Creates a dedicated disposable PG17 database, places a sentinel table inside it,
    verifies assert_empty_ephemeral_db() rejects it, and drops the disposable DB cleanly.
    NEVER mutates /postgres or any pre-existing database.
    """
    parsed = urllib.parse.urlparse(dsn)
    temp_db = f"ci_nonempty_sentinel_{uuid.uuid4().hex[:8]}"
    temp_dsn = urllib.parse.urlunparse(parsed._replace(path=f"/{temp_db}"))
    validate_target(temp_dsn, dict(os.environ))
    cr = psql(dsn, f"create database {temp_db};")
    if cr.returncode != 0:
        raise RuntimeError(f"Failed creating disposable sentinel DB: {cr.stderr}")
    try:
        r = psql(temp_dsn, "create table public.ci_nonempty_sentinel(id integer);")
        if r.returncode != 0:
            raise RuntimeError(f"Failed creating sentinel table in disposable DB: {r.stderr}")
        try:
            assert_empty_ephemeral_db(temp_dsn)
        except ValueError as e:
            print(f"NON-EMPTY REJECT OK (disposable DB {temp_db}): {e}")
            return
        raise AssertionError("Expected assert_empty_ephemeral_db to reject non-empty disposable database!")
    finally:
        psql(dsn, f"drop database if exists {temp_db} with (force);")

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

    exp_migs = ["a.sql", "b.sql"]
    sample = {
        "expected_total": 2,
        "expected_ok": 1,
        "expected_migrations": exp_migs,
        "expected_migrations_sha256": hashlib.sha256("\n".join(exp_migs).encode("utf-8")).hexdigest(),
        "known_failures": {"a.sql": {"category": "version_guard", "error": "ERROR:  old"}},
    }
    # Exact match
    assert compare_baseline(exp_migs, 1, [("a.sql", "version_guard", "ERROR:  old")], sample) == ([], [], [])
    # Missing failing migration MUST be a regression, NEVER an improvement
    reg_m, chg_m, imp_m = compare_baseline(["b.sql"], 1, [], sample)
    assert any("MISSING MIGRATION" in x for x in reg_m) and imp_m == [], (reg_m, imp_m)
    # New regression + changed error
    reg, chg, imp = compare_baseline(
        exp_migs, 0, [("a.sql", "version_guard", "ERROR:  new"), ("b.sql", "other", "ERROR:  x")], sample
    )
    assert len(reg) == 1 and len(chg) == 1 and imp == []
    # True improvement (both files still present, a.sql now passes)
    reg2, chg2, imp2 = compare_baseline(exp_migs, 2, [], sample)
    assert reg2 == [] and chg2 == [] and len(imp2) == 1
    # Arithmetic/expected_ok mismatch caught
    reg3, _, _ = compare_baseline(exp_migs, 1, [], sample)
    assert any("ARITHMETIC MISMATCH" in x or "EXPECTED_OK MISMATCH" in x for x in reg3)
    # Added passing migration reconciles cleanly
    reg4, chg4, imp4 = compare_baseline(["a.sql", "b.sql", "c.sql"], 2, [("a.sql", "version_guard", "ERROR:  old")], sample)
    assert reg4 == [] and chg4 == [] and imp4 == []
    # Verify every known failure in tests/isolated-replay-baseline.json carries root-cause evidence (0 silenced).
    real_base = json.loads((ROOT / "tests" / "isolated-replay-baseline.json").read_text(encoding="utf-8"))
    exp_idx = {name: i for i, name in enumerate(real_base["expected_migrations"])}
    for name, info in real_base["known_failures"].items():
        assert name in exp_idx, f"Known failure not in expected_migrations: {name}"
        assert info.get("root_blocker") and isinstance(info.get("is_cascade"), bool) and info.get("remediation_track"), f"Missing evidence metadata on {name}"
        rb = info["root_blocker"]
        if info["is_cascade"] and not rb.startswith("untracked_base_ddl:"):
            assert rb in exp_idx and exp_idx[rb] < exp_idx[name], f"Cascade root_blocker must precede {name}: {rb}"
    print("SELF-TEST OK: isolated PG17 replay guards + disposable sentinel contract + full inventory & root-cause evidence verified.")

def main() -> None:
    if "--self-test" in sys.argv:
        self_test()
        return
    dsn = os.environ.get("TEST_DATABASE_URL", "")
    validate_target(dsn, dict(os.environ))
    if "--test-nonempty-reject" in sys.argv:
        test_nonempty_rejection(dsn)
        return
    seeded = "--seeded" in sys.argv
    baseline_path = None
    if "--check-baseline" in sys.argv:
        idx = sys.argv.index("--check-baseline")
        baseline_path = pathlib.Path(sys.argv[idx + 1])

    behavioral = "--match-behavioral" in sys.argv
    if behavioral and (not seeded or baseline_path is None):
        raise ValueError("Match behavioral tests require seeded replay and checked baseline")
    baseline = json.loads(baseline_path.read_text(encoding="utf-8")) if baseline_path is not None else {}
    isolated_names = {entry["file"] for entry in baseline.get("isolated_migrations", [])}
    if baseline_path is not None:
        if isolated_names != {"20261227140000_ev_filter_permission.sql"}:
            raise ValueError("Dedicated fixture migration inventory mismatch")
        if not behavioral:
            raise ValueError("Dedicated fixture migrations require behavioral suite")
        if isolated_names & set(baseline["expected_migrations"]):
            raise ValueError("Migration cannot belong to both replay inventories")
    snapshots = {} if behavioral else None
    names, ok, fails = run_replay(dsn, seeded=seeded, snapshots=snapshots, isolated_names=isolated_names)
    mode = "SEEDED" if seeded else "RAW"
    print(f"PG17 REPLAY ({mode}): ok={ok}, fail={len(fails)}, total={len(names)}")
    for name, cat, line in fails:
        print(f"  [{cat}] {name}: {line}")

    if baseline_path is not None:
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        regressions, changed, improved = compare_baseline(names, ok, fails, baseline)
        for line in improved:
            print(line)
        if regressions or changed:
            for line in regressions + changed:
                sys.stderr.write(line + "\n")
            sys.exit(1)
        print(
            f"BASELINE CHECK OK: inventory={len(names)}/{baseline.get('expected_total')}, "
            f"ok={ok}, 0 new regressions, 0 changed errors, {len(improved)} improved."
        )

    if behavioral:
        for name in ("bot-timing-5m.sql", "match-prematch-frequency.sql", "backtest-perf-timeout.sql", "live-negative-ev.sql", "bot-ev-profit-filter.sql"):
            result = psql(dsn, "set plpgsql.check_asserts=on;\n" + (ROOT / "tests" / name).read_text(encoding="utf-8"))
            if result.returncode != 0:
                raise RuntimeError(f"FAIL behavioral {name}: {result.stderr}")
            print(f"PASS behavioral tests/{name} (seeded PG17, assertions on, fixtures rolled back)")
        verify_backtest_rollbacks(dsn, snapshots)
        verify_r2_backtest_rollback_path(dsn, snapshots)
        rollback_ev = (ROOT / "docs/proposals/live-negative-ev-rollback.sql").read_text(encoding="utf-8")
        negative = psql(dsn, "begin; update scanner.live_paper_bots set min_ev=-1;\n" + rollback_ev + "\nrollback;")
        if negative.returncode == 0 or "Negative EV configurations exist; rollback refused" not in negative.stderr:
            raise RuntimeError("EV rollback failed to refuse negative configured thresholds")
        restored = psql(dsn, "begin;\n" + rollback_ev + "\n" + """
do $check$
begin
 assert position('p_min_ev not between 0 and 100' in pg_get_functiondef('public.sc_live_paper_config_v3(text,numeric,text,boolean,numeric,integer,integer,numeric,numeric,timestamptz)'::regprocedure))>0;
 begin
   update scanner.live_paper_bots set min_ev=-1;
   raise exception 'Rollback did not restore nonnegative restriction';
 exception when check_violation then null; end;
end $check$;
rollback;
""")
        if restored.returncode != 0:
            raise RuntimeError(f"EV rollback verification failed: {restored.stderr}")
        print("PASS live EV rollback: restriction restored; negative configurations refuse rollback")
        # #67: exact versioned file, synthetic predecessor, mandatory independent rollback tests.
        permission_sql = (ROOT / "tests" / "ev-permission-fixture.sql").read_text(encoding="utf-8")
        permission_sql += "\n" + """create temp table ev_original as select p.oid,pg_get_functiondef(p.oid) as ddl,p.proacl,p.proconfig,p.proowner from pg_proc p where p.oid in ('scanner.has_access(uuid,text)'::regprocedure,'scanner.account_access_json(uuid)'::regprocedure,'scanner.bot_access_ok(public.sc_bots)'::regprocedure,'public.sc_owner_permissions(uuid,bigint,jsonb)'::regprocedure,'public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure,'public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint,numeric)'::regprocedure,'scanner.ev_range_silent(public.sc_bots,text,numeric)'::regprocedure);"""
        permission_sql += "\n" + (MIGRATIONS / "20261227140000_ev_filter_permission.sql").read_text(encoding="utf-8")
        permission_sql += "\n" + (ROOT / "tests" / "ev-permission.sql").read_text(encoding="utf-8")
        prefix = "begin; set plpgsql.check_asserts=on;\n" + permission_sql
        rollback_permission = (ROOT / "docs/proposals/ev-filter-permission-rollback.sql").read_text(encoding="utf-8")
        permission_result = psql(dsn, prefix + "\nrollback;")
        if permission_result.returncode:
            raise RuntimeError(f"FAIL #67 permission behavior: {permission_result.stderr}")
        refused = psql(dsn, prefix + "\n" + rollback_permission + "\nrollback;")
        if refused.returncode == 0 or "EV grants exist; rollback refused" not in refused.stderr:
            raise RuntimeError(f"FAIL #67 rollback guard: {refused.stderr}")
        revoke = """select set_config('test.ev_uid','11111111-1111-4111-8111-111111111111',true);
select public.sc_owner_permissions('33333333-3333-4333-8333-333333333333',1,'{"vip":true,"consensus":false,"frequency":false,"league_profit":false,"comparisons":false,"yield_filter":false,"league_mutes":false,"ev_filter":false}'::jsonb);"""
        restored = psql(dsn, prefix + "\n" + revoke + "\n" + rollback_permission + "\n" + """do $$ begin
assert (select count(*) from ev_original)=7;
assert not exists(select 1 from ev_original o left join pg_proc p on p.oid=o.oid where p.oid is null or pg_get_functiondef(p.oid) is distinct from o.ddl or p.proacl is distinct from o.proacl or p.proconfig is distinct from o.proconfig or p.proowner is distinct from o.proowner);
assert not exists(select 1 from information_schema.columns where table_schema='scanner' and table_name='account_access' and column_name='ev_filter');
assert not (select active from public.sc_bots where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0067');
assert (select enabled and seed_signature like 'v2:%' from scanner.bot_ev_filter where bot='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0067');
end $$;""" + "\nrollback;")
        if restored.returncode:
            raise RuntimeError(f"FAIL #67 rollback restoration: {restored.stderr}")
        print("PASS #67 EV permission: exact migration, revocation, rollback guard, original definitions/ACL/config, retained paused bot and seed")
        print(f"FULL INVENTORY: {len(names)} ordinary replay + {len(isolated_names)} dedicated migration verified; not a clean install claim")


if __name__ == "__main__":
    main()
