#!/usr/bin/python3
"""Opaque-box static compliance, build DAG, isolation, and UI contract probes."""

from __future__ import annotations

import json
import plistlib
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yaml

from .spec_schema import VALID_ISOLATION_SCOPES

STATIC_PROBE_IDS = {
    "privacy_manifest_schema",
    "info_plist_compliance",
    "storekit_config_schema",
    "localization_catalog_schema",
    "package_swift_clean_room",
    "project_yml_dag",
    "ci_workflow_macos",
    "swiftlint_rules",
    "app_store_submission_docs",
    "source_isolation_audit",
    "monetization_compliance_audit",
}

UI_CONTRACT_PROBE_IDS = {
    "ui_home_workspace_contract",
    "ui_editor_knowledge_contract",
    "ui_tasks_onboarding_settings_contract",
    "ui_vault_privacy_blur_contract",
    "ui_widgets_accessibility_paywall_contract",
}

REQUIRED_LOCALES = {"en", "es", "ar", "hi", "fr", "de"}
REQUIRED_USAGE_DESCRIPTIONS = (
    "NSFaceIDUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSSpeechRecognitionUsageDescription",
    "NSCameraUsageDescription",
    "NSPhotoLibraryUsageDescription",
)
FORBIDDEN_SDK_PATTERNS = (
    "FirebaseAnalytics",
    "GoogleMobileAds",
    "FBSDK",
    "Mixpanel",
    "Amplitude",
    "AppsFlyer",
    "Adjust",
    "Flurry",
    "AppLovin",
    "OneSignal",
)
PLACEHOLDER_PATTERNS = ("TODO", "TBD", "FIXME", "Lorem ipsum", "PLACEHOLDER")
WIDGET_CONTRACT_TOKENS = {
    "widget",
    "widgetbundle",
    "timelineprovider",
    "appintenttimelineprovider",
    "appintent",
    "widget_snapshot",
}
_SWIFT_ESC_MAP = {
    '"': '"',
    "'": "'",
    "\\": "\\",
    "n": "\n",
    "t": "\t",
    "r": "\r",
    "0": "\0",
}


def _contains_placeholder(text: str) -> str | None:
    for pat in PLACEHOLDER_PATTERNS:
        if re.search(rf"(?<![A-Za-z]){re.escape(pat)}(?![A-Za-z])", text, re.IGNORECASE):
            return pat
    return None


@dataclass
class ProbeResult:
    status: str  # "PASS" | "FAIL" | "NOT_IMPLEMENTED"
    probe_type: str
    details: str


def _find_first(target_dir: Path, candidates: list[str]) -> Path | None:
    for rel in candidates:
        p = target_dir / rel
        if p.is_file():
            return p
    return None


def _collect_swift_files(directory: Path) -> list[Path]:
    if not directory.is_dir():
        return []
    return sorted(p for p in directory.rglob("*.swift") if p.is_file())


def _read_texts(files: list[Path]) -> dict[Path, str]:
    out: dict[Path, str] = {}
    for f in files:
        try:
            out[f] = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
    return out


def _module_is_placeholder_only(mod_dir: Path) -> bool:
    """Return True iff mod_dir contains only official Module/Widgets placeholder stubs."""
    swift_files = _collect_swift_files(mod_dir)
    if not swift_files:
        return True

    for fpath in swift_files:
        raw = fpath.read_text(encoding="utf-8", errors="replace")
        stripped = strip_swift_comments(raw)
        lines = []
        for ln in stripped.splitlines():
            s = ln.strip()
            if (
                not s
                or s.startswith("import ")
                or s.startswith("#if")
                or s.startswith("#elseif")
                or s.startswith("#else")
                or s.startswith("#endif")
            ):
                continue
            lines.append(s)
        code = "\n".join(lines)

        has_non_stub_decl = bool(
            re.search(r"\b(func|class|struct|actor|protocol)\b", code)
            or re.search(r"\binit\s*\(", code)
        )
        if has_non_stub_decl:
            return False

        is_official_placeholder = (
            "Placeholder" in fpath.name
            or bool(
                re.search(
                    r"\bpublic\s+enum\s+(?:Core\w+|(?:AuPiDoX)?Widgets)\w*(?:Module|Placeholder)\b",
                    code,
                )
            )
        )
        if not is_official_placeholder:
            return False

    return True


_HARDCODED_CURRENCY_RE = re.compile(
    r"(?:"
    r"[$€£¥₹]\s*(?:\d+(?:[.,]\d+)*|\.\d+)"
    r"|\b(?:USD|EUR|GBP|JPY|INR|CAD|AUD|CHF)\s*(?:\d+(?:[.,]\d+)*|\.\d+)\b"
    r"|(?:(?<!\w)\.\d+|\b\d+(?:[.,]\d+)*)\s*(?:[$€£¥₹]|(?:USD|EUR|GBP|JPY|INR|CAD|AUD|CHF)\b)"
    r")",
    re.IGNORECASE,
)


