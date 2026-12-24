#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

/usr/bin/python3 - "$ROOT" <<'PY'
import json
import plistlib
import re
import sys
from pathlib import Path
try:
    import yaml
except ImportError:
    yaml = None

root = Path(sys.argv[1])
errors = []

def check(cond, msg):
    if not cond:
        errors.append(msg)

# 1. Info.plist purpose strings + Export compliance
with (root / "Sources/Resources/Info.plist").open("rb") as f:
    info = plistlib.load(f)
for key in (
    "NSFaceIDUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSSpeechRecognitionUsageDescription",
    "NSCameraUsageDescription",
    "NSPhotoLibraryUsageDescription",
):
    check(bool(info.get(key)), f"Info.plist missing {key}")
check(info.get("ITSAppUsesNonExemptEncryption") is False, "ITSAppUsesNonExemptEncryption must be false")

# 2. PrivacyInfo.xcprivacy
with (root / "Sources/Resources/PrivacyInfo.xcprivacy").open("rb") as f:
    priv = plistlib.load(f)
check(priv.get("NSPrivacyTracking") is False, "NSPrivacyTracking must be false")
check(priv.get("NSPrivacyCollectedDataTypes") == [], "NSPrivacyCollectedDataTypes must be empty")
apis = priv.get("NSPrivacyAccessedAPITypes", [])
check(len(apis) >= 3, "Expected >=3 NSPrivacyAccessedAPITypes entries")

# 3. StoreKitConfig.storekit vs StoreKitManager.swift parity
sk = json.loads((root / "Sources/Resources/StoreKitConfig.storekit").read_text(encoding="utf-8"))
check(sk.get("version", {}).get("major") == 3, "StoreKit version.major must be 3")
sk_ids = {p["productID"] for p in sk.get("products", [])}
for g in sk.get("subscriptionGroups", []):
    sk_ids.update(s["productID"] for s in g.get("subscriptions", []))
swift_sk = (root / "Sources/CoreMonetization/StoreKitManager.swift").read_text(encoding="utf-8")
swift_ids = set(re.findall(r'case\s+\w+\s*=\s*"(com\.mivaultnotes\.[^"]+)"', swift_sk))
check(sk_ids == swift_ids, f"Product ID mismatch: {sorted(sk_ids)} != {sorted(swift_ids)}")

# 4. Localization catalog
loc = json.loads((root / "Sources/Resources/Localizable.xcstrings").read_text(encoding="utf-8"))
required_langs = {"en", "es", "ar", "hi", "fr", "de"}
for k, entry in loc.get("strings", {}).items():
    langs = set(entry.get("localizations", {}).keys())
    check(required_langs.issubset(langs), f"String key {k} missing langs: {required_langs - langs}")

# 5. Entitlements, CI YAML, project.yml YAML, AppStoreSubmission docs
for rel in (
    "Sources/Resources/MiVaultNotes.entitlements",
    "Sources/Resources/Widgets.entitlements",
    "AppStoreSubmission/COMPLIANCE_CHECKLIST.md",
    "AppStoreSubmission/PRIVACY_POLICY.md",
    "AppStoreSubmission/EXPORT_COMPLIANCE.md",
    "AppStoreSubmission/STORE_METADATA.md",
):
    check((root / rel).is_file(), f"Missing {rel}")

wf_text = (root / ".github/workflows/ios-ci.yml").read_text(encoding="utf-8")
proj_text = (root / "project.yml").read_text(encoding="utf-8")
if yaml is not None:
    wf = yaml.safe_load(wf_text)
    check("jobs" in wf and "ios-build-and-test" in wf["jobs"], "ios-ci.yml missing jobs.ios-build-and-test")
    proj = yaml.safe_load(proj_text)
    check("MiVaultNotes" in proj.get("targets", {}), "project.yml missing MiVaultNotes target")
else:
    check("ios-build-and-test:" in wf_text, "ios-ci.yml missing ios-build-and-test")
    check("MiVaultNotes:" in proj_text, "project.yml missing MiVaultNotes target")

# 6. Swift balanced delimiters sanity check
for p in sorted((root / "Sources").rglob("*.swift")) + sorted((root / "Tests").rglob("*.swift")):
    txt = p.read_text(encoding="utf-8")
    check(txt.count("{") == txt.count("}"), f"Unbalanced braces in {p}")
    check(txt.count("(") == txt.count(")"), f"Unbalanced parens in {p}")

if errors:
    print("COMPLIANCE FAIL:")
    for e in errors:
        print(f"  - {e}")
    sys.exit(1)

print(f"COMPLIANCE PASSED (products={sorted(sk_ids)}, langs={sorted(required_langs)})")
PY
