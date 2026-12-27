#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
REQUIRE_ALL=0

for arg in "$@"; do
    case "$arg" in
        --require-all)
            REQUIRE_ALL=1
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            exit 2
            ;;
    esac
done

resolve_python() {
    if [ -x /usr/bin/python3 ] && /usr/bin/python3 -c 'import yaml' >/dev/null 2>&1; then
        echo "/usr/bin/python3"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        echo "python3"
        return 0
    fi
    echo "ERROR: python3 is required" >&2
    return 1
}

PYTHON_BIN="$(resolve_python)"

# Run external CLI linters if available
if command -v yamllint >/dev/null 2>&1; then
    yamllint -d "{extends: default, rules: {line-length: {max: 160}, document-start: disable}}" \
        "${REPO_ROOT}/project.yml" "${REPO_ROOT}/.swiftlint.yml"
fi

if command -v xmllint >/dev/null 2>&1; then
    xmllint --noout \
        "${REPO_ROOT}/Sources/Resources/Info.plist" \
        "${REPO_ROOT}/Sources/Resources/PrivacyInfo.xcprivacy" \
        "${REPO_ROOT}/AuPiDoX.xcodeproj/xcshareddata/xcschemes/AuPiDoX.xcscheme" \
        "${REPO_ROOT}/AuPiDoX.xcodeproj/xcshareddata/xcschemes/AuPiDoXWidgets.xcscheme"
fi

if command -v plutil >/dev/null 2>&1; then
    plutil -lint \
        "${REPO_ROOT}/AuPiDoX.xcodeproj/project.pbxproj" \
        "${REPO_ROOT}/Sources/Resources/Info.plist" \
        "${REPO_ROOT}/Sources/Resources/PrivacyInfo.xcprivacy"
elif command -v plistutil >/dev/null 2>&1; then
    plistutil -i "${REPO_ROOT}/Sources/Resources/Info.plist" -o /dev/null
    plistutil -i "${REPO_ROOT}/Sources/Resources/PrivacyInfo.xcprivacy" -o /dev/null
fi

"$PYTHON_BIN" - "$REPO_ROOT" "$REQUIRE_ALL" <<'PYEOF'
import json
import os
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
import yaml

repo_root = sys.argv[1]
require_all = sys.argv[2] == "1"
errors = []

EXPECTED_TARGETS = {
    "CoreSecurity",
    "CoreAI",
    "CoreMonetization",
    "DesignSystem",
    "CoreStorage",
    "CoreSearch",
    "FeatureHome",
    "FeatureEditor",
    "FeatureTasks",
    "FeatureVault",
    "FeatureSettings",
    "FeatureOnboarding",
    "AuPiDoXWidgets",
    "AuPiDoX",
    "CoreSecurityTests",
    "CoreStorageTests",
    "CoreSearchTests",
    "CoreAITests",
    "CoreMonetizationTests",
    "AuPiDoXUITests",
}

TEST_TARGETS = {
    "CoreSecurityTests",
    "CoreStorageTests",
    "CoreSearchTests",
    "CoreAITests",
    "CoreMonetizationTests",
    "AuPiDoXUITests",
}