def _lex_swift(
    source: str,
    start: int,
    stop_on_rparen: bool,
    strip_out: list[str],
    string_segments: list[str],
    literals_out: list[str] | None = None,
    spans_out: list[tuple[int, int, str, str]] | None = None,
) -> int:
    n = len(source)
    i = start
    paren_depth = 0

    while i < n:
        ch = source[i]

        if stop_on_rparen:
            if ch == "(":
                paren_depth += 1
            elif ch == ")":
                if paren_depth == 0:
                    return i
                paren_depth -= 1

        # 1. Single-line comment // ...
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            strip_out.append(" ")
            if i < n and source[i] == "\n":
                strip_out.append("\n")
                i += 1
            continue

        # 2. Nested block comment /* ... /* ... */ ... */
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            strip_out.append(" ")
            while i < n and depth > 0:
                if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    if source[i] == "\n":
                        strip_out.append("\n")
                    i += 1
            continue

        # 3. String literals: "...", """...""", #"..."#, #"""..."""#, etc.
        hash_count = 0
        if ch == "#":
            j = i
            while j < n and source[j] == "#":
                hash_count += 1
                j += 1
            if j >= n or source[j] != '"':
                strip_out.append(ch)
                i += 1
                continue
        elif ch != '"':
            strip_out.append(ch)
            i += 1
            continue

        lit_start = i
        quote_start = i + hash_count
        is_multiline = source[quote_start : quote_start + 3] == '"""'
        delim_quotes = '"""' if is_multiline else '"'
        opening = ("#" * hash_count) + delim_quotes
        closing = delim_quotes + ("#" * hash_count)
        esc_prefix = "\\" + ("#" * hash_count)

        strip_out.append(opening)
        k = i + len(opening)
        curr_seg: list[str] = []
        collect_lit = literals_out is not None or spans_out is not None
        curr_lit: list[str] | None = [] if collect_lit else None
        curr_currency: list[str] | None = [] if spans_out is not None else None

        while k < n:
            if source.startswith(closing, k):
                if curr_seg:
                    string_segments.append("".join(curr_seg))
                lit_str = "".join(curr_lit) if curr_lit is not None else ""
                if literals_out is not None:
                    literals_out.append(lit_str)
                strip_out.append(closing)
                k += len(closing)
                if spans_out is not None and curr_currency is not None:
                    spans_out.append((lit_start, k, lit_str, "".join(curr_currency)))
                break

            if not is_multiline and source[k] == "\n":
                # Malformed unclosed single-line string literal; stop string mode cleanly
                if curr_seg:
                    string_segments.append("".join(curr_seg))
                lit_str = "".join(curr_lit) if curr_lit is not None else ""
                if literals_out is not None:
                    literals_out.append(lit_str)
                strip_out.append("\n")
                k += 1
                if spans_out is not None and curr_currency is not None:
                    spans_out.append((lit_start, k, lit_str, "".join(curr_currency)))
                break

            if source.startswith(esc_prefix, k):
                after = k + len(esc_prefix)
                if after < n and source[after] == "(":
                    if curr_seg:
                        string_segments.append("".join(curr_seg))
                        curr_seg = []
                    if curr_lit is not None:
                        curr_lit.append("_INTERP_")
                    strip_out.append(esc_prefix + "(")
                    interp_end = _lex_swift(source, after + 1, True, strip_out, string_segments, None, None)
                    interp_expr = source[after + 1 : interp_end].strip()
                    if curr_currency is not None:
                        if re.fullmatch(r"(?:\d+(?:[.,_]\d+)*|\.\d+)", interp_expr):
                            curr_currency.append(interp_expr.replace("_", ""))
                        else:
                            curr_currency.append(" _INTERP_ ")
                    k = interp_end
                    if k < n and source[k] == ")":
                        strip_out.append(")")
                        k += 1
                    continue
                if after < n:
                    esc_seq = source[k : after + 1]
                    strip_out.append(esc_seq)
                    curr_seg.append(esc_seq)
                    if curr_lit is not None:
                        esc_ch = source[after]
                        if hash_count == 0 and esc_ch in _SWIFT_ESC_MAP:
                            decoded = _SWIFT_ESC_MAP[esc_ch]
                        else:
                            decoded = esc_seq
                        curr_lit.append(decoded)
                        if curr_currency is not None:
                            curr_currency.append(decoded)
                    k = after + 1
                    continue

            strip_out.append(source[k])
            curr_seg.append(source[k])
            if curr_lit is not None:
                curr_lit.append(source[k])
            if curr_currency is not None:
                curr_currency.append(source[k])
            k += 1
        else:
            if curr_seg:
                string_segments.append("".join(curr_seg))
            lit_str = "".join(curr_lit) if curr_lit is not None else ""
            if literals_out is not None:
                literals_out.append(lit_str)
            if spans_out is not None and curr_currency is not None:
                spans_out.append((lit_start, k, lit_str, "".join(curr_currency)))

        i = k

    return i


def strip_swift_comments(source: str) -> str:
    """Strip Swift // and nested /* ... */ comments while preserving string literals."""
    strip_out: list[str] = []
    string_segments: list[str] = []
    _lex_swift(source, 0, False, strip_out, string_segments)
    return "".join(strip_out)


def extract_non_interpolated_string_segments(source: str) -> list[str]:
    """Extract non-interpolated Swift string literal text segments (after comment stripping)."""
    strip_out: list[str] = []
    string_segments: list[str] = []
    _lex_swift(source, 0, False, strip_out, string_segments)
    return string_segments


def extract_swift_string_literals(source: str) -> list[str]:
    """Extract top-level Swift string literal contents with interpolations replaced and + concatenations joined."""
    strip_out: list[str] = []
    string_segments: list[str] = []
    spans_out: list[tuple[int, int, str, str]] = []
    _lex_swift(source, 0, False, strip_out, string_segments, None, spans_out)
    if not spans_out:
        return []

    joined: list[str] = [spans_out[0][2]]
    prev_end = spans_out[0][1]
    for lit_start, lit_end, lit_ddl, _ in spans_out[1:]:
        gap = source[prev_end:lit_start]
        if re.fullmatch(r"\s*\+\s*", gap):
            joined[-1] = joined[-1] + lit_ddl
        elif re.fullmatch(r"\s*\+\s*[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\s*\+\s*", gap):
            joined[-1] = joined[-1] + "_INTERP_" + lit_ddl
        else:
            joined.append(lit_ddl)
        prev_end = lit_end
    return joined


def _extract_currency_check_strings(source: str) -> list[str]:
    """Extract Swift string contents for currency scanning (joining + concat & numeric interpolations)."""
    strip_out: list[str] = []
    string_segments: list[str] = []
    spans_out: list[tuple[int, int, str, str]] = []
    _lex_swift(source, 0, False, strip_out, string_segments, None, spans_out)
    if not spans_out:
        return []

    joined: list[str] = [spans_out[0][3]]
    prev_end = spans_out[0][1]
    for lit_start, lit_end, _, lit_curr in spans_out[1:]:
        gap = source[prev_end:lit_start]
        if re.fullmatch(r"\s*\+\s*", gap):
            joined[-1] = joined[-1] + lit_curr
        else:
            joined.append(lit_curr)
        prev_end = lit_end
    return joined


_PRO_STEM_RE = re.compile(r"(?:^|[^A-Za-z]|[a-z])Pro(?=[A-Z0-9_]|$)")


def _is_paywall_or_pricing_file(fpath: Path, sources_dir: Path) -> bool:
    rel_parts = [p.lower() for p in fpath.relative_to(sources_dir).parts[:-1]]
    fname_lower = fpath.name.lower()
    if "paywall" in fname_lower or "paywall" in rel_parts:
        return True
    if "pricing" in fname_lower or "pricing" in rel_parts:
        return True
    if _PRO_STEM_RE.search(fpath.stem):
        return True
    return False


def _find_paywall_files(sources_dir: Path) -> list[Path]:
    roots = [
        d for d in (sources_dir / "Features", sources_dir / "App", sources_dir / "CoreMonetization")
        if d.is_dir()
    ]
    if not roots:
        roots = [sources_dir]
    out: set[Path] = set()
    for root in roots:
        for fpath in _collect_swift_files(root):
            if _is_paywall_or_pricing_file(fpath, sources_dir):
                out.add(fpath)
    return sorted(out)


def _find_monetization_currency_scan_files(sources_dir: Path) -> list[Path]:
    """Collect Paywall/Pricing/Pro UI files plus Settings/CoreMonetization sources for currency scanning."""
    out: set[Path] = set(_find_paywall_files(sources_dir))
    for sub in (sources_dir / "Features/Settings", sources_dir / "CoreMonetization"):
        for fpath in _collect_swift_files(sub):
            out.add(fpath)
    for sub in (sources_dir / "Features", sources_dir / "App"):
        for fpath in _collect_swift_files(sub):
            low = fpath.name.lower()
            if any(tok in low for tok in ("paywall", "pricing", "subscription", "monetiz", "storekit", "upgrade")):
                out.add(fpath)
    return sorted(out)


def _find_hardcoded_currency_prices(stripped_swift: str) -> list[str]:
    matches: list[str] = []
    for seg in _extract_currency_check_strings(stripped_swift):
        for m in _HARDCODED_CURRENCY_RE.finditer(seg):
            matches.append(m.group(0))
    return matches


