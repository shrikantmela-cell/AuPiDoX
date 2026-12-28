#!/usr/bin/python3
"""Schema, coverage, and anti-boilerplate validator for E2E spec JSON files."""

from __future__ import annotations

import json
from collections import Counter
from pathlib import Path
from typing import Any

SPEC_FILES = {
    1: "tier1_features.json",
    2: "tier2_boundaries.json",
    3: "tier3_pairwise.json",
    4: "tier4_scenarios.json",
}

MIN_COUNTS = {
    1: 180,
    2: 180,
    3: 36,
    4: 18,
}

VALID_FEATURE_IDS = {f"F{i}" for i in range(1, 41)}
VALID_EDGE_CASE_IDS = {f"E{i}" for i in range(1, 17)}
VALID_PROBE_KINDS = {
    "static_compliance",
    "sqlite_crypto",
    "swift_behavioral",
    "ui_xcuitest_contract",
}
VALID_ISOLATION_SCOPES = {
    "all",
    "main_search",
    "widgets",
    "core_ai",
    "storage_security",
    "privacy_blur",
    "clipboard_guard",
}

TRIVIAL_ASSERTION_TOKENS = {
    "true",
    "assert true",
    "pass",
    "ok",
    "todo",
    "tbd",
    "placeholder",
    "dummy",
    "stub",
    "n/a",
}

REQUIRED_FIELDS = (
    "id",
    "tier",
    "title",
    "feature_ids",
    "edge_case_ids",
    "given",
    "when",
    "then_assertions",
    "probe_kind",
    "probe_target",
    "probe_id",
    "probe_params",
)


class SpecValidationError(ValueError):
    """Raised when E2E spec JSON fails structural, coverage, or quality checks."""


def load_tier_specs(specs_dir: Path, tier: int) -> list[dict[str, Any]]:
    """Load and parse a single tier JSON spec list."""
    if tier not in SPEC_FILES:
        raise SpecValidationError(f"Unsupported tier: {tier}")
    path = specs_dir / SPEC_FILES[tier]
    if not path.is_file():
        raise SpecValidationError(f"Missing spec file: {path}")
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SpecValidationError(f"Invalid JSON in {path}: {exc}") from exc
    if not isinstance(data, list):
        raise SpecValidationError(f"Spec file {path} must contain a JSON array")
    return data


def _validate_single_case(
    case: Any,
    expected_tier: int,
    idx: int,
    known_probes_by_kind: dict[str, set[str]] | None,
) -> list[str]:
    errors: list[str] = []
    if not isinstance(case, dict):
        return [f"Tier {expected_tier}[{idx}]: case must be a JSON object"]

    for field in REQUIRED_FIELDS:
        if field not in case:
            errors.append(f"Tier {expected_tier}[{idx}] ({case.get('id', '?')}): missing '{field}'")

    case_id = case.get("id", f"Tier{expected_tier}[{idx}]")
    if not isinstance(case.get("id"), str) or not case["id"].strip():
        errors.append(f"{case_id}: 'id' must be a non-empty string")

    if case.get("tier") != expected_tier:
        errors.append(f"{case_id}: 'tier' must be {expected_tier}, got {case.get('tier')!r}")

    title = case.get("title")
    if not isinstance(title, str) or len(title.strip()) < 8:
        errors.append(f"{case_id}: 'title' must be a descriptive string (>= 8 chars)")

    fids = case.get("feature_ids")
    if not isinstance(fids, list) or not fids:
        errors.append(f"{case_id}: 'feature_ids' must be a non-empty list")
    else:
        bad_f = [f for f in fids if not isinstance(f, str) or f not in VALID_FEATURE_IDS]
        if bad_f:
            errors.append(f"{case_id}: invalid feature_ids {bad_f}")
        elif len(set(fids)) != len(fids):
            errors.append(f"{case_id}: duplicate feature_ids {fids}")

    eids = case.get("edge_case_ids")
    if not isinstance(eids, list):
        errors.append(f"{case_id}: 'edge_case_ids' must be a list")
    else:
        bad_e = [e for e in eids if not isinstance(e, str) or e not in VALID_EDGE_CASE_IDS]
        if bad_e:
            errors.append(f"{case_id}: invalid edge_case_ids {bad_e}")
        elif len(set(eids)) != len(eids):
            errors.append(f"{case_id}: duplicate edge_case_ids {eids}")

    for text_field in ("given", "when", "probe_target", "probe_id"):
        val = case.get(text_field)
        if not isinstance(val, str) or len(val.strip()) < 3:
            errors.append(f"{case_id}: '{text_field}' must be a non-empty string")

    assertions = case.get("then_assertions")
    if not isinstance(assertions, list) or len(assertions) == 0:
        errors.append(f"{case_id}: 'then_assertions' must be a non-empty list")
    else:
        for a_idx, item in enumerate(assertions):
            if isinstance(item, str):
                norm = item.strip().lower()
                if len(norm) < 6 or norm in TRIVIAL_ASSERTION_TOKENS:
                    errors.append(f"{case_id}: trivial/empty assertion[{a_idx}]: {item!r}")
            elif isinstance(item, dict):
                if not item:
                    errors.append(f"{case_id}: empty dict in assertion[{a_idx}]")
            else:
                errors.append(f"{case_id}: assertion[{a_idx}] must be string or dict")

    pkind = case.get("probe_kind")
    if pkind not in VALID_PROBE_KINDS:
        errors.append(f"{case_id}: invalid probe_kind {pkind!r}")
    elif known_probes_by_kind is not None:
        pid = case.get("probe_id")
        allowed = known_probes_by_kind.get(pkind, set())
        if pid not in allowed:
            errors.append(
                f"{case_id}: probe_id {pid!r} is not registered for probe_kind {pkind!r}"
            )

    pparams = case.get("probe_params")
    if not isinstance(pparams, dict) or len(pparams) == 0:
        errors.append(f"{case_id}: 'probe_params' must be a non-empty JSON object")
    elif pkind == "static_compliance" and case.get("probe_id") == "source_isolation_audit":
        scope = pparams.get("scope")
        if not isinstance(scope, str) or scope not in VALID_ISOLATION_SCOPES:
            errors.append(
                f"{case_id}: invalid source_isolation_audit scope {scope!r} "
                f"(allowed: {sorted(VALID_ISOLATION_SCOPES)})"
            )

    return errors