class OpenStepParser:
    def __init__(self, text: str):
        self.text = text
        self.n = len(text)
        self.pos = 0

    def skip_ws_and_comments(self):
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch.isspace():
                self.pos += 1
            elif self.text.startswith("//", self.pos):
                nl = self.text.find("\n", self.pos)
                self.pos = self.n if nl == -1 else nl + 1
            elif self.text.startswith("/*", self.pos):
                end = self.text.find("*/", self.pos + 2)
                if end == -1:
                    raise ValueError("Unterminated block comment in pbxproj")
                self.pos = end + 2
            else:
                break

    def parse(self):
        self.skip_ws_and_comments()
        val = self.parse_value()
        self.skip_ws_and_comments()
        if self.pos != self.n:
            raise ValueError(f"Trailing content at pos {self.pos}")
        return val

    def parse_value(self):
        self.skip_ws_and_comments()
        if self.pos >= self.n:
            raise ValueError("Unexpected EOF")
        ch = self.text[self.pos]
        if ch == "{":
            return self.parse_dict()
        if ch == "(":
            return self.parse_array()
        if ch == '"':
            return self.parse_quoted()
        return self.parse_bare()

    def parse_dict(self):
        self.pos += 1
        result = {}
        while True:
            self.skip_ws_and_comments()
            if self.pos >= self.n:
                raise ValueError("Unterminated dict")
            if self.text[self.pos] == "}":
                self.pos += 1
                return result
            key = self.parse_string_or_bare()
            self.skip_ws_and_comments()
            if self.pos >= self.n or self.text[self.pos] != "=":
                raise ValueError(f"Expected '=' after key {key} at {self.pos}")
            self.pos += 1
            val = self.parse_value()
            self.skip_ws_and_comments()
            if self.pos >= self.n or self.text[self.pos] != ";":
                raise ValueError(f"Expected ';' after value for {key} at {self.pos}")
            self.pos += 1
            result[key] = val

    def parse_array(self):
        self.pos += 1
        result = []
        while True:
            self.skip_ws_and_comments()
            if self.pos >= self.n:
                raise ValueError("Unterminated array")
            if self.text[self.pos] == ")":
                self.pos += 1
                return result
            val = self.parse_value()
            result.append(val)
            self.skip_ws_and_comments()
            if self.pos < self.n and self.text[self.pos] == ",":
                self.pos += 1
            elif self.pos < self.n and self.text[self.pos] == ")":
                continue
            else:
                raise ValueError(f"Expected ',' or ')' in array at {self.pos}")

    def parse_string_or_bare(self):
        self.skip_ws_and_comments()
        if self.pos < self.n and self.text[self.pos] == '"':
            return self.parse_quoted()
        return self.parse_bare()

    def parse_quoted(self):
        self.pos += 1
        chars = []
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch == "\\":
                self.pos += 1
                if self.pos >= self.n:
                    raise ValueError("Unterminated escape in string")
                esc = self.text[self.pos]
                mapping = {"n": "\n", "r": "\r", "t": "\t", '"': '"', "\\": "\\"}
                chars.append(mapping.get(esc, esc))
                self.pos += 1
            elif ch == '"':
                self.pos += 1
                return "".join(chars)
            else:
                chars.append(ch)
                self.pos += 1
        raise ValueError("Unterminated quoted string")

    def parse_bare(self):
        start = self.pos
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch.isspace() or ch in "{}()=;," or self.text.startswith("//", self.pos) or self.text.startswith("/*", self.pos):
                break
            self.pos += 1
        if self.pos == start:
            raise ValueError(f"Unexpected char '{self.text[self.pos]}' at {self.pos}")
        return self.text[start:self.pos]


# 1. project.yml & .swiftlint.yml
yml_path = os.path.join(repo_root, "project.yml")
with open(yml_path, "r", encoding="utf-8") as f:
    proj = yaml.safe_load(f)

base_settings = proj.get("settings", {}).get("base", {})
if str(base_settings.get("SWIFT_VERSION")) != "6.0":
    errors.append("project.yml: SWIFT_VERSION must be 6.0")
if base_settings.get("SWIFT_STRICT_CONCURRENCY") != "complete":
    errors.append("project.yml: SWIFT_STRICT_CONCURRENCY must be complete")
if str(base_settings.get("IPHONEOS_DEPLOYMENT_TARGET")) != "17.0":
    errors.append("project.yml: IPHONEOS_DEPLOYMENT_TARGET must be 17.0")

yml_targets = set(proj.get("targets", {}).keys())
if yml_targets != EXPECTED_TARGETS:
    errors.append(f"project.yml targets mismatch: missing={EXPECTED_TARGETS - yml_targets}, extra={yml_targets - EXPECTED_TARGETS}")

lint_path = os.path.join(repo_root, ".swiftlint.yml")
with open(lint_path, "r", encoding="utf-8") as f:
    lint_cfg = yaml.safe_load(f)
if not lint_cfg.get("custom_rules"):
    errors.append(".swiftlint.yml must define custom_rules")

# 2. project.pbxproj OpenStep parse + referential integrity
pbx_path = os.path.join(repo_root, "AuPiDoX.xcodeproj", "project.pbxproj")
pbx_raw = open(pbx_path, "r", encoding="utf-8").read()
if not pbx_raw.startswith("// !$*UTF8*$!"):
    errors.append("project.pbxproj must start with // !$*UTF8*$!")

