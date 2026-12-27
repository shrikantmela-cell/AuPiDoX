#!/usr/bin/python3
"""Self-tests and positive/negative mutant tests for the AuPiDoX E2E Suite."""

from __future__ import annotations

import json
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

SUITE_DIR = Path(__file__).resolve().parent.parent
if str(SUITE_DIR) not in sys.path:
    sys.path.insert(0, str(SUITE_DIR))

from validators import (  # noqa: E402
    SQLITE_CRYPTO_PROBE_IDS,
    STATIC_PROBE_IDS,
    SWIFT_PROBE_IDS,
    UI_CONTRACT_PROBE_IDS,
    validate_all_specs,
)
from validators.spec_schema import SpecValidationError  # noqa: E402
from validators.sqlite_crypto_probes import (  # noqa: E402
    build_vaultbackup_blob,
    run_nist_aes256_gcm_self_test,
    run_rfc5869_hkdf_self_test,
    run_sqlite_crypto_probe,
    verify_markdown_zip_file,
    verify_sqlite_db_isolation,
    verify_vaultbackup_blob,
)
from validators.static_compliance_probes import (  # noqa: E402
    check_app_store_docs,
    check_ci_workflow,
    check_info_plist,
    check_localization_catalog,
    check_monetization_compliance,
    check_package_swift,
    check_privacy_manifest,
    check_project_yml,
    check_source_isolation,
    check_storekit_config,
    check_swiftlint,
    check_ui_contract,
    strip_swift_comments,
)
from validators.swift_bridge import SwiftHarnessSession, parse_xctest_output  # noqa: E402


def _write_valid_repo_fixture(root: Path) -> None:
    """Populate an isolated temporary directory with a compliant synthetic AuPiDoX layout."""
    res = root / "Sources/Resources"
    res.mkdir(parents=True, exist_ok=True)

    # 1. PrivacyInfo.xcprivacy
    privacy = {
        "NSPrivacyTracking": False,
        "NSPrivacyTrackingDomains": [],
        "NSPrivacyCollectedDataTypes": [],
        "NSPrivacyAccessedAPITypes": [
            {
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
                "NSPrivacyAccessedAPITypeReasons": ["CA92.1", "1C8F.1"],
            },
            {
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
                "NSPrivacyAccessedAPITypeReasons": ["C617.1", "DDA9.1"],
            },
            {
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryDiskSpace",
                "NSPrivacyAccessedAPITypeReasons": ["E174.1"],
            },
        ],
    }
    with (res / "PrivacyInfo.xcprivacy").open("wb") as fh:
        plistlib.dump(privacy, fh)

    # 2. Info.plist
    info = {
        "ITSAppUsesNonExemptEncryption": False,
        "NSFaceIDUsageDescription": "AuPiDoX uses Face ID to unlock your encrypted Secret Vault.",
        "NSMicrophoneUsageDescription": "AuPiDoX uses the microphone to transcribe voice notes locally.",
        "NSSpeechRecognitionUsageDescription": "AuPiDoX uses on-device speech recognition for voice notes.",
        "NSCameraUsageDescription": "AuPiDoX uses the camera to scan paper documents locally.",
        "NSPhotoLibraryUsageDescription": "AuPiDoX accesses photos only when you choose an attachment.",
    }
    with (res / "Info.plist").open("wb") as fh:
        plistlib.dump(info, fh)

    # 3. StoreKitConfig.storekit
    storekit = {
        "identifier": "A1B2C3D4-1111-2222-3333-444455556666",
        "nonRenewingSubscriptions": [],
        "products": [
            {
                "displayPrice": "29.99",
                "familyShareable": False,
                "internalID": "1003",
                "localizations": [
                    {
                        "description": "One-time Lifetime unlock for Pro Sync, Themes, and AI Pack.",
                        "displayName": "AuPiDoX Pro Lifetime",
                        "locale": "en_US",
                    }
                ],
                "productID": "com.aupidox.pro.lifetime",
                "referenceName": "Pro Lifetime",
                "type": "NonConsumable",
            }
        ],
        "settings": {},
        "subscriptionGroups": [
            {
                "id": "21480001",
                "localizations": [],
                "name": "AuPiDoX Pro",
                "subscriptions": [
                    {
                        "adHocOffers": [],
                        "codeOffers": [],
                        "displayPrice": "2.99",
                        "familyShareable": False,
                        "groupNumber": 1,
                        "internalID": "1001",
                        "introductoryOffer": None,
                        "localizations": [
                            {
                                "description": "Monthly Pro subscription with E2EE Sync and Time-Machine.",
                                "displayName": "Pro Monthly",
                                "locale": "en_US",
                            }
                        ],
                        "productID": "com.aupidox.pro.monthly",
                        "recurringSubscriptionPeriod": "P1M",
                        "referenceName": "Pro Monthly",
                        "subscriptionGroupID": "21480001",
                        "type": "RecurringSubscription",
                    },
                    {
                        "adHocOffers": [],
                        "codeOffers": [],
                        "displayPrice": "19.99",
                        "familyShareable": False,
                        "groupNumber": 1,
                        "internalID": "1002",
                        "introductoryOffer": None,
                        "localizations": [
                            {
                                "description": "Annual Pro subscription with E2EE Sync and Time-Machine.",
                                "displayName": "Pro Annual",
                                "locale": "en_US",
                            }
                        ],
                        "productID": "com.aupidox.pro.annual",
                        "recurringSubscriptionPeriod": "P1Y",
                        "referenceName": "Pro Annual",
                        "subscriptionGroupID": "21480001",
                        "type": "RecurringSubscription",
                    },
                ],
            }
        ],
        "version": {"major": 2, "minor": 0},
    }
    (res / "StoreKitConfig.storekit").write_text(json.dumps(storekit, indent=2), encoding="utf-8")

    # 4. Localizable.xcstrings
    xcstrings = {
        "sourceLanguage": "en",
        "version": "1.0",
        "strings": {
            f"key_{i}": {
                "localizations": {
                    lang: {"stringUnit": {"state": "translated", "value": f"Label {i} {lang}"}}
                    for lang in ("en", "es", "ar", "hi", "fr", "de")
                }
            }
            for i in range(1, 7)
        },
    }
    (res / "Localizable.xcstrings").write_text(json.dumps(xcstrings, indent=2), encoding="utf-8")

    # 5. Package.swift
    (root / "Package.swift").write_text(
        """// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AuPiDoX",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CoreSecurity", targets: ["CoreSecurity"]),
        .library(name: "CoreStorage", targets: ["CoreStorage"]),
        .library(name: "CoreSearch", targets: ["CoreSearch"]),
        .library(name: "CoreAI", targets: ["CoreAI"]),
        .library(name: "CoreMonetization", targets: ["CoreMonetization"]),
    ],
    targets: [
        .target(name: "CoreSecurity"),
        .target(name: "CoreStorage", dependencies: ["CoreSecurity"]),
        .target(name: "CoreSearch", dependencies: ["CoreStorage", "CoreSecurity", "CoreAI"]),
        .target(name: "CoreAI"),
        .target(name: "CoreMonetization"),
    ]
)
""",
        encoding="utf-8",
    )

    # 6. project.yml
    (root / "project.yml").write_text(
        """name: AuPiDoX
targets:
  CoreSecurity:
    type: framework
    platform: iOS
  CoreAI:
    type: framework
    platform: iOS
  CoreMonetization:
    type: framework
    platform: iOS
  CoreStorage:
    type: framework
    platform: iOS
    dependencies:
      - target: CoreSecurity
  CoreSearch:
    type: framework
    platform: iOS
    dependencies:
      - target: CoreStorage
      - target: CoreSecurity
      - target: CoreAI
  AuPiDoXWidgets:
    type: app-extension
    platform: iOS
    dependencies:
      - sdk: WidgetKit.framework
  AuPiDoX:
    type: application
    platform: iOS
    dependencies:
      - target: CoreSecurity
      - target: CoreStorage
      - target: CoreSearch
      - target: CoreAI
      - target: CoreMonetization
      - target: AuPiDoXWidgets
  AuPiDoXUITests:
    type: bundle.ui-testing
    platform: iOS
    dependencies:
      - target: AuPiDoX
""",
        encoding="utf-8",
    )

    # 7. CI workflow & swiftlint
    wf_dir = root / ".github/workflows"
    wf_dir.mkdir(parents=True, exist_ok=True)
    (wf_dir / "ios-ci.yml").write_text(
        """name: iOS CI
on: [push]
jobs:
  build_and_test:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4
      - run: swiftlint lint
      - run: bash scripts/validate_compliance.sh
      - run: xcodebuild build test -scheme AuPiDoX
""",
        encoding="utf-8",
    )
    (root / ".swiftlint.yml").write_text("included:\n  - Sources\n  - Tests\n", encoding="utf-8")

    # 8. AppStoreSubmission docs
    sub = root / "AppStoreSubmission"
    sub.mkdir(parents=True, exist_ok=True)
    (sub / "COMPLIANCE_CHECKLIST.md").write_text(
        "# App Store Compliance Checklist\n" + ("Guidelines 2.1, 2.3, 3.1.1, 3.1.2, 4.0, 5.1.1, 5.1.1(v), 5.1.2 verified. " * 6),
        encoding="utf-8",
    )
    (sub / "PRIVACY_POLICY.md").write_text(
        "# Privacy Policy & Trust Charter\n" + ("100% local storage, Secret Vault AES-256-GCM encryption, zero tracking, zero ads. " * 6),
        encoding="utf-8",
    )
    (sub / "EXPORT_COMPLIANCE.md").write_text(
        "# Export Compliance\n" + ("ITSAppUsesNonExemptEncryption = false; uses Apple CryptoKit AES-256-GCM and HKDF-SHA256 only. " * 6),
        encoding="utf-8",
    )
    (sub / "STORE_METADATA.md").write_text(
        "# Store Metadata\nSubtitle: Private AI Notes & Vault\nKeywords: notes,vault,encrypted,tasks,ocr,ai\nAge Rating: 4+\n"
        + ("Free Forever Core with optional Pro subscription. Review Notes: Pull down for Secret Vault, Duress PIN supported. " * 4),
        encoding="utf-8",
    )

    # 9. Clean Sources (real non-comment code & SQL/SwiftUI literals) & UITests
    sources_layout = [
        (
            "CoreSecurity",
            "VaultCrypto.swift",
            """import Foundation
public struct VaultCrypto {
    public func seal(_ data: Data) -> Data { let _ = "AES.GCM"; return data }
    public func open(_ data: Data) -> Data { let _ = "AES.GCM"; return data }
    public func deriveKey(_ ikm: Data) -> Data { let _ = "HKDF"; return ikm }
}
public final class ClipboardGuard {
    public var changeCount: Int = 0
}
""",
        ),
        (
            "CoreStorage",
            "MainStore.swift",
            """import Foundation
import CoreSecurity
public final class MainDatabaseStore {
    public static let protection = FileProtectionType.complete
    public func setup() -> [String] {
        return [
            "PRAGMA secure_delete = ON;",
            "CREATE VIRTUAL TABLE notes_fts USING fts5(title, body);"
        ]
    }
}
public final class VaultDatabaseStore {
    public func createSchema() -> String {
        return "CREATE TABLE vault_notes (id TEXT PRIMARY KEY, blob BLOB);"
    }
    public func exportVaultBackup() -> String { return "MVBK0001.vaultbackup seal" }
    public func exportMarkdownZip() -> [String] { return ["metadata.json", "note.md"] }
}
""",
        ),
        (
            "CoreSearch",
            "MainSearchService.swift",
            """import Foundation
import CoreStorage
public final class MainSearchService {
    public func search(query: String) -> [String] { return [] }
}
""",
        ),
        (
            "CoreSearch",
            "EphemeralVaultSearchService.swift",
            """import Foundation
import CoreSecurity
public final class EphemeralVaultSearchService {
    public func search(query: String, grant: VaultAccessGrant) -> [String] { return [] }
}
""",
        ),
        (
            "CoreAI",
            "SensitivityGuard.swift",
            """import Foundation
public struct SensitivityCheckedPayload: Sendable {
    public let text: String
}
""",
        ),
        (
            "CoreMonetization",
            "StoreKitManager.swift",
            """import Foundation
public final class StoreKitManager {
    public func format(price: String) -> String { let displayPrice = price; return displayPrice }
    public func restorePurchases() async {}
}
""",
        ),
        (
            "Widgets",
            "QuickNoteWidget.swift",
            """import WidgetKit
struct QuickNoteWidget {
    let snapshotName = "widget_snapshot.json"
    let kind = "AppIntentTimelineProvider"
}
""",
        ),
        (
            "App",
            "AuPiDoXApp.swift",
            """import SwiftUI
enum AppScenePhase { case active, inactive, background }
struct AuPiDoXApp {
    var scenePhase: AppScenePhase = .active
    func bodyOverlay() -> String {
        switch scenePhase {
        case .inactive: return "PrivacyOverlayView().blur(radius: 16)"
        case .background: return "PrivacyOverlayView().overlay()"
        case .active: return "active"
        }
    }
}
""",
        ),
        (
            "Features/Home",
            "HomeView.swift",
            """import SwiftUI
struct HomeView {
    let title = "Home"
    let tabs = ["Notes", "Tasks", "Search", "Settings", "Pinned", "Personal", "Work"]
    let accessibilityLabel = "Home Workspace"
}
""",
        ),
        (
            "Features/Editor",
            "EditorView.swift",
            """import SwiftUI
struct EditorView {
    let features = ["Editor", "FocusState", "Checklist", "Bold", "Italic", "Highlight", "Cream", "Mint", "Sky", "OLED", "InNoteFind", "WikiLink", "SelfDestruct"]
    let accessibilityLabel = "Note Editor"
}
""",
        ),
        (
            "Features/Tasks",
            "TasksView.swift",
            """import SwiftUI
struct TasksView {
    let layoutDirection = "leftToRight"
    let accessibilityLabel = "Tasks"
}
""",
        ),
        (
            "Features/Onboarding",
            "OnboardingView.swift",
            """import SwiftUI
struct OnboardingView {
    let label = "Onboarding"
    let accessibilityLabel = "Privacy Onboarding"
}
""",
        ),
        (
            "Features/Vault",
            "VaultView.swift",
            """import SwiftUI
struct VaultView {
    let label = "Secret Vault"
    let accessibilityLabel = "Vault"
}
""",
        ),
        (
            "Features/Settings",
            "SettingsView.swift",
            """import SwiftUI
struct SettingsView {
    let sections = ["Security", "Trust", "Privacy", "AutoLock", "Duress", "Restore", "Terms", "BYOK", "Consent"]
    let accessibilityLabel = "Settings"
}
""",
        ),
        (
            "Features/Settings",
            "PaywallView.swift",
            """import SwiftUI
struct PaywallProduct { let displayPrice: String }
struct PaywallView {
    let products = [PaywallProduct(displayPrice: "2.99")]
    func render() -> [String] {
        let prices = products.map { $0.displayPrice }
        return prices + ["Restore Purchases", "Terms", "Privacy"]
    }
    let accessibilityLabel = "Upgrade to Pro Paywall"
}
""",
        ),
    ]
    for mod, fname, code in sources_layout:
        p = root / "Sources" / mod / fname
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(code, encoding="utf-8")

    ui_test = root / "Tests/UITests/JourneyUITests.swift"
    ui_test.parent.mkdir(parents=True, exist_ok=True)
    ui_test.write_text(
        """import XCTest
final class JourneyUITests: XCTestCase {
    func testLaunchHomeVaultPaywallAccessibility() {
        let app = XCUIApplication()
        _ = (app, "Home", "Vault", "Paywall", "Accessibility")
    }
}
""",
        encoding="utf-8",
    )