def _check_app_privacy_blur(app_files: list[Path], stripped_texts: dict[Path, str]) -> list[str]:
    app_stripped = "\n".join(stripped_texts.get(f, "") for f in app_files)
    errs: list[str] = []
    if not re.search(r"\bscenePhase\b", app_stripped):
        errs.append("Sources/App missing scenePhase privacy overlay observer")
    if not re.search(r"\.inactive\b", app_stripped):
        errs.append("Sources/App must trigger privacy blur on scenePhase .inactive (App Switcher)")
    if not re.search(r"\.background\b", app_stripped):
        errs.append("Sources/App must maintain privacy blur on scenePhase .background")
    if not re.search(r"(privacy|\bblur\s*\(|\boverlay\s*\()", app_stripped, re.IGNORECASE):
        errs.append("Sources/App missing privacy overlay/blur presentation")
    return errs


def check_privacy_manifest(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    manifest_path = _find_first(
        target_dir,
        [
            "Sources/Resources/PrivacyInfo.xcprivacy",
            "Resources/PrivacyInfo.xcprivacy",
            "PrivacyInfo.xcprivacy",
        ],
    )
    if manifest_path is None:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:privacy_manifest_schema",
            f"Missing PrivacyInfo.xcprivacy under {target_dir}",
        )

    try:
        with manifest_path.open("rb") as fh:
            data = plistlib.load(fh)
    except Exception as exc:
        return ProbeResult(
            "FAIL",
            "static_compliance:privacy_manifest_schema",
            f"Invalid XML plist in {manifest_path.name}: {exc}",
        )

    if not isinstance(data, dict):
        return ProbeResult("FAIL", "static_compliance:privacy_manifest_schema", "Root plist must be dict")

    errors: list[str] = []
    allowed_root_keys = {
        "NSPrivacyTracking",
        "NSPrivacyTrackingDomains",
        "NSPrivacyCollectedDataTypes",
        "NSPrivacyAccessedAPITypes",
    }
    extra_root_keys = sorted(set(data.keys()) - allowed_root_keys)
    if extra_root_keys:
        errors.append(f"PrivacyInfo.xcprivacy contains unapproved root key(s): {extra_root_keys}")

    if data.get("NSPrivacyTracking") is not False:
        errors.append(f"NSPrivacyTracking must be boolean False, got {data.get('NSPrivacyTracking')!r}")

    if data.get("NSPrivacyTrackingDomains") != []:
        errors.append(f"NSPrivacyTrackingDomains must be empty array, got {data.get('NSPrivacyTrackingDomains')!r}")

    if data.get("NSPrivacyCollectedDataTypes") != []:
        errors.append(f"NSPrivacyCollectedDataTypes must be empty array, got {data.get('NSPrivacyCollectedDataTypes')!r}")

    api_types = data.get("NSPrivacyAccessedAPITypes")
    if not isinstance(api_types, list) or not api_types:
        errors.append("NSPrivacyAccessedAPITypes must be a non-empty array")
    else:
        found_reasons: dict[str, set[str]] = {}
        for idx, entry in enumerate(api_types):
            if not isinstance(entry, dict):
                errors.append(f"NSPrivacyAccessedAPITypes[{idx}] must be dict")
                continue
            expected_keys = {"NSPrivacyAccessedAPIType", "NSPrivacyAccessedAPITypeReasons"}
            if set(entry.keys()) != expected_keys:
                errors.append(
                    f"NSPrivacyAccessedAPITypes[{idx}] keys {set(entry.keys())} != {expected_keys} (TN3183)"
                )
                continue
            api_cat = entry["NSPrivacyAccessedAPIType"]
            reasons = entry["NSPrivacyAccessedAPITypeReasons"]
            if not isinstance(api_cat, str) or not api_cat.strip():
                errors.append(f"NSPrivacyAccessedAPITypes[{idx}] NSPrivacyAccessedAPIType must be a non-empty string")
                continue
            if (
                not isinstance(reasons, list)
                or not reasons
                or not all(isinstance(r, str) and r.strip() for r in reasons)
            ):
                errors.append(
                    f"NSPrivacyAccessedAPITypes[{idx}] NSPrivacyAccessedAPITypeReasons must be a non-empty list of non-empty strings"
                )
                continue
            found_reasons.setdefault(api_cat.strip(), set()).update(r.strip() for r in reasons)

        required_categories = params.get(
            "required_categories",
            {
                "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
                "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1", "DDA9.1"],
                "NSPrivacyAccessedAPICategoryDiskSpace": ["E174.1"],
            },
        )
        for cat, req_codes in required_categories.items():
            present = found_reasons.get(cat, set())
            missing = [c for c in req_codes if c not in present]
            if missing:
                errors.append(f"{cat} missing required reason code(s): {missing}")

        # Conditional SystemBootTime check if uptime APIs exist in Sources/
        sources_dir = target_dir / "Sources"
        if sources_dir.is_dir():
            source_texts = _read_texts(_collect_swift_files(sources_dir))
            uses_boot_time = any(
                "systemUptime" in strip_swift_comments(txt) or "mach_absolute_time" in strip_swift_comments(txt)
                for txt in source_texts.values()
            )
            if uses_boot_time:
                boot_reasons = found_reasons.get("NSPrivacyAccessedAPICategorySystemBootTime", set())
                if "35F9.1" not in boot_reasons:
                    errors.append("Sources use systemUptime/mach_absolute_time without SystemBootTime 35F9.1")

    if errors:
        return ProbeResult("FAIL", "static_compliance:privacy_manifest_schema", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:privacy_manifest_schema",
        f"Verified {manifest_path.relative_to(target_dir)} TN3183 schema & reason codes",
    )


def check_info_plist(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    plist_path = _find_first(
        target_dir,
        [
            "Sources/Resources/Info.plist",
            "Resources/Info.plist",
            "Info.plist",
        ],
    )
    if plist_path is None:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:info_plist_compliance",
            f"Missing Info.plist under {target_dir}",
        )

    try:
        with plist_path.open("rb") as fh:
            data = plistlib.load(fh)
    except Exception as exc:
        return ProbeResult("FAIL", "static_compliance:info_plist_compliance", f"Invalid Info.plist: {exc}")

    if not isinstance(data, dict):
        return ProbeResult("FAIL", "static_compliance:info_plist_compliance", "Info.plist root must be dict")

    errors: list[str] = []
    if data.get("ITSAppUsesNonExemptEncryption") is not False:
        errors.append(
            f"ITSAppUsesNonExemptEncryption must be boolean False, got {data.get('ITSAppUsesNonExemptEncryption')!r}"
        )

    keys_to_check = params.get("required_usage_keys", list(REQUIRED_USAGE_DESCRIPTIONS))
    for key in keys_to_check:
        val = data.get(key)
        if not isinstance(val, str) or len(val.strip()) < 15:
            errors.append(f"{key} missing or too short (< 15 chars)")
            continue
        upper = val.upper()
        for bad in PLACEHOLDER_PATTERNS:
            if bad.upper() in upper:
                errors.append(f"{key} contains placeholder token {bad!r}")

    ats = data.get("NSAppTransportSecurity")
    if isinstance(ats, dict) and ats.get("NSAllowsArbitraryLoads") is True:
        errors.append("NSAppTransportSecurity.NSAllowsArbitraryLoads must not be True")

    if errors:
        return ProbeResult("FAIL", "static_compliance:info_plist_compliance", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:info_plist_compliance",
        f"Verified {plist_path.relative_to(target_dir)} usage descriptions & export compliance",
    )