target_id_by_name = {}
try:
    pbx = OpenStepParser(pbx_raw).parse()
    if str(pbx.get("archiveVersion")) != "1":
        errors.append("project.pbxproj archiveVersion must be 1")
    if str(pbx.get("objectVersion")) != "56":
        errors.append("project.pbxproj objectVersion must be 56")
    objects = pbx.get("objects", {})
    root_id = pbx.get("rootObject")
    if root_id not in objects or objects[root_id].get("isa") != "PBXProject":
        errors.append("project.pbxproj rootObject must reference a PBXProject")

    hex24 = re.compile(r"^[0-9A-F]{24}$")
    for obj_id, obj in objects.items():
        if not hex24.match(obj_id):
            errors.append(f"project.pbxproj invalid 24-hex object ID: {obj_id}")
        if not isinstance(obj, dict) or "isa" not in obj:
            errors.append(f"project.pbxproj object {obj_id} missing isa")
            continue
        isa = obj["isa"]
        if isa == "PBXBuildFile":
            if obj.get("fileRef") not in objects:
                errors.append(f"PBXBuildFile {obj_id} broken fileRef {obj.get('fileRef')}")
        elif isa == "PBXTargetDependency":
            if obj.get("target") not in objects or obj.get("targetProxy") not in objects:
                errors.append(f"PBXTargetDependency {obj_id} broken target/targetProxy")
        elif isa == "PBXContainerItemProxy":
            if obj.get("remoteGlobalIDString") not in objects:
                errors.append(f"PBXContainerItemProxy {obj_id} broken remoteGlobalIDString")
        elif isa == "PBXNativeTarget":
            name = obj.get("name")
            target_id_by_name[name] = obj_id
            if obj.get("buildConfigurationList") not in objects:
                errors.append(f"PBXNativeTarget {name} broken buildConfigurationList")
            for pid in obj.get("buildPhases", []):
                if pid not in objects:
                    errors.append(f"PBXNativeTarget {name} broken buildPhase {pid}")
            for did in obj.get("dependencies", []):
                if did not in objects:
                    errors.append(f"PBXNativeTarget {name} broken dependency {did}")

    pbx_target_names = set(target_id_by_name.keys())
    if pbx_target_names != EXPECTED_TARGETS:
        errors.append(f"project.pbxproj targets mismatch: missing={EXPECTED_TARGETS - pbx_target_names}, extra={pbx_target_names - EXPECTED_TARGETS}")

    root_proj = objects.get(root_id, {})
    attrs = root_proj.get("attributes", {}).get("TargetAttributes", {})
    ui_id = target_id_by_name.get("AuPiDoXUITests")
    app_id = target_id_by_name.get("AuPiDoX")
    if not ui_id or not app_id or attrs.get(ui_id, {}).get("TestTargetID") != app_id:
        errors.append("project.pbxproj TargetAttributes for AuPiDoXUITests must set TestTargetID = AuPiDoX")
except Exception as exc:
    errors.append(f"project.pbxproj validation failed: {exc}")

# 3. Shared schemes
scheme_dir = os.path.join(repo_root, "AuPiDoX.xcodeproj", "xcshareddata", "xcschemes")
for sname, required_tests in [("AuPiDoX.xcscheme", TEST_TARGETS), ("AuPiDoXWidgets.xcscheme", set())]:
    spath = os.path.join(scheme_dir, sname)
    if not os.path.isfile(spath):
        errors.append(f"Missing scheme {spath}")
        continue
    tree = ET.parse(spath)
    root = tree.getroot()
    if root.tag != "Scheme":
        errors.append(f"{sname}: root element must be <Scheme>")
    for br in root.findall(".//BuildableReference"):
        bid = br.attrib.get("BlueprintIdentifier", "")
        bname = br.attrib.get("BlueprintName", "")
        if bname in target_id_by_name and bid != target_id_by_name[bname]:
            errors.append(f"{sname}: BlueprintIdentifier {bid} for {bname} != {target_id_by_name[bname]}")
    if required_tests:
        found_tests = set()
        for tr in root.findall(".//TestableReference/BuildableReference"):
            found_tests.add(tr.attrib.get("BlueprintName", ""))
        if found_tests != required_tests:
            errors.append(f"{sname}: TestableReference mismatch: missing={required_tests - found_tests}")