def validate_all_specs(
    specs_dir: Path,
    known_probes_by_kind: dict[str, set[str]] | None = None,
) -> dict[str, Any]:
    """Validate all 4 tiers in specs_dir and return a structured summary."""
    errors: list[str] = []
    seen_ids: set[str] = set()
    seen_titles: set[str] = set()
    seen_scenarios: set[tuple[str, str]] = set()

    tier_counts: dict[int, int] = {}
    t1_feature_counts: Counter[str] = Counter()
    t2_feature_counts: Counter[str] = Counter()
    t2_edge_counts: Counter[str] = Counter()
    all_edge_counts: Counter[str] = Counter()

    for tier in (1, 2, 3, 4):
        try:
            cases = load_tier_specs(specs_dir, tier)
        except SpecValidationError as exc:
            errors.append(str(exc))
            tier_counts[tier] = 0
            continue

        tier_counts[tier] = len(cases)
        if len(cases) < MIN_COUNTS[tier]:
            errors.append(
                f"Tier {tier} has {len(cases)} cases, minimum required is {MIN_COUNTS[tier]}"
            )

        for idx, case in enumerate(cases):
            errors.extend(_validate_single_case(case, tier, idx, known_probes_by_kind))
            if not isinstance(case, dict):
                continue

            cid = case.get("id")
            if isinstance(cid, str):
                if cid in seen_ids:
                    errors.append(f"Duplicate test case id: {cid}")
                seen_ids.add(cid)

            title = case.get("title")
            if isinstance(title, str):
                norm_t = title.strip().lower()
                if norm_t in seen_titles:
                    errors.append(f"{cid}: duplicate title {title!r}")
                seen_titles.add(norm_t)

            given = case.get("given")
            when = case.get("when")
            if isinstance(given, str) and isinstance(when, str):
                gw = (given.strip().lower(), when.strip().lower())
                if gw in seen_scenarios:
                    errors.append(f"{cid}: duplicate (given, when) scenario")
                seen_scenarios.add(gw)

            fids = case.get("feature_ids", [])
            eids = case.get("edge_case_ids", [])
            if isinstance(fids, list):
                unique_fids = {fid for fid in fids if isinstance(fid, str)}
                if tier == 1:
                    for fid in unique_fids:
                        t1_feature_counts[fid] += 1
                elif tier == 2:
                    for fid in unique_fids:
                        t2_feature_counts[fid] += 1
            if isinstance(eids, list):
                unique_eids = {eid for eid in eids if isinstance(eid, str)}
                for eid in unique_eids:
                    all_edge_counts[eid] += 1
                    if tier == 2:
                        t2_edge_counts[eid] += 1

    for fid in sorted(VALID_FEATURE_IDS, key=lambda s: int(s[1:])):
        if t1_feature_counts[fid] < 5:
            errors.append(
                f"Tier 1 coverage for {fid} is {t1_feature_counts[fid]} (< 5 required)"
            )
        if t2_feature_counts[fid] < 5:
            errors.append(
                f"Tier 2 coverage for {fid} is {t2_feature_counts[fid]} (< 5 required)"
            )

    for eid in sorted(VALID_EDGE_CASE_IDS, key=lambda s: int(s[1:])):
        if t2_edge_counts[eid] < 1:
            errors.append(f"Tier 2 missing edge case {eid}")

    if errors:
        raise SpecValidationError(
            f"Spec validation failed with {len(errors)} error(s):\n- " + "\n- ".join(errors[:25])
        )

    return {
        "valid": True,
        "tier_counts": tier_counts,
        "total_cases": sum(tier_counts.values()),
        "t1_features_covered": len([f for f in VALID_FEATURE_IDS if t1_feature_counts[f] >= 5]),
        "t2_features_covered": len([f for f in VALID_FEATURE_IDS if t2_feature_counts[f] >= 5]),
        "edge_cases_covered": sorted(all_edge_counts.keys(), key=lambda s: int(s[1:])),
    }