def check_storekit_config(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    sk_path = _find_first(
        target_dir,
        [
            "Sources/Resources/StoreKitConfig.storekit",
            "Resources/StoreKitConfig.storekit",
            "StoreKitConfig.storekit",
        ],
    )
    if sk_path is None:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:storekit_config_schema",
            f"Missing StoreKitConfig.storekit under {target_dir}",
        )

    try:
        data = json.loads(sk_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return ProbeResult("FAIL", "static_compliance:storekit_config_schema", f"Invalid JSON: {exc}")

    if not isinstance(data, dict):
        return ProbeResult("FAIL", "static_compliance:storekit_config_schema", "Root JSON must be object")

    errors: list[str] = []
    for key in ("identifier", "products", "subscriptionGroups", "version"):
        if key not in data:
            errors.append(f"Missing top-level key {key!r}")

    products_raw = data.get("products")
    if not isinstance(products_raw, list):
        errors.append("'products' must be a JSON array")
        products: list[Any] = []
    else:
        products = products_raw

    lifetime_products = [
        p for p in products
        if isinstance(p, dict) and p.get("type") == "NonConsumable"
    ]
    if not lifetime_products:
        errors.append("Missing NonConsumable Lifetime product in 'products'")

    groups_raw = data.get("subscriptionGroups")
    if not isinstance(groups_raw, list):
        errors.append("'subscriptionGroups' must be a JSON array")
        groups: list[Any] = []
    else:
        groups = groups_raw

    found_periods: set[str] = set()
    same_group_pair = False
    all_items: list[dict[str, Any]] = [p for p in products if isinstance(p, dict)]

    for g_idx, grp in enumerate(groups):
        if not isinstance(grp, dict):
            errors.append(f"subscriptionGroups[{g_idx}] must be an object")
            continue
        grp_name = grp.get("name")
        if isinstance(grp_name, str) and _contains_placeholder(grp_name):
            errors.append(f"subscriptionGroups[{g_idx}].name contains placeholder {grp_name!r}")
        subs = grp.get("subscriptions")
        if not isinstance(subs, list):
            errors.append(f"subscriptionGroups[{g_idx}].subscriptions must be a JSON array")
            continue
        grp_periods: set[str] = set()
        for s_idx, sub in enumerate(subs):
            if not isinstance(sub, dict):
                errors.append(f"subscriptionGroups[{g_idx}].subscriptions[{s_idx}] must be an object")
                continue
            all_items.append(sub)
            if sub.get("type") == "RecurringSubscription":
                period = sub.get("recurringSubscriptionPeriod")
                if isinstance(period, str):
                    grp_periods.add(period)
                    found_periods.add(period)
        if {"P1M", "P1Y"}.issubset(grp_periods):
            same_group_pair = True

    if "P1M" not in found_periods:
        errors.append("Missing Monthly recurringSubscriptionPeriod 'P1M'")
    if "P1Y" not in found_periods:
        errors.append("Missing Annual recurringSubscriptionPeriod 'P1Y'")
    if not same_group_pair and {"P1M", "P1Y"}.issubset(found_periods):
        errors.append("Monthly (P1M) and Annual (P1Y) must share the same subscriptionGroups entry")

    for item in all_items:
        pid = item.get("productID", "?")
        if not isinstance(pid, str) or not pid.strip():
            errors.append("Product/subscription missing productID")
        elif _contains_placeholder(pid):
            errors.append(f"{pid}: productID contains placeholder")

        ref_name = item.get("referenceName")
        if isinstance(ref_name, str) and _contains_placeholder(ref_name):
            errors.append(f"{pid}: referenceName contains placeholder {ref_name!r}")

        price = item.get("displayPrice")
        if isinstance(price, bool) or price is None or (not isinstance(price, (str, int, float))):
            errors.append(f"{pid}: missing/invalid displayPrice {price!r}")
        else:
            price_str = str(price).strip()
            if not price_str or _contains_placeholder(price_str) or not re.fullmatch(r"\d+(?:\.\d+)?", price_str):
                errors.append(f"{pid}: displayPrice must be a valid numeric price, got {price!r}")

        locs = item.get("localizations")
        if not isinstance(locs, list) or not locs:
            errors.append(f"{pid}: missing localizations")
        else:
            for loc in locs:
                if not isinstance(loc, dict):
                    errors.append(f"{pid}: localization entry must be an object")
                    continue
                dname = loc.get("displayName")
                desc = loc.get("description")
                if not isinstance(dname, str) or not dname.strip() or not isinstance(desc, str) or not desc.strip():
                    errors.append(f"{pid}: localization missing displayName/description")
                    continue
                if _contains_placeholder(dname):
                    errors.append(f"{pid}: displayName contains placeholder {dname!r}")
                if _contains_placeholder(desc):
                    errors.append(f"{pid}: description contains placeholder {desc!r}")

    req_period = params.get("require_period")
    if req_period and req_period not in found_periods:
        errors.append(f"Requested period {req_period!r} not configured")

    if errors:
        return ProbeResult("FAIL", "static_compliance:storekit_config_schema", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:storekit_config_schema",
        f"Verified {sk_path.relative_to(target_dir)} (P1M, P1Y, NonConsumable Lifetime, localizations)",
    )


def check_localization_catalog(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    loc_path = _find_first(
        target_dir,
        [
            "Sources/Resources/Localizable.xcstrings",
            "Resources/Localizable.xcstrings",
            "Localizable.xcstrings",
        ],
    )
    if loc_path is None:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:localization_catalog_schema",
            f"Missing Localizable.xcstrings under {target_dir}",
        )

    try:
        data = json.loads(loc_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return ProbeResult("FAIL", "static_compliance:localization_catalog_schema", f"Invalid JSON: {exc}")

    strings = data.get("strings")
    if not isinstance(strings, dict) or not strings:
        return ProbeResult("FAIL", "static_compliance:localization_catalog_schema", "'strings' must be non-empty object")

    min_keys = int(params.get("min_keys", 5))
    errors: list[str] = []
    if len(strings) < min_keys:
        errors.append(f"Expected >= {min_keys} localized keys, found {len(strings)}")

    req_locales = set(params.get("required_locales", REQUIRED_LOCALES))
    seen_locales: set[str] = set()
    src_lang = data.get("sourceLanguage")
    if isinstance(src_lang, str) and src_lang:
        seen_locales.add(src_lang)

    empty_entries: list[str] = []
    missing_key_locales: list[str] = []
    for key, entry in strings.items():
        if not isinstance(entry, dict):
            errors.append(f"Key {key!r} entry is not dict")
            continue
        locs = entry.get("localizations")
        if not isinstance(locs, dict):
            errors.append(f"Key {key!r} missing 'localizations' object")
            continue
        for req_lang in sorted(req_locales):
            if req_lang not in locs:
                missing_key_locales.append(f"{key}[{req_lang}]")
        for lang, lval in locs.items():
            seen_locales.add(lang)
            if isinstance(lval, dict) and isinstance(lval.get("stringUnit"), dict):
                val = lval["stringUnit"].get("value", "")
                if not isinstance(val, str) or not val.strip():
                    empty_entries.append(f"{key}[{lang}]")
                elif _contains_placeholder(val):
                    empty_entries.append(f"{key}[{lang}]={val!r}")
            elif not (isinstance(lval, dict) and isinstance(lval.get("variations"), dict) and lval["variations"]):
                empty_entries.append(f"{key}[{lang}]")

    missing_locales = sorted(req_locales - seen_locales)
    if missing_locales:
        errors.append(f"Missing required locales: {missing_locales}")
    if missing_key_locales:
        errors.append(f"Keys missing required locale translations: {missing_key_locales[:5]}")
    if empty_entries:
        errors.append(f"Empty/placeholder translations: {empty_entries[:5]}")

    if errors:
        return ProbeResult("FAIL", "static_compliance:localization_catalog_schema", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:localization_catalog_schema",
        f"Verified {len(strings)} keys across locales {sorted(seen_locales)}",
    )


def check_package_swift(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    pkg_path = target_dir / "Package.swift"
    if not pkg_path.is_file():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:package_swift_clean_room",
            f"Missing Package.swift at {pkg_path}",
        )

    text = pkg_path.read_text(encoding="utf-8", errors="replace")
    errors: list[str] = []
    if not re.search(r"swift-tools-version:\s*(6\.0|5\.10)", text):
        errors.append("Package.swift missing swift-tools-version 6.0 or 5.10")

    stripped_text = strip_swift_comments(text)
    if re.search(r"\.package\s*\((?:[^()]|\([^()]*\))*\burl\s*:", stripped_text, re.DOTALL):
        errors.append("Package.swift must have zero external remote .package(url:) dependencies")

    for sdk in FORBIDDEN_SDK_PATTERNS:
        if sdk.lower() in stripped_text.lower():
            errors.append(f"Forbidden third-party SDK reference {sdk!r} in Package.swift")

    for mod in ("CoreSecurity", "CoreStorage", "CoreSearch", "CoreAI", "CoreMonetization"):
        if f'"{mod}"' not in stripped_text:
            errors.append(f"Package.swift missing target {mod!r}")

    if errors:
        return ProbeResult("FAIL", "static_compliance:package_swift_clean_room", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:package_swift_clean_room",
        "Verified Package.swift clean-room zero-external-dep manifest and 5 Core targets",
    )


def _extract_target_deps(target_cfg: dict[str, Any]) -> set[str]:
    deps: set[str] = set()
    for d in target_cfg.get("dependencies", []) or []:
        if isinstance(d, dict):
            if "target" in d:
                deps.add(str(d["target"]))
            elif "sdk" in d:
                deps.add(str(d["sdk"]))
        elif isinstance(d, str):
            deps.add(d)
    return deps


def _has_cycle(graph: dict[str, set[str]]) -> list[str] | None:
    state: dict[str, int] = {}  # 0=unvisited, 1=visiting, 2=done

    def dfs(node: str, stack: list[str]) -> list[str] | None:
        state[node] = 1
        for nxt in graph.get(node, set()):
            if nxt not in graph:
                continue
            if state.get(nxt, 0) == 1:
                return stack[stack.index(nxt):] + [nxt]
            if state.get(nxt, 0) == 0:
                cyc = dfs(nxt, stack + [nxt])
                if cyc:
                    return cyc
        state[node] = 2
        return None

    for n in graph:
        if state.get(n, 0) == 0:
            cyc = dfs(n, [n])
            if cyc:
                return cyc
    return None


def check_project_yml(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    proj_path = target_dir / "project.yml"
    if not proj_path.is_file():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:project_yml_dag",
            f"Missing project.yml at {proj_path}",
        )

    try:
        cfg = yaml.safe_load(proj_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return ProbeResult("FAIL", "static_compliance:project_yml_dag", f"Invalid YAML in project.yml: {exc}")

    if not isinstance(cfg, dict) or not isinstance(cfg.get("targets"), dict):
        return ProbeResult("FAIL", "static_compliance:project_yml_dag", "project.yml missing 'targets' mapping")

    targets = cfg["targets"]
    errors: list[str] = []

    if cfg.get("packages"):
        for pkg_name, pkg_val in (cfg["packages"] or {}).items():
            if isinstance(pkg_val, dict) and ("url" in pkg_val or "github" in pkg_val):
                errors.append(f"project.yml declares external package {pkg_name!r}")

    graph: dict[str, set[str]] = {name: _extract_target_deps(tcfg or {}) for name, tcfg in targets.items()}
    cycle = _has_cycle(graph)
    if cycle:
        errors.append(f"Cyclic dependency detected in project.yml: {' -> '.join(cycle)}")

    widget_deps = graph.get("AuPiDoXWidgets", set())
    forbidden_widget_deps = {d for d in widget_deps if d.startswith("Core") or d.startswith("Feature")}
    if "AuPiDoXWidgets" not in targets:
        errors.append("Missing AuPiDoXWidgets target in project.yml")
    elif forbidden_widget_deps:
        errors.append(f"AuPiDoXWidgets must not link Core/Feature modules: {sorted(forbidden_widget_deps)}")

    core_ai_deps = graph.get("CoreAI", set())
    if {"CoreStorage", "CoreSecurity"} & core_ai_deps:
        errors.append(f"CoreAI must not depend on CoreStorage/CoreSecurity: {sorted(core_ai_deps)}")

    core_search_deps = graph.get("CoreSearch", set())
    if "AuPiDoXWidgets" in core_search_deps:
        errors.append("CoreSearch cannot depend on AuPiDoXWidgets")

    if "AuPiDoXUITests" not in targets and "UITests" not in targets:
        errors.append("Missing UI test target (AuPiDoXUITests / UITests) in project.yml")

    if errors:
        return ProbeResult("FAIL", "static_compliance:project_yml_dag", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:project_yml_dag",
        f"Verified acyclic DAG across {len(targets)} targets in project.yml",
    )


def check_ci_workflow(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    wf_path = target_dir / ".github/workflows/ios-ci.yml"
    if not wf_path.is_file():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:ci_workflow_macos",
            f"Missing .github/workflows/ios-ci.yml at {wf_path}",
        )

    raw = wf_path.read_text(encoding="utf-8", errors="replace")
    try:
        wf = yaml.safe_load(raw)
    except Exception as exc:
        return ProbeResult("FAIL", "static_compliance:ci_workflow_macos", f"Invalid YAML: {exc}")

    if not isinstance(wf, dict) or not isinstance(wf.get("jobs"), dict):
        return ProbeResult("FAIL", "static_compliance:ci_workflow_macos", "CI workflow missing 'jobs'")

    errors: list[str] = []
    runs_on_macos15 = any(
        isinstance(job, dict) and "macos-15" in str(job.get("runs-on", ""))
        for job in wf["jobs"].values()
    )
    if not runs_on_macos15:
        errors.append("CI workflow must target runs-on: macos-15")
    if "xcodebuild" not in raw:
        errors.append("CI workflow missing xcodebuild command")
    if "test" not in raw:
        errors.append("CI workflow missing test execution")
    if "swiftlint" not in raw.lower():
        errors.append("CI workflow missing SwiftLint validation step")
    if "privacyinfo.xcprivacy" not in raw.lower() and "validate_compliance" not in raw.lower():
        errors.append("CI workflow missing PrivacyInfo/compliance validation step")

    if errors:
        return ProbeResult("FAIL", "static_compliance:ci_workflow_macos", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:ci_workflow_macos",
        "Verified macos-15 xcodebuild, SwiftLint, and privacy compliance CI workflow",
    )


def check_swiftlint(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    lint_path = target_dir / ".swiftlint.yml"
    if not lint_path.is_file():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:swiftlint_rules",
            f"Missing .swiftlint.yml at {lint_path}",
        )
    try:
        cfg = yaml.safe_load(lint_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return ProbeResult("FAIL", "static_compliance:swiftlint_rules", f"Invalid YAML in .swiftlint.yml: {exc}")
    if not isinstance(cfg, dict) or not cfg:
        return ProbeResult("FAIL", "static_compliance:swiftlint_rules", ".swiftlint.yml must be non-empty YAML dict")
    return ProbeResult("PASS", "static_compliance:swiftlint_rules", "Verified valid .swiftlint.yml configuration")


def check_app_store_docs(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    sub_dir = target_dir / "AppStoreSubmission"
    if not sub_dir.is_dir():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:app_store_submission_docs",
            f"Missing AppStoreSubmission/ directory at {sub_dir}",
        )

    required_files = {
        "COMPLIANCE_CHECKLIST.md": ["2.1", "3.1.2", "4.0", "5.1.1"],
        "PRIVACY_POLICY.md": ["privacy", "vault", "local"],
        "EXPORT_COMPLIANCE.md": ["ITSAppUsesNonExemptEncryption", "CryptoKit", "AES"],
        "STORE_METADATA.md": ["Subtitle", "Keywords", "4+"],
    }
    target_doc = params.get("doc")
    if target_doc and target_doc in required_files:
        required_files = {target_doc: required_files[target_doc]}

    errors: list[str] = []
    for fname, must_terms in required_files.items():
        fpath = sub_dir / fname
        if not fpath.is_file():
            errors.append(f"Missing AppStoreSubmission/{fname}")
            continue
        content = fpath.read_text(encoding="utf-8", errors="replace")
        if len(content.strip()) < 250:
            errors.append(f"{fname} too short (< 250 chars)")
        for bad in PLACEHOLDER_PATTERNS:
            if re.search(rf"\b{re.escape(bad)}\b", content, re.IGNORECASE):
                errors.append(f"{fname} contains placeholder {bad!r}")
        for term in must_terms:
            if term.lower() not in content.lower():
                errors.append(f"{fname} missing required reference {term!r}")

        if fname == "STORE_METADATA.md":
            sub_m = re.search(r"(?im)^(?:#+\s*)?subtitle\s*[:\-]\s*(.+)$", content)
            if sub_m:
                sub_val = sub_m.group(1).strip().strip("`\"'")
                if len(sub_val) > 30:
                    errors.append(f"STORE_METADATA.md subtitle exceeds 30 chars ({len(sub_val)})")
            kw_m = re.search(r"(?im)^(?:#+\s*)?keywords\s*[:\-]\s*(.+)$", content)
            if kw_m:
                kw_val = kw_m.group(1).strip().strip("`\"'")
                if len(kw_val) > 100:
                    errors.append(f"STORE_METADATA.md keywords exceed 100 chars ({len(kw_val)})")

    if errors:
        return ProbeResult("FAIL", "static_compliance:app_store_submission_docs", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:app_store_submission_docs",
        f"Verified AppStoreSubmission docs: {list(required_files.keys())}",
    )


def check_source_isolation(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    scope = params.get("scope", "all")
    if not isinstance(scope, str) or scope not in VALID_ISOLATION_SCOPES:
        return ProbeResult(
            "FAIL",
            "static_compliance:source_isolation_audit",
            f"Invalid or unrecognized source_isolation_audit scope {scope!r} "
            f"(allowed: {sorted(VALID_ISOLATION_SCOPES)})",
        )

    sources_dir = target_dir / "Sources"
    if not sources_dir.is_dir():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:source_isolation_audit",
            f"Missing Sources/ directory at {sources_dir}",
        )

    all_swift = _collect_swift_files(sources_dir)
    if not all_swift:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:source_isolation_audit",
            "No Swift files found under Sources/",
        )

    raw_texts = _read_texts(all_swift)
    texts = {f: strip_swift_comments(txt) for f, txt in raw_texts.items()}
    errors: list[str] = []
    not_impl_reasons: list[str] = []

    # 1. Zero third-party ad/tracking SDKs anywhere in Sources
    for fpath, txt in texts.items():
        for sdk in FORBIDDEN_SDK_PATTERNS:
            if re.search(rf"\bimport\s+{re.escape(sdk)}\b", txt):
                errors.append(f"Forbidden tracking/ad import {sdk} in {fpath.relative_to(target_dir)}")

    # 2. MainSearch isolation: scan ALL CoreSearch files & require real MainSearchService declaration
    if scope in ("all", "main_search"):
        search_files = _collect_swift_files(sources_dir / "CoreSearch")
        if not search_files:
            not_impl_reasons.append("Sources/CoreSearch missing")
        else:
            for fpath in search_files:
                txt = texts.get(fpath, "")
                for forbidden in ("VaultStore", "VaultDatabase", "DecoyVault"):
                    if forbidden in txt:
                        errors.append(
                            f"MainSearch isolation breach: {forbidden!r} referenced in {fpath.relative_to(target_dir)}"
                        )
                if not fpath.name.startswith("EphemeralVaultSearch") and "VaultAccessGrant" in txt:
                    errors.append(
                        f"CoreSearch isolation breach: 'VaultAccessGrant' referenced outside EphemeralVaultSearch* in {fpath.relative_to(target_dir)}"
                    )
            has_main_search = any(
                re.search(r"\b(?:final\s+)?(?:class|struct|actor)\s+MainSearchService\b", texts.get(f, ""))
                for f in search_files
            )
            if not has_main_search:
                not_impl_reasons.append("Sources/CoreSearch missing non-placeholder MainSearchService implementation")

    # 3. Widgets isolation: zero Core* imports and zero VaultStore/VaultAccessGrant
    if scope in ("all", "widgets"):
        widgets_dir = sources_dir / "Widgets"
        widget_files = _collect_swift_files(widgets_dir)
        if not widget_files:
            not_impl_reasons.append("Sources/Widgets missing")
        else:
            for fpath in widget_files:
                txt = texts.get(fpath, "")
                for core_mod in ("CoreSecurity", "CoreStorage", "CoreSearch", "CoreAI", "CoreMonetization"):
                    if re.search(rf"\bimport\s+{core_mod}\b", txt):
                        errors.append(f"Widgets must not import {core_mod} ({fpath.relative_to(target_dir)})")
                for forbidden in ("VaultDatabase", "VaultStore", "VaultAccessGrant", "vault_store.sqlite"):
                    if forbidden in txt:
                        errors.append(f"Widgets isolation breach: {forbidden!r} in {fpath.relative_to(target_dir)}")

            widget_combined = "\n".join(texts.get(f, "") for f in widget_files)
            has_widget_impl = bool(
                re.search(
                    r"\b(?:Widget|WidgetBundle|TimelineProvider|AppIntentTimelineProvider|AppIntent)\b|widget_snapshot",
                    widget_combined,
                )
            )
            if _module_is_placeholder_only(widgets_dir):
                not_impl_reasons.append(
                    "Sources/Widgets contains only placeholder stubs (missing WidgetKit/AppIntent/widget_snapshot implementation)"
                )
            elif not has_widget_impl:
                errors.append(
                    "Sources/Widgets missing Widget/WidgetBundle/TimelineProvider/AppIntent/widget_snapshot implementation"
                )

    # 4. CoreAI isolation: zero import CoreStorage / CoreSecurity, BYOK checks SensitivityCheckedPayload
    if scope in ("all", "core_ai"):
        ai_files = _collect_swift_files(sources_dir / "CoreAI")
        if not ai_files:
            not_impl_reasons.append("Sources/CoreAI missing")
        else:
            ai_combined = "\n".join(texts.get(f, "") for f in ai_files)
            for fpath in ai_files:
                txt = texts.get(fpath, "")
                for forbidden_imp in ("CoreStorage", "CoreSecurity"):
                    if re.search(rf"\bimport\s+{forbidden_imp}\b", txt):
                        errors.append(f"CoreAI must not import {forbidden_imp} ({fpath.relative_to(target_dir)})")
            if "SensitivityCheckedPayload" not in ai_combined:
                errors.append("CoreAI missing SensitivityCheckedPayload Vault guard")

    # 5. Storage security primitives (PRAGMA secure_delete, NSFileProtectionComplete)
    if scope in ("all", "storage_security"):
        storage_files = _collect_swift_files(sources_dir / "CoreStorage")
        if not storage_files:
            not_impl_reasons.append("Sources/CoreStorage missing")
        else:
            st_combined = "\n".join(texts.get(f, "") for f in storage_files)
            if "secure_delete" not in st_combined:
                errors.append("CoreStorage missing PRAGMA secure_delete")
            if (
                "FileProtectionType.complete" not in st_combined
                and "NSFileProtectionComplete" not in st_combined
                and "completeFileProtection" not in st_combined
            ):
                errors.append("CoreStorage missing NSFileProtectionComplete / FileProtectionType.complete")

    # 6. App scenePhase .inactive + .background privacy blur
    if scope in ("all", "privacy_blur"):
        app_files = _collect_swift_files(sources_dir / "App")
        if not app_files:
            not_impl_reasons.append("Sources/App missing")
        else:
            errors.extend(_check_app_privacy_blur(app_files, texts))

    # 7. ClipboardGuard 30s & changeCount
    if scope in ("all", "clipboard_guard"):
        sec_files = _collect_swift_files(sources_dir / "CoreSecurity")
        if not sec_files:
            not_impl_reasons.append("Sources/CoreSecurity missing")
        else:
            sec_combined = "\n".join(texts.get(f, "") for f in sec_files)
            if "ClipboardGuard" not in sec_combined or "changeCount" not in sec_combined:
                errors.append("CoreSecurity missing ClipboardGuard changeCount-guarded wipe")

    if errors:
        return ProbeResult("FAIL", "static_compliance:source_isolation_audit", "; ".join(errors))
    if not_impl_reasons:
        return ProbeResult("NOT_IMPLEMENTED", "static_compliance:source_isolation_audit", "; ".join(not_impl_reasons))
    return ProbeResult(
        "PASS",
        "static_compliance:source_isolation_audit",
        f"Verified source isolation & security contracts (scope={scope})",
    )


def check_monetization_compliance(target_dir: Path, params: dict[str, Any] | None = None) -> ProbeResult:
    sources_dir = target_dir / "Sources"
    if not sources_dir.is_dir():
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:monetization_compliance_audit",
            "Sources/ directory missing",
        )
    mon_files = _collect_swift_files(sources_dir / "CoreMonetization")
    feat_files = _collect_swift_files(sources_dir / "Features")
    if not mon_files:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            "static_compliance:monetization_compliance_audit",
            "Sources/CoreMonetization missing",
        )

    raw_texts = _read_texts(mon_files + feat_files)
    texts = {f: strip_swift_comments(txt) for f, txt in raw_texts.items()}
    mon_combined = "\n".join(texts.get(f, "") for f in mon_files)
    errors: list[str] = []

    if "displayPrice" not in mon_combined:
        errors.append("CoreMonetization missing dynamic Product.displayPrice usage")
    if "restorePurchases" not in mon_combined and "AppStore.sync" not in mon_combined:
        errors.append("CoreMonetization missing Restore Purchases (restorePurchases / AppStore.sync)")

    currency_scan_files = _find_monetization_currency_scan_files(sources_dir)
    for pf in currency_scan_files:
        ptxt = texts.get(pf)
        if ptxt is None:
            ptxt = strip_swift_comments(pf.read_text(encoding="utf-8", errors="replace"))
        hardcoded = _find_hardcoded_currency_prices(ptxt)
        if hardcoded:
            errors.append(
                f"Paywall view {pf.relative_to(target_dir)} contains hardcoded currency price literal(s): {hardcoded}"
            )

    paywall_files = _find_paywall_files(sources_dir)
    if not paywall_files:
        if errors:
            return ProbeResult("FAIL", "static_compliance:monetization_compliance_audit", "; ".join(errors))
        if feat_files:
            errors.append("Missing Paywall* SwiftUI view under Sources/Features/")
        else:
            return ProbeResult(
                "NOT_IMPLEMENTED",
                "static_compliance:monetization_compliance_audit",
                "Missing Paywall* SwiftUI view",
            )
    else:
        paywall_combined = "\n".join(
            texts.get(pf) or strip_swift_comments(pf.read_text(encoding="utf-8", errors="replace"))
            for pf in paywall_files
        )
        if "displayPrice" not in paywall_combined:
            errors.append("Paywall view missing dynamic Product.displayPrice usage")
        if (
            "restorePurchases" not in paywall_combined
            and "AppStore.sync" not in paywall_combined
            and "restore" not in paywall_combined.lower()
        ):
            errors.append("Paywall view missing Restore Purchases control")
        if "terms" not in paywall_combined.lower() or "privacy" not in paywall_combined.lower():
            errors.append("Paywall view missing Terms & Privacy Policy links (Guideline 3.1.2)")

    if feat_files:
        feat_combined = "\n".join(texts.get(f, "") for f in feat_files)
        if "Privacy" not in feat_combined or "Terms" not in feat_combined:
            errors.append("Paywall/Settings UI missing Terms & Privacy Policy links (Guideline 3.1.2)")

    if errors:
        return ProbeResult("FAIL", "static_compliance:monetization_compliance_audit", "; ".join(errors))
    return ProbeResult(
        "PASS",
        "static_compliance:monetization_compliance_audit",
        "Verified StoreKit 2 displayPrice, Paywall compliance, Restore Purchases, and Terms/Privacy",
    )


def check_ui_contract(target_dir: Path, probe_id: str, params: dict[str, Any] | None = None) -> ProbeResult:
    params = params or {}
    sources_dir = target_dir / "Sources"
    ui_tests_dir = target_dir / "Tests/UITests"

    required_dirs = {
        "ui_home_workspace_contract": [sources_dir / "Features/Home"],
        "ui_editor_knowledge_contract": [sources_dir / "Features/Editor"],
        "ui_tasks_onboarding_settings_contract": [
            sources_dir / "Features/Tasks",
            sources_dir / "Features/Onboarding",
            sources_dir / "Features/Settings",
        ],
        "ui_vault_privacy_blur_contract": [sources_dir / "Features/Vault", sources_dir / "App"],
        "ui_widgets_accessibility_paywall_contract": [sources_dir / "Widgets", sources_dir / "Features"],
    }.get(probe_id, [sources_dir])

    missing_dirs = [str(d.relative_to(target_dir)) for d in required_dirs if not d.is_dir()]
    if missing_dirs:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            f"ui_xcuitest_contract:{probe_id}",
            f"Missing UI source module(s): {missing_dirs}",
        )

    swift_files: list[Path] = []
    for d in required_dirs:
        swift_files.extend(_collect_swift_files(d))
    if not swift_files:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            f"ui_xcuitest_contract:{probe_id}",
            f"No Swift UI files under {[str(d.relative_to(target_dir)) for d in required_dirs]}",
        )

    ui_test_files = _collect_swift_files(ui_tests_dir)
    if not ui_test_files:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            f"ui_xcuitest_contract:{probe_id}",
            "Missing XCUITest files under Tests/UITests/",
        )

    raw_src = _read_texts(swift_files)
    src_texts = {f: strip_swift_comments(txt) for f, txt in raw_src.items()}
    src_combined = "\n".join(src_texts.values())

    raw_tests = _read_texts(ui_test_files)
    test_combined = "\n".join(strip_swift_comments(txt) for txt in raw_tests.values())

    errors: list[str] = []
    for fpath, txt in src_texts.items():
        if "Lorem ipsum" in txt:
            errors.append(f"Placeholder text in {fpath.relative_to(target_dir)}")

    required_symbols = params.get("required_ui_tokens", [])
    required_test_tokens = params.get("required_uitest_tokens", [])

    if probe_id == "ui_vault_privacy_blur_contract":
        app_files = _collect_swift_files(sources_dir / "App")
        if not app_files:
            return ProbeResult(
                "NOT_IMPLEMENTED",
                f"ui_xcuitest_contract:{probe_id}",
                "Missing Swift UI files under Sources/App",
            )
        errors.extend(_check_app_privacy_blur(app_files, src_texts))
        app_stripped = "\n".join(src_texts.get(f, "") for f in app_files)
        for tok in required_symbols:
            if tok.lower() in {"scenephase", "inactive"}:
                if tok.lower() not in app_stripped.lower():
                    errors.append(f"Sources/App missing privacy blur contract token {tok!r}")
            elif tok.lower() not in src_combined.lower():
                errors.append(f"UI sources missing contract token {tok!r}")
    elif probe_id == "ui_widgets_accessibility_paywall_contract":
        widgets_dir = sources_dir / "Widgets"
        requires_widget_contract = any(tok.lower() in WIDGET_CONTRACT_TOKENS for tok in required_symbols)
        if requires_widget_contract and _module_is_placeholder_only(widgets_dir):
            return ProbeResult(
                "NOT_IMPLEMENTED",
                f"ui_xcuitest_contract:{probe_id}",
                "Sources/Widgets contains only placeholder stubs (missing WidgetKit/AppIntent/TimelineProvider implementation)",
            )
        widgets_combined = "\n".join(
            src_texts.get(f, "") for f in _collect_swift_files(widgets_dir)
        )

        currency_scan_files = _find_monetization_currency_scan_files(sources_dir)
        for pf in currency_scan_files:
            ptxt = src_texts.get(pf)
            if ptxt is None:
                ptxt = strip_swift_comments(pf.read_text(encoding="utf-8", errors="replace"))
            hardcoded = _find_hardcoded_currency_prices(ptxt)
            if hardcoded:
                errors.append(
                    f"Paywall view {pf.relative_to(target_dir)} contains hardcoded currency price literal(s): {hardcoded}"
                )

        paywall_files = _find_paywall_files(sources_dir)
        feat_swift = _collect_swift_files(sources_dir / "Features")
        if not paywall_files:
            if errors:
                return ProbeResult("FAIL", f"ui_xcuitest_contract:{probe_id}", "; ".join(errors))
            if not feat_swift:
                return ProbeResult(
                    "NOT_IMPLEMENTED",
                    f"ui_xcuitest_contract:{probe_id}",
                    "Missing Paywall* SwiftUI view under Sources/Features/",
                )
            errors.append("Missing Paywall* SwiftUI view under Sources/Features/")
        else:
            paywall_combined = "\n".join(
                src_texts.get(pf) or strip_swift_comments(pf.read_text(encoding="utf-8", errors="replace"))
                for pf in paywall_files
            )
            has_paywall_uitest = any(t.lower() == "paywall" for t in required_test_tokens)
            paywall_tokens = {"displayprice", "restore", "terms", "privacy"}
            if has_paywall_uitest:
                paywall_tokens.update({"accessibilitylabel", "accessibilityidentifier"})
                if "displayprice" not in paywall_combined.lower():
                    errors.append("Paywall view missing dynamic Product.displayPrice usage")
                if (
                    "restore" not in paywall_combined.lower()
                    and "appstore.sync" not in paywall_combined.lower()
                ):
                    errors.append("Paywall view missing Restore Purchases control")
                if "terms" not in paywall_combined.lower() or "privacy" not in paywall_combined.lower():
                    errors.append("Paywall view missing Terms & Privacy Policy links")

            for tok in required_symbols:
                low_tok = tok.lower()
                if low_tok in WIDGET_CONTRACT_TOKENS:
                    if low_tok not in widgets_combined.lower():
                        errors.append(f"Sources/Widgets missing widget contract token {tok!r}")
                elif low_tok in paywall_tokens:
                    if low_tok not in paywall_combined.lower():
                        errors.append(f"Paywall view missing contract token {tok!r}")
                elif low_tok not in src_combined.lower():
                    errors.append(f"UI sources missing contract token {tok!r}")
    else:
        for tok in required_symbols:
            if tok.lower() not in src_combined.lower():
                errors.append(f"UI sources missing contract token {tok!r}")

    if "accessibilityLabel" not in src_combined and "accessibilityIdentifier" not in src_combined:
        errors.append("UI sources missing VoiceOver accessibilityLabel/accessibilityIdentifier")

    if "XCUIApplication" not in test_combined and "XCTestCase" not in test_combined:
        errors.append("Tests/UITests missing XCUIApplication/XCTestCase journeys")

    for tok in required_test_tokens:
        if tok.lower() not in test_combined.lower():
            errors.append(f"Tests/UITests missing journey coverage for {tok!r}")

    if errors:
        return ProbeResult("FAIL", f"ui_xcuitest_contract:{probe_id}", "; ".join(errors))
    return ProbeResult(
        "PASS",
        f"ui_xcuitest_contract:{probe_id}",
        f"Verified {len(swift_files)} UI source files and {len(ui_test_files)} XCUITest files for {probe_id}",
    )


def run_static_or_ui_probe(case: dict[str, Any], target_dir: Path) -> ProbeResult:
    """Dispatch static_compliance or ui_xcuitest_contract probe for a test case."""
    probe_id = case["probe_id"]
    params = case.get("probe_params", {})
    kind = case["probe_kind"]

    if kind == "ui_xcuitest_contract":
        return check_ui_contract(target_dir, probe_id, params)

    dispatch = {
        "privacy_manifest_schema": check_privacy_manifest,
        "info_plist_compliance": check_info_plist,
        "storekit_config_schema": check_storekit_config,
        "localization_catalog_schema": check_localization_catalog,
        "package_swift_clean_room": check_package_swift,
        "project_yml_dag": check_project_yml,
        "ci_workflow_macos": check_ci_workflow,
        "swiftlint_rules": check_swiftlint,
        "app_store_submission_docs": check_app_store_docs,
        "source_isolation_audit": check_source_isolation,
        "monetization_compliance_audit": check_monetization_compliance,
    }
    fn = dispatch.get(probe_id)
    if fn is None:
        return ProbeResult("FAIL", f"static_compliance:{probe_id}", f"Unknown static probe_id {probe_id!r}")
    return fn(target_dir, params)