# 4. Info.plist (mandatory in M1)
info_path = os.path.join(repo_root, "Sources", "Resources", "Info.plist")
with open(info_path, "rb") as f:
    info = plistlib.load(f)

usage_keys = [
    "NSFaceIDUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSSpeechRecognitionUsageDescription",
    "NSCameraUsageDescription",
    "NSPhotoLibraryUsageDescription",
]
for k in usage_keys:
    val = info.get(k)
    if not isinstance(val, str) or len(val.strip()) < 10 or "TODO" in val or "FIXME" in val:
        errors.append(f"Info.plist: missing or invalid usage string for {k}")
if info.get("ITSAppUsesNonExemptEncryption") is not False:
    errors.append("Info.plist: ITSAppUsesNonExemptEncryption must be boolean false")

# 5. PrivacyInfo.xcprivacy (mandatory in M1)
priv_path = os.path.join(repo_root, "Sources", "Resources", "PrivacyInfo.xcprivacy")
with open(priv_path, "rb") as f:
    priv = plistlib.load(f)

if priv.get("NSPrivacyTracking") is not False:
    errors.append("PrivacyInfo.xcprivacy: NSPrivacyTracking must be false")
if priv.get("NSPrivacyTrackingDomains") != []:
    errors.append("PrivacyInfo.xcprivacy: NSPrivacyTrackingDomains must be []")
if priv.get("NSPrivacyCollectedDataTypes") != []:
    errors.append("PrivacyInfo.xcprivacy: NSPrivacyCollectedDataTypes must be []")

expected_api_reasons = {
    "NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1"},
    "NSPrivacyAccessedAPICategoryFileTimestamp": {"C617.1", "DDA9.1", "3B52.1"},
    "NSPrivacyAccessedAPICategoryDiskSpace": {"E174.1", "85F4.1"},
}
found_api_reasons = {}
for item in priv.get("NSPrivacyAccessedAPITypes", []):
    cat = item.get("NSPrivacyAccessedAPIType")
    reasons = set(item.get("NSPrivacyAccessedAPITypeReasons", []))
    found_api_reasons[cat] = reasons
for cat, expected_set in expected_api_reasons.items():
    if found_api_reasons.get(cat) != expected_set:
        errors.append(f"PrivacyInfo.xcprivacy: {cat} reasons mismatch: got {found_api_reasons.get(cat)}, expected {sorted(expected_set)}")

# 6. Conditional M2-M6 compliance checks (strict when --require-all)
optional_deliverables = [
    ("Sources/Resources/StoreKitConfig.storekit", "json"),
    ("Sources/Resources/Localizable.xcstrings", "json"),
    ("Sources/Resources/AuPiDoX.entitlements", "plist"),
    ("Sources/Resources/Widgets.entitlements", "plist"),
    ("AppStoreSubmission/COMPLIANCE_CHECKLIST.md", "file"),
    ("AppStoreSubmission/PRIVACY_POLICY.md", "file"),
    ("AppStoreSubmission/EXPORT_COMPLIANCE.md", "file"),
    ("AppStoreSubmission/STORE_METADATA.md", "file"),
    (".github/workflows/ios-ci.yml", "yaml"),
]
for rel_path, kind in optional_deliverables:
    full_path = os.path.join(repo_root, rel_path)
    if not os.path.isfile(full_path):
        if require_all:
            errors.append(f"Missing required M2-M6 deliverable: {rel_path}")
        continue
    try:
        if kind == "json":
            with open(full_path, "r", encoding="utf-8") as f:
                json.load(f)
        elif kind == "plist":
            with open(full_path, "rb") as f:
                plistlib.load(f)
        elif kind == "yaml":
            with open(full_path, "r", encoding="utf-8") as f:
                yaml.safe_load(f)
    except Exception as exc:
        errors.append(f"Invalid {kind} in {rel_path}: {exc}")

if errors:
    print("COMPLIANCE VALIDATION FAILED:")
    for err in errors:
        print(f"  - {err}")
    sys.exit(1)

mode = "FULL (--require-all)" if require_all else "BASELINE (M1 + conditional M2-M6)"
print(f"COMPLIANCE VALIDATION PASSED [{mode}]")
PYEOF