class TestE2ESuiteSelf(unittest.TestCase):
    def test_live_specs_schema_and_coverage(self):
        summary = validate_all_specs(
            SUITE_DIR / "specs",
            known_probes_by_kind={
                "static_compliance": STATIC_PROBE_IDS,
                "ui_xcuitest_contract": UI_CONTRACT_PROBE_IDS,
                "sqlite_crypto": SQLITE_CRYPTO_PROBE_IDS,
                "swift_behavioral": SWIFT_PROBE_IDS,
            },
        )
        self.assertTrue(summary["valid"])
        self.assertEqual(summary["tier_counts"], {1: 200, 2: 200, 3: 40, 4: 20})
        self.assertEqual(summary["t1_features_covered"], 40)
        self.assertEqual(summary["t2_features_covered"], 40)
        self.assertEqual(len(summary["edge_cases_covered"]), 16)

    def test_spec_schema_rejects_mutant_specs(self):
        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)
            for fname in ("tier1_features.json", "tier2_boundaries.json", "tier3_pairwise.json", "tier4_scenarios.json"):
                (tdir / fname).write_text((SUITE_DIR / "specs" / fname).read_text(encoding="utf-8"), encoding="utf-8")

            # Mutant: inject trivial assertion 'assert true'
            t3 = json.loads((tdir / "tier3_pairwise.json").read_text(encoding="utf-8"))
            t3[0]["then_assertions"] = ["assert true"]
            (tdir / "tier3_pairwise.json").write_text(json.dumps(t3), encoding="utf-8")
            with self.assertRaises(SpecValidationError):
                validate_all_specs(tdir)

    def test_valid_repo_fixture_passes_all_static_probes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            for fn in (
                check_privacy_manifest,
                check_info_plist,
                check_storekit_config,
                check_localization_catalog,
                check_package_swift,
                check_project_yml,
                check_ci_workflow,
                check_swiftlint,
                check_app_store_docs,
                check_source_isolation,
                check_monetization_compliance,
            ):
                res = fn(root)
                self.assertEqual(res.status, "PASS", f"{fn.__name__} failed: {res.details}")

            ui_cases = [
                ("ui_home_workspace_contract", {"required_ui_tokens": ["Home", "Notes"]}),
                ("ui_editor_knowledge_contract", {"required_ui_tokens": ["Editor", "WikiLink"]}),
                ("ui_tasks_onboarding_settings_contract", {"required_ui_tokens": ["Tasks", "Onboarding", "Settings"]}),
                ("ui_vault_privacy_blur_contract", {"required_ui_tokens": ["scenePhase", "inactive", "Privacy"], "required_uitest_tokens": ["Vault"]}),
                ("ui_widgets_accessibility_paywall_contract", {"required_ui_tokens": ["Restore", "displayPrice", "Terms", "Privacy"], "required_uitest_tokens": ["Paywall", "Accessibility"]}),
            ]
            for pid, params in ui_cases:
                ui_res = check_ui_contract(root, pid, params)
                self.assertEqual(ui_res.status, "PASS", f"{pid} failed: {ui_res.details}")

            for pid in sorted(SQLITE_CRYPTO_PROBE_IDS):
                sc_res = run_sqlite_crypto_probe({"probe_id": pid, "probe_kind": "sqlite_crypto"}, root)
                self.assertEqual(sc_res.status, "PASS", f"{pid} failed: {sc_res.details}")

    def test_mutant_privacy_manifest_failures(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            p = root / "Sources/Resources/PrivacyInfo.xcprivacy"
            with p.open("rb") as fh:
                data = plistlib.load(fh)
            data["NSPrivacyTracking"] = True
            with p.open("wb") as fh:
                plistlib.dump(data, fh)
            self.assertEqual(check_privacy_manifest(root).status, "FAIL")

            # Extra invalid key in TN3183 dict
            data["NSPrivacyTracking"] = False
            data["NSPrivacyAccessedAPITypes"][0]["UnexpectedKey"] = "bad"
            with p.open("wb") as fh:
                plistlib.dump(data, fh)
            self.assertEqual(check_privacy_manifest(root).status, "FAIL")

            # Unapproved root-level key
            _write_valid_repo_fixture(root)
            with p.open("rb") as fh:
                clean_data = plistlib.load(fh)
            clean_data["UnapprovedTopLevelKey"] = "oops"
            with p.open("wb") as fh:
                plistlib.dump(clean_data, fh)
            self.assertEqual(check_privacy_manifest(root).status, "FAIL")

    def test_mutant_info_plist_missing_faceid_and_export_compliance(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            p = root / "Sources/Resources/Info.plist"
            with p.open("rb") as fh:
                data = plistlib.load(fh)
            del data["NSFaceIDUsageDescription"]
            with p.open("wb") as fh:
                plistlib.dump(data, fh)
            self.assertEqual(check_info_plist(root).status, "FAIL")

            _write_valid_repo_fixture(root)
            with p.open("rb") as fh:
                data = plistlib.load(fh)
            data["ITSAppUsesNonExemptEncryption"] = True
            with p.open("wb") as fh:
                plistlib.dump(data, fh)
            self.assertEqual(check_info_plist(root).status, "FAIL")

    def test_mutant_storekit_missing_lifetime_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            sk = root / "Sources/Resources/StoreKitConfig.storekit"
            data = json.loads(sk.read_text(encoding="utf-8"))
            data["products"] = []
            sk.write_text(json.dumps(data), encoding="utf-8")
            self.assertEqual(check_storekit_config(root).status, "FAIL")

    def test_mutant_localization_missing_arabic_or_tbd_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            loc = root / "Sources/Resources/Localizable.xcstrings"
            data = json.loads(loc.read_text(encoding="utf-8"))
            data["strings"]["key_1"]["localizations"]["ar"]["stringUnit"]["value"] = "TBD"
            loc.write_text(json.dumps(data), encoding="utf-8")
            self.assertEqual(check_localization_catalog(root).status, "FAIL")

    def test_mutant_dag_widget_linking_corestorage_and_coreai_importing_coresecurity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            proj = root / "project.yml"
            proj.write_text(
                proj.read_text(encoding="utf-8").replace(
                    "- sdk: WidgetKit.framework",
                    "- target: CoreStorage",
                ),
                encoding="utf-8",
            )
            self.assertEqual(check_project_yml(root).status, "FAIL")

            _write_valid_repo_fixture(root)
            (root / "Sources/CoreAI/Leak.swift").write_text("import CoreSecurity\n", encoding="utf-8")
            self.assertEqual(check_source_isolation(root, {"scope": "core_ai"}).status, "FAIL")

            _write_valid_repo_fixture(root)
            (root / "Sources/CoreSearch/MainSearchLeak.swift").write_text(
                "let x = VaultStore()\n", encoding="utf-8"
            )
            self.assertEqual(check_source_isolation(root, {"scope": "main_search"}).status, "FAIL")

    def test_mutant_coresearch_placeholder_and_non_mainsearch_leak(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)

            # Placeholder-only CoreSearch -> NOT_IMPLEMENTED (never fake PASS)
            (root / "Sources/CoreSearch/MainSearchService.swift").unlink()
            (root / "Sources/CoreSearch/EphemeralVaultSearchService.swift").unlink()
            (root / "Sources/CoreSearch/CoreSearchPlaceholder.swift").write_text(
                "import CoreSecurity\npublic enum CoreSearchModule: Sendable { public static let version = \"0.1.0\" }\n",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "main_search"}).status, "NOT_IMPLEMENTED")

            # Non-MainSearch filename leak (VaultStore) -> FAIL
            _write_valid_repo_fixture(root)
            (root / "Sources/CoreSearch/QueryHelper.swift").write_text(
                "let x = VaultStore()\n", encoding="utf-8"
            )
            self.assertEqual(check_source_isolation(root, {"scope": "main_search"}).status, "FAIL")

            # Non-EphemeralVaultSearch file referencing VaultAccessGrant -> FAIL
            _write_valid_repo_fixture(root)
            (root / "Sources/CoreSearch/QueryHelper.swift").write_text(
                "func f(g: VaultAccessGrant) {}\n", encoding="utf-8"
            )
            self.assertEqual(check_source_isolation(root, {"scope": "main_search"}).status, "FAIL")

            # EphemeralVaultSearchService referencing VaultDatabase -> FAIL
            _write_valid_repo_fixture(root)
            (root / "Sources/CoreSearch/EphemeralVaultSearchService.swift").write_text(
                "import CoreSecurity\npublic final class EphemeralVaultSearchService { let d = VaultDatabase() }\n",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "main_search"}).status, "FAIL")

    def test_mutant_swift_comments_cannot_satisfy_probes_and_strings_preserved(self):
        # Unit check on strip_swift_comments directly
        sample_swift = (
            'let url = "https://example.com" // line comment displayPrice\n'
            'let blockStr = "/* literal */" /* outer /* nested displayPrice */ still */\n'
            'let x = 1\n'
        )
        stripped = strip_swift_comments(sample_swift)
        self.assertIn("https://example.com", stripped)
        self.assertIn("/* literal */", stripped)
        self.assertNotIn("displayPrice", stripped)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)

            # Comments inside PaywallView/StoreKitManager cannot satisfy displayPrice/restore/Terms/Privacy
            (root / "Sources/CoreMonetization/StoreKitManager.swift").write_text(
                "// displayPrice restorePurchases AppStore.sync\npublic final class StoreKitManager {}\n",
                encoding="utf-8",
            )
            (root / "Sources/Features/Settings/PaywallView.swift").write_text(
                "/* /* displayPrice */ restorePurchases Terms Privacy */\nstruct PaywallView {}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "FAIL")

            # Comments in MainStore cannot satisfy secure_delete / FileProtectionType.complete
            _write_valid_repo_fixture(root)
            (root / "Sources/CoreStorage/MainStore.swift").write_text(
                "// FileProtectionType.complete PRAGMA secure_delete = ON\npublic final class MainDatabaseStore {}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "storage_security"}).status, "FAIL")

            # Comments in HomeView cannot satisfy accessibilityLabel
            _write_valid_repo_fixture(root)
            (root / "Sources/Features/Home/HomeView.swift").write_text(
                "struct HomeView { let t = \"Home Notes\" } // accessibilityLabel\n",
                encoding="utf-8",
            )
            self.assertEqual(
                check_ui_contract(root, "ui_home_workspace_contract", {"required_ui_tokens": ["Home", "Notes"]}).status,
                "FAIL",
            )

    def test_mutant_paywall_hardcoded_currency_and_missing_compliance_elements(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            paywall_path = root / "Sources/Features/Settings/PaywallView.swift"

            # Hardcoded $9.99 even with displayPrice/Restore/Terms/Privacy present -> FAIL
            paywall_path.write_text(
                """import SwiftUI
struct PaywallView {
    let price = "$9.99 / month"
    let dyn = product.displayPrice
    let controls = ["Restore Purchases", "Terms", "Privacy"]
    let accessibilityLabel = "Paywall"
}
""",
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "FAIL")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "FAIL",
            )

            # Hardcoded prefix & suffix EUR/GBP/USD -> FAIL; clean closure $0.displayPrice -> PASS
            for bad_lit in (
                '"€9.99"',
                '"£4.99"',
                '"USD 9.99"',
                '"9.99 USD"',
                '"9.99€"',
                '"19,99 EUR"',
                '"1,999.99 USD"',
                '"4.99 GBP"',
                '"1200 JPY"',
                '"9.99$"',
            ):
                paywall_path.write_text(
                    f"""import SwiftUI
struct PaywallView {{
    let p = {bad_lit}
    let dyn = products.map {{ $0.displayPrice }}
    let controls = ["Restore Purchases", "Terms", "Privacy"]
    let accessibilityLabel = "Paywall"
}}
""",
                    encoding="utf-8",
                )
                self.assertEqual(
                    check_monetization_compliance(root).status,
                    "FAIL",
                    f"Hardcoded currency {bad_lit} bypassed check_monetization_compliance",
                )
                self.assertEqual(
                    check_ui_contract(
                        root,
                        "ui_widgets_accessibility_paywall_contract",
                        {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                    ).status,
                    "FAIL",
                    f"Hardcoded currency {bad_lit} bypassed ui_widgets_accessibility_paywall_contract",
                )

            # Valid dynamic Swift closure $0.displayPrice + interpolation without hardcoded prices -> PASS
            paywall_path.write_text(
                """import SwiftUI
struct PaywallView {
    let dyn = products.map { "Pro: \\($0.displayPrice)" }
    let controls = ["Restore Purchases", "Terms", "Privacy"]
    let accessibilityLabel = "Paywall"
}
""",
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "PASS")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "PASS",
            )

            # Missing displayPrice/Restore/Terms/Privacy in PaywallView while present in StoreKitManager & SettingsView -> FAIL
            paywall_path.write_text(
                'import SwiftUI\nstruct PaywallView { let title = "Upgrade"; let accessibilityLabel = "Paywall" }\n',
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "FAIL")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "FAIL",
            )

            # Missing PaywallView.swift altogether -> non-PASS
            paywall_path.unlink()
            self.assertNotEqual(check_monetization_compliance(root).status, "PASS")
            self.assertNotEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "PASS",
            )

    def test_mutant_app_switcher_inactive_blur_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            app_path = root / "Sources/App/AuPiDoXApp.swift"
            vault_path = root / "Sources/Features/Vault/VaultView.swift"

            # VaultView has "inactive", AuPiDoXApp only checks .background -> FAIL
            vault_path.write_text(
                'import SwiftUI\nstruct VaultView { let hint = "inactive"; let accessibilityLabel = "Vault" }\n',
                encoding="utf-8",
            )
            app_path.write_text(
                """import SwiftUI
struct AuPiDoXApp {
    var scenePhase: String = "active"
    func check() -> String {
        if scenePhase == ".background" { return "PrivacyOverlayView().blur(radius: 12)" }
        return "active"
    }
}
""",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "privacy_blur"}).status, "FAIL")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_vault_privacy_blur_contract",
                    {"required_ui_tokens": ["scenePhase", "inactive", "Privacy"], "required_uitest_tokens": ["Vault"]},
                ).status,
                "FAIL",
            )

            # Comment-only // .inactive -> FAIL
            app_path.write_text(
                """import SwiftUI
struct AuPiDoXApp {
    var scenePhase: String = "active"
    // .inactive
    func check() -> String {
        if scenePhase == ".background" { return "PrivacyOverlayView().blur(radius: 12)" }
        return "active"
    }
}
""",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "privacy_blur"}).status, "FAIL")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_vault_privacy_blur_contract",
                    {"required_ui_tokens": ["scenePhase", "inactive", "Privacy"], "required_uitest_tokens": ["Vault"]},
                ).status,
                "FAIL",
            )

    def test_mutant_sqlite_crypto_comment_only_stub_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Sources/CoreSecurity").mkdir(parents=True)
            (root / "Sources/CoreStorage").mkdir(parents=True)
            (root / "Sources/CoreSearch").mkdir(parents=True)

            (root / "Sources/CoreSecurity/Stub.swift").write_text(
                "// AES.GCM HKDF\npublic struct Stub {}\n", encoding="utf-8"
            )
            (root / "Sources/CoreStorage/Stub.swift").write_text(
                "// PRAGMA secure_delete = ON; CREATE VIRTUAL TABLE fts5 vault_notes vaultbackup zip metadata.json\npublic struct Stub {}\n",
                encoding="utf-8",
            )
            (root / "Sources/CoreSearch/Stub.swift").write_text(
                "// fts5\npublic struct Stub {}\n", encoding="utf-8"
            )
            for pid in SQLITE_CRYPTO_PROBE_IDS:
                res = run_sqlite_crypto_probe({"probe_id": pid, "probe_kind": "sqlite_crypto"}, root)
                self.assertEqual(res.status, "FAIL", f"Comment-only stub falsely passed {pid}: {res}")

        # Official M1 *Placeholder.swift -> NOT_IMPLEMENTED for M2 probes, while real CoreSecurity -> PASS
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Sources/CoreSecurity").mkdir(parents=True)
            (root / "Sources/CoreStorage").mkdir(parents=True)
            (root / "Sources/CoreSearch").mkdir(parents=True)
            (root / "Sources/CoreSecurity/VaultCrypto.swift").write_text(
                """public struct VaultCrypto {
    public func seal(_ d: String) -> String { let _ = "AES.GCM"; return d }
    public func open(_ d: String) -> String { let _ = "AES.GCM"; return d }
    public func deriveKey(_ d: String) -> String { let _ = "HKDF"; return d }
}
""",
                encoding="utf-8",
            )
            (root / "Sources/CoreStorage/CoreStoragePlaceholder.swift").write_text(
                'import CoreSecurity\npublic enum CoreStorageModule: Sendable { public static let version = "0.1.0" }\n',
                encoding="utf-8",
            )
            (root / "Sources/CoreSearch/CoreSearchPlaceholder.swift").write_text(
                'import CoreStorage\npublic enum CoreSearchModule: Sendable { public static let version = "0.1.0" }\n',
                encoding="utf-8",
            )
            self.assertEqual(
                run_sqlite_crypto_probe({"probe_id": "aes256_gcm_nist_and_tamper", "probe_kind": "sqlite_crypto"}, root).status,
                "PASS",
            )
            self.assertEqual(
                run_sqlite_crypto_probe({"probe_id": "hkdf_sha256_per_note_isolation", "probe_kind": "sqlite_crypto"}, root).status,
                "PASS",
            )
            self.assertEqual(
                run_sqlite_crypto_probe({"probe_id": "sqlite_fts5_dual_boundary", "probe_kind": "sqlite_crypto"}, root).status,
                "NOT_IMPLEMENTED",
            )
            self.assertEqual(
                run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root).status,
                "NOT_IMPLEMENTED",
            )

    def test_mutant_sqlite_wal_and_shm_secret_leak_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "main_notes.sqlite"
            conn = sqlite3.connect(str(db))
            conn.execute("PRAGMA journal_mode = WAL;")
            conn.execute("PRAGMA secure_delete = ON;")
            conn.execute("CREATE TABLE notes(id TEXT, body TEXT);")
            conn.execute("INSERT INTO notes VALUES ('1', 'WAL_CANARY_SECRET_7788');")
            conn.commit()
            conn.execute("DELETE FROM notes WHERE id = '1';")
            conn.commit()
            # Keep conn open / uncheckpointed or verify -wal holds the secret
            wal_path = Path(f"{db}-wal")
            if not wal_path.is_file() or b"WAL_CANARY_SECRET_7788" not in wal_path.read_bytes():
                conn.close()
                wal_path.write_bytes(b"WAL_CANARY_SECRET_7788")
            else:
                conn.close()

            # Ensure -wal still has token if close() checkpointed on this SQLite build
            if not wal_path.is_file() or b"WAL_CANARY_SECRET_7788" not in wal_path.read_bytes():
                wal_path.write_bytes(b"header\x00WAL_CANARY_SECRET_7788\x00")

            ok, msg = verify_sqlite_db_isolation(db, ["WAL_CANARY_SECRET_7788"])
            self.assertFalse(ok)
            self.assertIn("wal", msg.lower())
            self.assertIn("leaked", msg.lower())

            # Clear -wal and test -shm leak
            wal_path.unlink(missing_ok=True)
            shm_path = Path(f"{db}-shm")
            shm_path.write_bytes(b"\x00SHM_CANARY_SECRET_5544\x00")
            ok_shm, msg_shm = verify_sqlite_db_isolation(db, ["SHM_CANARY_SECRET_5544"])
            self.assertFalse(ok_shm)
            self.assertIn("shm", msg_shm.lower())
            self.assertIn("leaked", msg_shm.lower())

            shm_path.unlink(missing_ok=True)
            c2 = sqlite3.connect(str(db))
            c2.execute("PRAGMA wal_checkpoint(TRUNCATE);")
            c2.close()
            ok_clean, _ = verify_sqlite_db_isolation(db, ["WAL_CANARY_SECRET_7788", "SHM_CANARY_SECRET_5544"])
            self.assertTrue(ok_clean)

    def test_mutant_markdown_zip_corrupt_metadata_and_tasks_json_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            zpath = Path(tmp) / "export.zip"

            # 1. Corrupt metadata.json
            with zipfile.ZipFile(zpath, "w") as zf:
                zf.writestr("notes/one.md", "---\ntitle: One\n---\nHello\n")
                zf.writestr("metadata.json", "{CORRUPT_NOT_JSON")
            ok, msg = verify_markdown_zip_file(zpath, ["VAULT_SECRET"])
            self.assertFalse(ok)
            self.assertIn("corrupt json", msg.lower())

            # 2. Non-object metadata.json root ([])
            with zipfile.ZipFile(zpath, "w") as zf:
                zf.writestr("notes/one.md", "---\ntitle: One\n---\nHello\n")
                zf.writestr("metadata.json", "[]")
            ok2, _ = verify_markdown_zip_file(zpath, ["VAULT_SECRET"])
            self.assertFalse(ok2)

            # 3. Valid metadata.json + corrupt tasks.json
            with zipfile.ZipFile(zpath, "w") as zf:
                zf.writestr("notes/one.md", "---\ntitle: One\n---\nHello\n")
                zf.writestr("metadata.json", "{}")
                zf.writestr("tasks.json", "{bad")
            ok3, msg3 = verify_markdown_zip_file(zpath, ["VAULT_SECRET"])
            self.assertFalse(ok3)
            self.assertIn("corrupt json", msg3.lower())

    def test_sqlite_fts5_and_vault_leak_mutant(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "main_notes.sqlite"
            conn = sqlite3.connect(str(db))
            conn.execute("PRAGMA secure_delete = ON;")
            conn.execute("CREATE VIRTUAL TABLE notes_fts USING fts5(title, body);")
            conn.execute("INSERT INTO notes_fts VALUES ('Public', 'Normal groceries');")
            conn.commit()
            conn.close()

            ok, _ = verify_sqlite_db_isolation(db, ["VAULT_CANARY_999"])
            self.assertTrue(ok)

            # Mutant: Vault keyword leaked into FTS5
            conn = sqlite3.connect(str(db))
            conn.execute("INSERT INTO notes_fts VALUES ('Leaked', 'Secret VAULT_CANARY_999');")
            conn.commit()
            conn.close()
            ok, msg = verify_sqlite_db_isolation(db, ["VAULT_CANARY_999"])
            self.assertFalse(ok)
            self.assertIn("leaked", msg.lower())

    def test_openssl_aes_gcm_hkdf_and_tampered_vaultbackup_mutant(self):
        run_nist_aes256_gcm_self_test()
        run_rfc5869_hkdf_self_test()

        blob = build_vaultbackup_blob({"vault_notes": [{"id": "v1", "body": "TopSecret"}]}, "StrongPass!2026")
        opened = verify_vaultbackup_blob(blob, "StrongPass!2026")
        self.assertEqual(opened["vault_notes"][0]["body"], "TopSecret")

        # Mutant 1: 1-byte tampered .vaultbackup
        tampered = blob[:-18] + bytes([blob[-18] ^ 0x01]) + blob[-17:]
        with self.assertRaises(ValueError):
            verify_vaultbackup_blob(tampered, "StrongPass!2026")

        # Mutant 2: wrong passphrase
        with self.assertRaises(ValueError):
            verify_vaultbackup_blob(blob, "WrongPass")

    def test_markdown_zip_export_and_vault_leak_mutant(self):
        with tempfile.TemporaryDirectory() as tmp:
            zpath = Path(tmp) / "export.zip"
            with zipfile.ZipFile(zpath, "w") as zf:
                zf.writestr("notes/one.md", "---\ntitle: One\n---\nHello world\n")
                zf.writestr("metadata.json", "{}")
            ok, _ = verify_markdown_zip_file(zpath, ["VAULT_SECRET_ZIP"])
            self.assertTrue(ok)

            # Mutant: leak Vault secret into .zip
            with zipfile.ZipFile(zpath, "w") as zf:
                zf.writestr("notes/one.md", "---\ntitle: Leak\n---\nVAULT_SECRET_ZIP\n")
                zf.writestr("metadata.json", "{}")
            ok, msg = verify_markdown_zip_file(zpath, ["VAULT_SECRET_ZIP"])
            self.assertFalse(ok)
            self.assertIn("leaked", msg.lower())

    def test_sqlite_crypto_probe_does_not_fake_pass_on_empty_repo(self):
        with tempfile.TemporaryDirectory() as tmp:
            res = run_sqlite_crypto_probe(
                {"probe_id": "aes256_gcm_nist_and_tamper", "probe_kind": "sqlite_crypto"},
                Path(tmp),
            )
            self.assertEqual(res.status, "NOT_IMPLEMENTED")

    def test_swift_bridge_not_implemented_and_xctest_parser(self):
        with tempfile.TemporaryDirectory() as tmp:
            sess = SwiftHarnessSession(target_dir=Path(tmp), harness_dir=SUITE_DIR / "SwiftE2EHarness")
            res = sess.evaluate_probe("swift_dual_boundary_search")
            self.assertEqual(res.status, "NOT_IMPLEMENTED")

        sample = (
            "Test Case 'DualBoundarySearchTests.testMainSearchExcludesVaultNotes' passed (0.002 seconds).\n"
            "Test Case '-[SwiftE2EHarnessTests.VaultSecurityTests testClipboardGuardChangeCountAndExpiration]' failed (0.011 seconds).\n"
        )
        parsed = parse_xctest_output(sample)
        self.assertEqual(parsed["DualBoundarySearchTests.testMainSearchExcludesVaultNotes"], "PASS")
        self.assertEqual(parsed["VaultSecurityTests.testClipboardGuardChangeCountAndExpiration"], "FAIL")

    def test_mutant_swift_bridge_target_isolation_stages_temp_harness(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_target = Path(tmp) / "CustomTarget"
            _write_valid_repo_fixture(tmp_target)
            captured: list[dict[str, object]] = []

            def fake_run(cmd, cwd, env, capture_output, text, timeout):
                cwd_path = Path(cwd)
                pkg_txt = (cwd_path / "Package.swift").read_text(encoding="utf-8")
                params_file = Path(env["MIVAULT_E2E_PARAMS_FILE"])
                params_obj = json.loads(params_file.read_text(encoding="utf-8"))
                captured.append(
                    {
                        "cwd": cwd_path,
                        "parent": cwd_path.parent,
                        "pkg_txt": pkg_txt,
                        "params_obj": params_obj,
                    }
                )
                return subprocess.CompletedProcess(cmd, 0, stdout="Executed 1 test, with 0 failures\n", stderr="")

            with mock.patch("validators.swift_bridge.subprocess.run", side_effect=fake_run):
                sess = SwiftHarnessSession(
                    target_dir=tmp_target,
                    harness_dir=SUITE_DIR / "SwiftE2EHarness",
                    active_cases=[{"id": "T1-F19-01", "probe_params": {"query": "Alpha"}}],
                )
                sess.ensure_executed()

            self.assertEqual(len(captured), 2)
            for call in captured:
                cwd_path = call["cwd"]
                parent_path = call["parent"]
                pkg_txt = call["pkg_txt"]
                self.assertNotEqual(cwd_path.resolve(), (SUITE_DIR / "SwiftE2EHarness").resolve())
                self.assertNotEqual(cwd_path.resolve(), (SUITE_DIR / "SwiftE2EHarness/SecurityHarness").resolve())
                self.assertIn(str(tmp_target.resolve()), pkg_txt)
                self.assertNotIn('path: "../.."', pkg_txt)
                self.assertNotIn('path: "../../.."', pkg_txt)
                self.assertEqual(call["params_obj"], {"T1-F19-01": {"query": "Alpha"}})
                self.assertFalse(parent_path.exists(), f"Temp staging dir leaked: {parent_path}")

    def test_mutant_swift_bridge_crash_nonzero_returncode_never_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_target = Path(tmp) / "CrashTarget"
            _write_valid_repo_fixture(tmp_target)

            # 1. SIGSEGV rc=139 after partial pass -> ALL probes refuse PASS
            def fake_sigsegv(cmd, cwd, env, capture_output, text, timeout):
                out = (
                    "Test Case 'DualBoundarySearchTests.testMainSearchExcludesVaultNotes' passed (0.001 seconds).\n"
                    "Test Case 'VaultSecurityTests.testAES256GCMRoundTripAndTamperRejection' passed (0.001 seconds).\n"
                )
                return subprocess.CompletedProcess(cmd, 139, stdout=out, stderr="Segmentation fault")

            with mock.patch("validators.swift_bridge.subprocess.run", side_effect=fake_sigsegv):
                sess = SwiftHarnessSession(target_dir=tmp_target, harness_dir=SUITE_DIR / "SwiftE2EHarness")
                self.assertEqual(sess.evaluate_probe("swift_dual_boundary_search").status, "FAIL")
                self.assertEqual(sess.evaluate_probe("swift_note_mover_purge").status, "FAIL")

            # 2. rc=1 without valid XCTest summary -> crash/incomplete guard refuses PASS for passing test too
            def fake_incomplete_rc1(cmd, cwd, env, capture_output, text, timeout):
                out = (
                    "Test Case 'DualBoundarySearchTests.testMainSearchExcludesVaultNotes' passed (0.001 seconds).\n"
                    "Test Case 'DualBoundarySearchTests.testNoteMoverAtomicallyPurgesMainStoreAndFTS5' failed (0.001 seconds).\n"
                )
                return subprocess.CompletedProcess(cmd, 1, stdout=out, stderr="")

            with mock.patch("validators.swift_bridge.subprocess.run", side_effect=fake_incomplete_rc1):
                sess2 = SwiftHarnessSession(target_dir=tmp_target, harness_dir=SUITE_DIR / "SwiftE2EHarness")
                self.assertEqual(sess2.evaluate_probe("swift_dual_boundary_search").status, "FAIL")
                self.assertEqual(sess2.evaluate_probe("swift_note_mover_purge").status, "FAIL")

            # 3. Clean XCTest completion rc=1 with explicit summary -> passing probe PASS, failing probe FAIL
            def fake_normal_rc1(cmd, cwd, env, capture_output, text, timeout):
                out = (
                    "Test Case 'DualBoundarySearchTests.testMainSearchExcludesVaultNotes' passed (0.001 seconds).\n"
                    "Test Case 'DualBoundarySearchTests.testNoteMoverAtomicallyPurgesMainStoreAndFTS5' failed (0.001 seconds).\n"
                    "Executed 2 tests, with 1 failure (0 unexpected) in 0.002 seconds\n"
                )
                return subprocess.CompletedProcess(cmd, 1, stdout=out, stderr="")

            with mock.patch("validators.swift_bridge.subprocess.run", side_effect=fake_normal_rc1):
                sess3 = SwiftHarnessSession(target_dir=tmp_target, harness_dir=SUITE_DIR / "SwiftE2EHarness")
                self.assertEqual(sess3.evaluate_probe("swift_dual_boundary_search").status, "PASS")
                self.assertEqual(sess3.evaluate_probe("swift_note_mover_purge").status, "FAIL")

    def test_swift_bridge_placeholder_modules_return_not_implemented_while_core_security_runs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "M1Repo"
            _write_valid_repo_fixture(root)
            for mod in ("CoreStorage", "CoreSearch", "CoreAI", "CoreMonetization"):
                mdir = root / "Sources" / mod
                for f in mdir.glob("*.swift"):
                    f.unlink()
                (mdir / f"{mod}Placeholder.swift").write_text(
                    f'public enum {mod}Module: Sendable {{ public static let version = "0.1.0" }}\n',
                    encoding="utf-8",
                )

            seen_cwds: list[Path] = []

            def fake_run(cmd, cwd, env, capture_output, text, timeout):
                seen_cwds.append(Path(cwd))
                out = (
                    "Test Case 'VaultSecurityTests.testAES256GCMRoundTripAndTamperRejection' passed (0.002 seconds).\n"
                    "Test Case 'VaultSecurityTests.testHKDFPerNoteKeyIsolation' passed (0.002 seconds).\n"
                    "Test Case 'VaultSecurityTests.testVaultSessionPINBiometricAndDuressDecoy' passed (0.002 seconds).\n"
                    "Executed 3 tests, with 0 failures (0 unexpected) in 0.006 seconds\n"
                )
                return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr="")

            with mock.patch("validators.swift_bridge.subprocess.run", side_effect=fake_run):
                sess = SwiftHarnessSession(target_dir=root, harness_dir=SUITE_DIR / "SwiftE2EHarness")
                sec_res = sess.evaluate_probe("swift_vault_crypto_and_hkdf")
                self.assertEqual(sec_res.status, "PASS", sec_res.details)
                self.assertEqual(sess.evaluate_probe("swift_dual_boundary_search").status, "NOT_IMPLEMENTED")
                self.assertEqual(
                    sess.evaluate_probe(
                        "swift_vault_session_and_duress",
                        case={"probe_id": "swift_vault_session_and_duress", "probe_params": {"duress_search_isolation": True}},
                    ).status,
                    "NOT_IMPLEMENTED",
                )
                self.assertEqual(
                    sess.evaluate_probe(
                        "swift_vault_session_and_duress",
                        case={"probe_id": "swift_vault_session_and_duress", "probe_params": {"pin_kind": "duress"}},
                    ).status,
                    "PASS",
                )

            # Only Stage 1 SecurityHarness should have run
            self.assertEqual(len(seen_cwds), 1)
            self.assertEqual(seen_cwds[0].name, "SecurityHarness")

    def test_mutant_widgets_placeholder_and_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)

            # Positive: valid QuickNoteWidget passes scope="widgets" and scope="all"
            self.assertEqual(check_source_isolation(root, {"scope": "widgets"}).status, "PASS")
            self.assertEqual(check_source_isolation(root, {"scope": "all"}).status, "PASS")

            # Negative / NOT_IMPLEMENTED: official WidgetsPlaceholder.swift only -> NOT_IMPLEMENTED (never PASS)
            widgets_dir = root / "Sources/Widgets"
            (widgets_dir / "QuickNoteWidget.swift").unlink()
            placeholder = widgets_dir / "WidgetsPlaceholder.swift"
            placeholder.write_text(
                'public enum WidgetsModule: Sendable {\n    public static let version = "0.1.0"\n}\n',
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "widgets"}).status, "NOT_IMPLEMENTED")
            self.assertEqual(check_source_isolation(root, {"scope": "all"}).status, "NOT_IMPLEMENTED")

            # Negative / FAIL: placeholder with forbidden CoreStorage import or VaultStore -> FAIL
            placeholder.write_text(
                "import CoreStorage\npublic enum WidgetsModule: Sendable {}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "widgets"}).status, "FAIL")

            placeholder.write_text(
                'public enum WidgetsModule: Sendable { static let x = "VaultAccessGrant" }\n',
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "widgets"}).status, "FAIL")

            # Negative / FAIL: non-placeholder Widgets struct lacking WidgetKit/AppIntent/widget_snapshot -> FAIL
            placeholder.unlink()
            (widgets_dir / "StubWidget.swift").write_text(
                "public struct StubWidget {\n    public func render() -> String { return \"hello\" }\n}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_source_isolation(root, {"scope": "widgets"}).status, "FAIL")

            # Negative / NOT_IMPLEMENTED: missing Sources/Widgets -> NOT_IMPLEMENTED
            (widgets_dir / "StubWidget.swift").unlink()
            self.assertEqual(check_source_isolation(root, {"scope": "widgets"}).status, "NOT_IMPLEMENTED")

    def test_mutant_vault_ddl_multi_table_and_plaintext_columns(self):
        def write_core_storage_ddl(root: Path, swift_body: str) -> None:
            (root / "Sources/CoreStorage").mkdir(parents=True, exist_ok=True)
            (root / "Sources/CoreStorage/MainStore.swift").write_text(swift_body, encoding="utf-8")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)

            # Positive: main_notes has title/body without trailing semicolon AND multiple clean vault_* BLOB tables
            # plus a Swift method save(title:body:) outside string literals -> PASS
            write_core_storage_ddl(
                root,
                """import Foundation
import CoreSecurity
public final class VaultDatabaseStore {
    public static let protection = FileProtectionType.complete
    let mainDDL = "CREATE TABLE main_notes (id TEXT PRIMARY KEY, title TEXT, body TEXT)"
    let vaultDDLs = [
        "CREATE TABLE vault_meta (id TEXT PRIMARY KEY, blob BLOB);",
        "CREATE TABLE IF NOT EXISTS vault_notes (id TEXT PRIMARY KEY, nonce BLOB NOT NULL, ciphertext BLOB NOT NULL, tag BLOB NOT NULL, updated_at REAL);"
    ]
    public func save(title: String, body: String) {}
}
""",
            )
            self.assertEqual(
                run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root).status,
                "PASS",
            )

            # Mutant 1: clean vault_meta followed by 2nd vault_notes exposing title TEXT, body TEXT -> FAIL
            write_core_storage_ddl(
                root,
                """import Foundation
public final class VaultDatabaseStore {
    let ddls = [
        "CREATE TABLE vault_meta (id TEXT PRIMARY KEY, blob BLOB);",
        "CREATE TABLE vault_notes (id TEXT PRIMARY KEY, title TEXT, body TEXT, blob BLOB);"
    ]
    public func open() {}
}
""",
            )
            res1 = run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root)
            self.assertEqual(res1.status, "FAIL", f"2nd plaintext vault_notes table bypassed: {res1}")

            # Mutant 2: clean vault_meta followed by 2nd vault_items lacking BLOB column -> FAIL
            write_core_storage_ddl(
                root,
                """import Foundation
public final class VaultDatabaseStore {
    let ddls = [
        "CREATE TABLE vault_meta (id TEXT PRIMARY KEY, blob BLOB);",
        "CREATE TABLE vault_items (id TEXT PRIMARY KEY, tag TEXT);"
    ]
    public func open() {}
}
""",
            )
            res2 = run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root)
            self.assertEqual(res2.status, "FAIL", f"2nd vault_items table lacking BLOB bypassed: {res2}")

            # Mutant 3: clean vault_meta followed by CREATE VIRTUAL TABLE vault_fts USING fts5(...) -> FAIL
            write_core_storage_ddl(
                root,
                """import Foundation
public final class VaultDatabaseStore {
    let ddls = [
        "CREATE TABLE vault_meta (id TEXT PRIMARY KEY, blob BLOB);",
        "CREATE VIRTUAL TABLE vault_fts USING fts5(title, body);"
    ]
    public func open() {}
}
""",
            )
            res3 = run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root)
            self.assertEqual(res3.status, "FAIL", f"vault_fts fts5 table bypassed: {res3}")

            # Mutant 4: plaintext column variants (ocr_text, content, snippet, note_title VARCHAR) -> FAIL
            for col_decl in ("ocr_text TEXT", "content TEXT", "snippet TEXT", "note_title VARCHAR"):
                write_core_storage_ddl(
                    root,
                    f"""import Foundation
public final class VaultDatabaseStore {{
    let ddl = "CREATE TABLE vault_notes (id TEXT PRIMARY KEY, {col_decl}, blob BLOB);"
    public func open() {{}}
}}
""",
                )
                res4 = run_sqlite_crypto_probe(
                    {"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root
                )
                self.assertEqual(res4.status, "FAIL", f"Plaintext column {col_decl!r} bypassed: {res4}")

    def test_mutant_r4_widget_placeholder_vs_paywall_only_and_isolation_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)

            # Finding 1: WidgetsPlaceholder.swift + SettingsView referencing Widget/AppIntent/TimelineProvider
            widgets_dir = root / "Sources/Widgets"
            (widgets_dir / "QuickNoteWidget.swift").unlink()
            (widgets_dir / "WidgetsPlaceholder.swift").write_text(
                'public enum WidgetsModule: Sendable { public static let version = "0.1.0" }\n',
                encoding="utf-8",
            )
            (root / "Sources/Features/Settings/SettingsView.swift").write_text(
                """import SwiftUI
struct SettingsView {
    let sections = ["Security", "Trust", "Privacy", "Widget", "AppIntent", "TimelineProvider", "Restore", "Terms"]
    let accessibilityLabel = "Settings"
}
""",
                encoding="utf-8",
            )
            # Widget contract cases MUST return NOT_IMPLEMENTED (never borrow tokens from SettingsView)
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["AppIntent", "Widget"], "required_uitest_tokens": ["Home"]},
                ).status,
                "NOT_IMPLEMENTED",
            )
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Widget", "TimelineProvider"], "required_uitest_tokens": ["Home"]},
                ).status,
                "NOT_IMPLEMENTED",
            )
            # Paywall-only case still PASSes independently of WidgetsPlaceholder
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "PASS",
            )

            # Non-placeholder widget missing AppIntent (while SettingsView has AppIntent) -> FAIL
            (widgets_dir / "WidgetsPlaceholder.swift").unlink()
            (widgets_dir / "StubWidget.swift").write_text(
                'import WidgetKit\nstruct MyWidget { let accessibilityLabel = "Widget" }\n',
                encoding="utf-8",
            )
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["AppIntent", "Widget"], "required_uitest_tokens": ["Home"]},
                ).status,
                "FAIL",
            )

            # Finding 2: Unrecognized scope in check_source_isolation -> FAIL (never silent PASS)
            _write_valid_repo_fixture(root)
            for bad_scope in ("widget", "features", "app", "onboarding", "settings", "vault", "home", "", None):
                res = check_source_isolation(root, {"scope": bad_scope})
                self.assertEqual(res.status, "FAIL", f"Unknown scope {bad_scope!r} did not FAIL: {res}")

    def test_mutant_r4_paywall_interpolated_leading_dot_and_sibling_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)
            paywall_path = root / "Sources/Features/Settings/PaywallView.swift"

            # Leading-dot cents and interpolated numeric prices -> FAIL
            for bad_lit in ('"$.99"', '"€ .99"', '".99 USD"', '".99€"', '"Price: $\\(9.99)"', '"\\(9.99) USD"', '"$\\(.99)"'):
                paywall_path.write_text(
                    f"""import SwiftUI
struct PaywallView {{
    let p = {bad_lit}
    let dyn = products.map {{ "\\($0.displayPrice)" }}
    let controls = ["Restore Purchases", "Terms", "Privacy"]
    let accessibilityLabel = "Paywall"
}}
""",
                    encoding="utf-8",
                )
                self.assertEqual(check_monetization_compliance(root).status, "FAIL", f"{bad_lit} bypassed monetization")
                self.assertEqual(
                    check_ui_contract(
                        root,
                        "ui_widgets_accessibility_paywall_contract",
                        {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                    ).status,
                    "FAIL",
                    f"{bad_lit} bypassed ui_contract",
                )

            # Clean PaywallView + sibling hardcoded price in App/PaywallSheet.swift or Settings/ProPricingCard.swift -> FAIL
            _write_valid_repo_fixture(root)
            (root / "Sources/App/PaywallSheet.swift").write_text(
                'import SwiftUI\nstruct PaywallSheet { let label = "$9.99 / month" }\n',
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "FAIL")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "FAIL",
            )

            _write_valid_repo_fixture(root)
            (root / "Sources/Features/Settings/ProPricingCard.swift").write_text(
                'import SwiftUI\nstruct ProPricingCard { let label = "9.99 USD" }\n',
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "FAIL")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "FAIL",
            )

            # Positive non-false-positive: valid interpolation + unrelated Editor sample note & ProfileView -> PASS
            (root / "Sources/App/PaywallSheet.swift").unlink()
            (root / "Sources/Features/Settings/ProPricingCard.swift").unlink()
            _write_valid_repo_fixture(root)
            paywall_path.write_text(
                """import SwiftUI
struct PaywallView {
    let dyn1 = products.map { "Pro: \\($0.displayPrice)" }
    let dyn2 = "\\(product.displayPrice) USD"
    let controls = ["Restore Purchases", "Terms", "Privacy"]
    let accessibilityLabel = "Paywall"
}
""",
                encoding="utf-8",
            )
            (root / "Sources/Features/Editor/SampleNote.swift").write_text(
                'struct SampleNote { let text = "Paid $5 for coffee" }\n',
                encoding="utf-8",
            )
            (root / "Sources/Features/Settings/ProfileView.swift").write_text(
                'struct ProfileView { let text = "Profile" }\n',
                encoding="utf-8",
            )
            self.assertEqual(check_monetization_compliance(root).status, "PASS")
            self.assertEqual(
                check_ui_contract(
                    root,
                    "ui_widgets_accessibility_paywall_contract",
                    {"required_ui_tokens": ["Restore", "displayPrice"], "required_uitest_tokens": ["Paywall"]},
                ).status,
                "PASS",
            )

    def test_mutant_r4_storekit_null_and_placeholders_and_resources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sk = root / "Sources/Resources/StoreKitConfig.storekit"

            # Finding 4a: null arrays must FAIL cleanly without crashing
            for null_key in ("products", "subscriptionGroups"):
                _write_valid_repo_fixture(root)
                data = json.loads(sk.read_text(encoding="utf-8"))
                data[null_key] = None
                sk.write_text(json.dumps(data), encoding="utf-8")
                self.assertEqual(check_storekit_config(root).status, "FAIL")

            # Finding 4b: StoreKit placeholders (TBD/TODO/FIXME/Lorem ipsum) -> FAIL
            _write_valid_repo_fixture(root)
            data = json.loads(sk.read_text(encoding="utf-8"))
            data["products"][0]["displayPrice"] = "TBD"
            data["products"][0]["localizations"][0]["displayName"] = "TODO Pro"
            sk.write_text(json.dumps(data), encoding="utf-8")
            self.assertEqual(check_storekit_config(root).status, "FAIL")

            # Positive: English word "todos" must NOT false-positive on "TODO"
            _write_valid_repo_fixture(root)
            data = json.loads(sk.read_text(encoding="utf-8"))
            data["products"][0]["localizations"][0]["description"] = "Sync your notes and todos safely."
            sk.write_text(json.dumps(data), encoding="utf-8")
            self.assertEqual(check_storekit_config(root).status, "PASS")

            # Finding 5a: Package.swift named url dependency -> FAIL
            _write_valid_repo_fixture(root)
            (root / "Package.swift").write_text(
                (root / "Package.swift").read_text(encoding="utf-8").replace(
                    "    targets: [",
                    '    dependencies: [\n        .package(name: "Analytics", url: "https://example.com/a.git", from: "1.0.0"),\n    ],\n    targets: [',
                ),
                encoding="utf-8",
            )
            self.assertEqual(check_package_swift(root).status, "FAIL")

            # Finding 5b: Localization FIXME / Lorem ipsum & untranslated keys -> FAIL
            _write_valid_repo_fixture(root)
            loc = root / "Sources/Resources/Localizable.xcstrings"
            ldata = json.loads(loc.read_text(encoding="utf-8"))
            ldata["strings"]["key_1"]["localizations"]["ar"]["stringUnit"]["value"] = "FIXME"
            loc.write_text(json.dumps(ldata), encoding="utf-8")
            self.assertEqual(check_localization_catalog(root).status, "FAIL")

            _write_valid_repo_fixture(root)
            ldata = json.loads(loc.read_text(encoding="utf-8"))
            for k in ("key_2", "key_3", "key_4", "key_5", "key_6"):
                ldata["strings"][k]["localizations"] = {}
            loc.write_text(json.dumps(ldata), encoding="utf-8")
            self.assertEqual(check_localization_catalog(root).status, "FAIL")

            # Finding 5c: PrivacyInfo empty category & non-string/empty reason -> FAIL
            _write_valid_repo_fixture(root)
            priv = root / "Sources/Resources/PrivacyInfo.xcprivacy"
            with priv.open("rb") as fh:
                pdata = plistlib.load(fh)
            pdata["NSPrivacyAccessedAPITypes"].append(
                {"NSPrivacyAccessedAPIType": "", "NSPrivacyAccessedAPITypeReasons": [123, ""]}
            )
            with priv.open("wb") as fh:
                plistlib.dump(pdata, fh)
            self.assertEqual(check_privacy_manifest(root).status, "FAIL")

    def test_mutant_r4_spec_schema_duplicate_ids_and_invalid_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)
            for fname in ("tier1_features.json", "tier2_boundaries.json", "tier3_pairwise.json", "tier4_scenarios.json"):
                (tdir / fname).write_text((SUITE_DIR / "specs" / fname).read_text(encoding="utf-8"), encoding="utf-8")

            # Finding 6: duplicate feature_ids inflating >=5 coverage -> SpecValidationError
            t1 = json.loads((tdir / "tier1_features.json").read_text(encoding="utf-8"))
            f1_cases = [c for c in t1 if "F1" in c["feature_ids"]]
            f1_cases[0]["feature_ids"] = ["F1", "F1", "F1", "F1", "F1"]
            for c in f1_cases[1:]:
                c["feature_ids"] = ["F2"]
            (tdir / "tier1_features.json").write_text(json.dumps(t1), encoding="utf-8")
            with self.assertRaises(SpecValidationError):
                validate_all_specs(tdir)

            # Reset and test duplicate edge_case_ids -> SpecValidationError
            for fname in ("tier1_features.json", "tier2_boundaries.json", "tier3_pairwise.json", "tier4_scenarios.json"):
                (tdir / fname).write_text((SUITE_DIR / "specs" / fname).read_text(encoding="utf-8"), encoding="utf-8")
            t2 = json.loads((tdir / "tier2_boundaries.json").read_text(encoding="utf-8"))
            t2[0]["edge_case_ids"] = ["E1", "E1"]
            (tdir / "tier2_boundaries.json").write_text(json.dumps(t2), encoding="utf-8")
            with self.assertRaises(SpecValidationError):
                validate_all_specs(tdir)

            # Finding 2: invalid source_isolation_audit scope in spec -> SpecValidationError
            (tdir / "tier2_boundaries.json").write_text(
                (SUITE_DIR / "specs" / "tier2_boundaries.json").read_text(encoding="utf-8"), encoding="utf-8"
            )
            t1 = json.loads((tdir / "tier1_features.json").read_text(encoding="utf-8"))
            for c in t1:
                if c["probe_id"] == "source_isolation_audit":
                    c["probe_params"]["scope"] = "widget"
                    break
            (tdir / "tier1_features.json").write_text(json.dumps(t1), encoding="utf-8")
            with self.assertRaises(SpecValidationError):
                validate_all_specs(tdir)

    def test_mutant_r4_vault_ddl_escaped_quotes_untyped_cols_concat_and_interp(self):
        def write_vault_swift(root: Path, swift_body: str) -> None:
            for f in (root / "Sources/CoreStorage").glob("*.swift"):
                f.unlink()
            (root / "Sources/CoreStorage/VaultStore.swift").write_text(swift_body, encoding="utf-8")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_valid_repo_fixture(root)

            # Positive: valid concatenated Vault DDL & encrypted_body BLOB -> PASS
            write_vault_swift(
                root,
                """import Foundation
public final class VaultStore {
    let ddl = "CREATE TABLE " + "vault_notes (id TEXT PRIMARY KEY, encrypted_body BLOB NOT NULL, nonce BLOB, tag BLOB);"
    public func open() {}
}
""",
            )
            self.assertEqual(
                run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root).status,
                "PASS",
            )

            # Negative mutants (Findings 7, 8, 9) -> all must FAIL
            bad_ddls = [
                # Finding 7: escaped identifier quotes + TEMP table
                'let ddls = ["CREATE TABLE vault_meta (id TEXT, blob BLOB);", "CREATE TABLE \\"vault_notes\\" (id TEXT, title TEXT, body TEXT, blob BLOB);"]',
                'let ddl = "CREATE VIRTUAL TABLE \\"vault_fts\\" USING fts5(title, body);"',
                'let ddl = "CREATE TEMP TABLE vault_notes (id TEXT, title TEXT, blob BLOB);"',
                # Finding 8: untyped compound plaintext columns & plain_text
                'let ddl = "CREATE TABLE vault_notes (id, note_title, note_body, blob BLOB);"',
                'let ddl = "CREATE TABLE vault_notes (id, plain_text TEXT, blob BLOB);"',
                'let ddl = "CREATE TABLE vault_notes (id, plain_text, blob BLOB);"',
                # Finding 9: concatenated & Swift-interpolated DDL
                'let ddl = "CREATE TABLE vault_notes (id TEXT, blob BLOB, " + "title TEXT, body TEXT);"',
                'let prefix = "vault"; let ddl = "CREATE TABLE \\(prefix)_notes (id TEXT, title TEXT, body TEXT, blob BLOB);"',
                'let col = "title"; let ddl = "CREATE TABLE vault_notes (id TEXT, \\(col) TEXT, blob BLOB);"',
                'let tbl = "vault_notes"; let ddl = "CREATE TABLE " + tbl + " (id TEXT, blob BLOB);"',
            ]
            for idx, snippet in enumerate(bad_ddls):
                write_vault_swift(
                    root,
                    f"""import Foundation
public final class VaultStore {{
    {snippet}
    public func open() {{}}
}}
""",
                )
                res = run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, root)
                self.assertEqual(res.status, "FAIL", f"Vault DDL mutant[{idx}] bypassed: {snippet} -> {res}")

            # Finding 8 live SQLite DB check: untyped note_title/note_body in vault.sqlite -> FAIL
            db_dir = Path(tmp) / "LiveDBOnly"
            db_dir.mkdir()
            vdb = db_dir / "vault_store.sqlite"
            conn = sqlite3.connect(str(vdb))
            conn.execute('CREATE TABLE "vault_notes" (id, note_title, note_body, blob BLOB);')
            conn.commit()
            conn.close()
            res_db = run_sqlite_crypto_probe({"probe_id": "sqlite_vault_blob_schema", "probe_kind": "sqlite_crypto"}, db_dir)
            self.assertEqual(res_db.status, "FAIL", f"Live vault DB untyped columns bypassed: {res_db}")


if __name__ == "__main__":
    unittest.main()
