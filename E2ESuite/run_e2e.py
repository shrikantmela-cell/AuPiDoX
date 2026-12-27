#!/usr/bin/python3
"""AuPiDoX Opaque-Box E2E Test Runner."""

from __future__ import annotations

import argparse
import json
import sys
import unittest
from collections import Counter
from pathlib import Path
from typing import Any

SUITE_DIR = Path(__file__).resolve().parent
if str(SUITE_DIR) not in sys.path:
    sys.path.insert(0, str(SUITE_DIR))

from validators import (  # noqa: E402
    SQLITE_CRYPTO_PROBE_IDS,
    STATIC_PROBE_IDS,
    SWIFT_PROBE_IDS,
    UI_CONTRACT_PROBE_IDS,
    load_tier_specs,
    run_sqlite_crypto_probe,
    run_static_or_ui_probe,
    run_swift_behavioral_probe,
    validate_all_specs,
)
from validators.swift_bridge import SwiftHarnessSession  # noqa: E402

DEFAULT_TARGET = Path("/home/antigravity/AuPiDoX")


def evaluate_case(
    case: dict[str, Any],
    target_dir: Path,
    swift_session: SwiftHarnessSession,
) -> dict[str, Any]:
    """Execute the bound probe for one E2E spec case against target_dir."""
    kind = case["probe_kind"]
    if kind in ("static_compliance", "ui_xcuitest_contract"):
        res = run_static_or_ui_probe(case, target_dir)
    elif kind == "sqlite_crypto":
        res = run_sqlite_crypto_probe(case, target_dir)
    elif kind == "swift_behavioral":
        res = run_swift_behavioral_probe(case, target_dir, session=swift_session)
    else:
        return {
            "id": case["id"],
            "tier": case["tier"],
            "feature_ids": case["feature_ids"],
            "edge_case_ids": case["edge_case_ids"],
            "status": "FAIL",
            "probe_type": f"{kind}:{case.get('probe_id', '?')}",
            "details": f"Unsupported probe_kind {kind!r}",
        }

    return {
        "id": case["id"],
        "tier": case["tier"],
        "feature_ids": case["feature_ids"],
        "edge_case_ids": case["edge_case_ids"],
        "status": res.status,
        "probe_type": res.probe_type,
        "details": res.details,
    }


def run_tiers(tiers: list[int], target_dir: Path, as_json: bool) -> int:
    specs_dir = SUITE_DIR / "specs"
    known = {
        "static_compliance": STATIC_PROBE_IDS,
        "ui_xcuitest_contract": UI_CONTRACT_PROBE_IDS,
        "sqlite_crypto": SQLITE_CRYPTO_PROBE_IDS,
        "swift_behavioral": SWIFT_PROBE_IDS,
    }
    validate_all_specs(specs_dir, known_probes_by_kind=known)

    active_cases: list[dict[str, Any]] = []
    for t in tiers:
        active_cases.extend(load_tier_specs(specs_dir, t))

    swift_session = SwiftHarnessSession(
        target_dir=target_dir,
        harness_dir=SUITE_DIR / "SwiftE2EHarness",
        active_cases=active_cases,
    )

    records: list[dict[str, Any]] = []
    for case in active_cases:
        records.append(evaluate_case(case, target_dir, swift_session))

    counts = Counter(r["status"] for r in records)
    total = len(records)
    passed = counts.get("PASS", 0)
    failed = counts.get("FAIL", 0)
    not_impl = counts.get("NOT_IMPLEMENTED", 0)
    all_passed = (total > 0 and passed == total and failed == 0 and not_impl == 0)

    payload = {
        "target": str(target_dir),
        "tiers": tiers,
        "total": total,
        "summary": {
            "PASS": passed,
            "FAIL": failed,
            "NOT_IMPLEMENTED": not_impl,
        },
        "exit_code": 0 if all_passed else 1,
        "results": records,
    }

    if as_json:
        print(json.dumps(payload, indent=2))
    else:
        print(
            f"[E2E] Target={target_dir} Tiers={tiers} Total={total} "
            f"PASS={passed} FAIL={failed} NOT_IMPLEMENTED={not_impl}"
        )
        per_tier: dict[int, Counter[str]] = {}
        for r in records:
            per_tier.setdefault(r["tier"], Counter())[r["status"]] += 1
        for t in tiers:
            c = per_tier.get(t, Counter())
            print(
                f"  Tier {t}: total={sum(c.values())} "
                f"PASS={c.get('PASS', 0)} FAIL={c.get('FAIL', 0)} "
                f"NOT_IMPLEMENTED={c.get('NOT_IMPLEMENTED', 0)}"
            )
        non_pass = [r for r in records if r["status"] != "PASS"]
        if non_pass:
            print("  Sample non-passing diagnostics:")
            for r in non_pass[:12]:
                print(f"    - {r['id']} [{r['status']}] ({r['probe_type']}): {r['details']}")
            if len(non_pass) > 12:
                print(f"    ... ({len(non_pass) - 12} more non-passing cases)")

    return 0 if all_passed else 1


def run_self_check(as_json: bool) -> int:
    specs_dir = SUITE_DIR / "specs"
    known = {
        "static_compliance": STATIC_PROBE_IDS,
        "ui_xcuitest_contract": UI_CONTRACT_PROBE_IDS,
        "sqlite_crypto": SQLITE_CRYPTO_PROBE_IDS,
        "swift_behavioral": SWIFT_PROBE_IDS,
    }
    spec_summary = validate_all_specs(specs_dir, known_probes_by_kind=known)

    loader = unittest.TestLoader()
    suite = loader.discover(str(SUITE_DIR / "tests"), pattern="test_*.py")
    runner = unittest.TextTestRunner(verbosity=2 if not as_json else 0, stream=sys.stderr if as_json else sys.stdout)
    result = runner.run(suite)
    ok = result.wasSuccessful()

    if as_json:
        print(
            json.dumps(
                {
                    "self_check": "PASS" if ok else "FAIL",
                    "spec_summary": spec_summary,
                    "tests_run": result.testsRun,
                    "failures": len(result.failures),
                    "errors": len(result.errors),
                },
                indent=2,
            )
        )
    else:
        print(
            f"[E2E SELF-CHECK] Specs={spec_summary['total_cases']} "
            f"(T1={spec_summary['tier_counts'][1]}, T2={spec_summary['tier_counts'][2]}, "
            f"T3={spec_summary['tier_counts'][3]}, T4={spec_summary['tier_counts'][4]}) "
            f"UnitTestsRun={result.testsRun} Failures={len(result.failures)} Errors={len(result.errors)}"
        )
    return 0 if ok else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="AuPiDoX Opaque-Box E2E Test Suite Runner")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--tier", choices=["1", "2", "3", "4", "all"], help="Run E2E tier(s) against --target")
    group.add_argument("--self-check", action="store_true", help="Validate specs and run E2E suite unit/mutant tests")
    parser.add_argument("--target", type=Path, default=DEFAULT_TARGET, help="Target AuPiDoX repository root")
    parser.add_argument("--json", action="store_true", help="Emit structured JSON output")
    args = parser.parse_args(argv)

    if args.self_check:
        return run_self_check(as_json=args.json)

    tiers = [1, 2, 3, 4] if args.tier == "all" else [int(args.tier)]
    return run_tiers(tiers=tiers, target_dir=args.target, as_json=args.json)


if __name__ == "__main__":
    sys.exit(main())
