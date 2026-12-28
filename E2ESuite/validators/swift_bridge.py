#!/usr/bin/python3
"""Bridge between Python E2E runner and SwiftE2EHarness / SecurityHarness XCTest suites."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from .sqlite_crypto_probes import _module_is_placeholder_only
from .static_compliance_probes import ProbeResult

SWIFT_PROBE_TO_XCTEST = {
    "swift_vault_crypto_and_hkdf": [
        "VaultSecurityTests.testAES256GCMRoundTripAndTamperRejection",
        "VaultSecurityTests.testHKDFPerNoteKeyIsolation",
    ],
    "swift_vault_session_and_duress": [
        "VaultSecurityTests.testVaultSessionPINBiometricAndDuressDecoy",
    ],
    "swift_vault_autolock_and_zeroizer": [
        "VaultSecurityTests.testVaultAutoLockAndMemoryZeroizer",
    ],
    "swift_clipboard_guard": [
        "VaultSecurityTests.testClipboardGuardChangeCountAndExpiration",
    ],
    "swift_dual_boundary_search": [
        "DualBoundarySearchTests.testMainSearchExcludesVaultNotes",
    ],
    "swift_note_mover_purge": [
        "DualBoundarySearchTests.testNoteMoverAtomicallyPurgesMainStoreAndFTS5",
    ],
    "swift_ephemeral_vault_search": [
        "DualBoundarySearchTests.testEphemeralVaultSearchRequiresGrantAndPurgesOnLock",
    ],
    "swift_in_note_finder": [
        "DualBoundarySearchTests.testInNoteFinderBoundariesAndWrapAround",
    ],
    "swift_autosave_and_atomic_write": [
        "StorageBackupLifecycleTests.testDebouncedAutoSaveAndAtomicFlush",
    ],
    "swift_version_time_machine_and_trash": [
        "StorageBackupLifecycleTests.testVersionTimeMachineAnd30DayTrash",
    ],
    "swift_self_destruct_ttl": [
        "StorageBackupLifecycleTests.testSelfDestructTTLExpiryShredsNote",
    ],
    "swift_backup_and_zip_export": [
        "StorageBackupLifecycleTests.testVaultBackupRoundTripTamperAndZipExclusion",
    ],
    "swift_wikilinks_isolation": [
        "DualBoundarySearchTests.testWikiLinksExcludeVaultTargets",
    ],
    "swift_ai_pill_preview_snapshot": [
        "AIAndMonetizationTests.testAIPillPreviewAndSnapshotBeforeApply",
    ],
    "swift_ai_sensitivity_guard_and_byok": [
        "AIAndMonetizationTests.testSensitivityCheckedPayloadBlocksVaultForBYOK",
    ],
    "swift_ocr_sensitive_doc_vault_save": [
        "AIAndMonetizationTests.testSensitiveDocOCRDirectVaultSave",
    ],
    "swift_voice_structured_and_digest": [
        "AIAndMonetizationTests.testVoiceStructuringAndDailyDigestExcludesVault",
    ],
    "swift_semantic_embedding_main_only": [
        "AIAndMonetizationTests.testSemanticEmbeddingMainSearchOnly",
    ],
    "swift_storekit_entitlement_and_free_core": [
        "AIAndMonetizationTests.testStoreKitProExpiryRetainsFreeCoreData",
    ],
    "swift_tasks_and_recurrence": [
        "StorageBackupLifecycleTests.testStandaloneTasksAndRecurrence",
    ],
}

SWIFT_PROBE_IDS = set(SWIFT_PROBE_TO_XCTEST.keys())

XCTEST_CLASS_MODULES: dict[str, set[str]] = {
    "VaultSecurityTests": {"CoreSecurity"},
    "StorageBackupLifecycleTests": {"CoreSecurity", "CoreStorage"},
    "DualBoundarySearchTests": {"CoreSecurity", "CoreStorage", "CoreSearch", "CoreAI"},
    "AIAndMonetizationTests": {"CoreSecurity", "CoreStorage", "CoreSearch", "CoreAI", "CoreMonetization"},
}

ALL_CORE_MODULES = ("CoreSecurity", "CoreStorage", "CoreSearch", "CoreAI", "CoreMonetization")
_XCTEST_NORMAL_FAIL_SUMMARY_RE = re.compile(r"Executed\s+\d+\s+tests?,\s+with\s+[1-9]\d*\s+failures?")
_PKG_DEP_RE = re.compile(r'\.package\(\s*name:\s*"AuPiDoX"\s*,\s*path:\s*"[^"]+"\s*\)')


def resolve_expected_tests(case: dict[str, Any]) -> list[str]:
    """Resolve XCTest Class.method list dynamically from (probe_id, probe_params)."""
    probe_id = case["probe_id"]
    base = list(SWIFT_PROBE_TO_XCTEST.get(probe_id, []))
    params = case.get("probe_params") or {}

    if probe_id == "swift_vault_session_and_duress":
        if (
            any(k in params for k in ("no_duress_oracle", "reject_same_duress_and_real_pin", "invalid_pin_attempts"))
            or params.get("scenario") == "duress_pin_end_to_end"
        ):
            base.append("VaultSecurityTests.testDuressPINAntiTipoffAndValidation")
        if (
            params.get("duress_search_isolation")
            or params.get("pair") == ["F22", "F20"]
            or params.get("scenario") == "duress_pin_end_to_end"
        ):
            base.append("DualBoundarySearchTests.testDuressDecoyVaultSearchIsolation")
    elif probe_id == "swift_vault_autolock_and_zeroizer":
        if any(k in params for k in ("interval_sec", "sleep_past_60s", "intervals", "cancel_stale_timer")):
            base.append("VaultSecurityTests.testTimedAutoLockExpiration")
    elif probe_id == "swift_clipboard_guard":
        if params.get("case") == "empty_string_noop":
            base.append("VaultSecurityTests.testClipboardGuardEmptyCopyIsNoOp")

    return base


def find_swift_executable() -> str | None:
    """Locate Swift compiler toolchain on Linux or macOS without faking."""
    found = shutil.which("swift")
    if found:
        return found
    candidates = [
        Path("/opt/swift/usr/bin/swift"),
        Path.home() / ".local/share/swiftly/bin/swift",
        Path("/usr/bin/swift"),
    ]
    for c in candidates:
        if c.is_file() and os.access(c, os.X_OK):
            return str(c)
    return None


def parse_xctest_output(output: str) -> dict[str, str]:
    """Parse XCTest stdout/stderr into {Class.method: 'PASS'|'FAIL'}."""
    results: dict[str, str] = {}
    linux_re = re.compile(r"Test Case '([A-Za-z0-9_]+\.[A-Za-z0-9_]+)' (passed|failed)")
    macos_re = re.compile(r"Test Case '-\[[A-Za-z0-9_]+\.([A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]' (passed|failed)")

    for line in output.splitlines():
        m1 = linux_re.search(line)
        if m1:
            results[m1.group(1)] = "PASS" if m1.group(2) == "passed" else "FAIL"
            continue
        m2 = macos_re.search(line)
        if m2:
            key = f"{m2.group(1)}.{m2.group(2)}"
            results[key] = "PASS" if m2.group(3) == "passed" else "FAIL"
    return results


class _StageResult:
    def __init__(self) -> None:
        self.executed = False
        self.prereq_error: str | None = None
        self.build_error: str | None = None
        self.crashed: bool = False
        self.returncode: int = 0
        self.failure_tail: str = ""
        self.test_map: dict[str, str] = {}


class SwiftHarnessSession:
    """Caches staged SecurityHarness (M1) and SwiftE2EHarness (M1-M5) runs per target."""

    def __init__(
        self,
        target_dir: Path,
        harness_dir: Path,
        active_cases: list[dict[str, Any]] | None = None,
    ) -> None:
        self.target_dir = target_dir
        self.harness_dir = harness_dir
        self.security_harness_dir = harness_dir / "SecurityHarness"
        self.active_cases = active_cases or []
        self._executed = False
        self._global_prereq_error: str | None = None
        self._module_status: dict[str, str] = {}
        self._sec_stage = _StageResult()
        self._full_stage = _StageResult()

    def _inspect_modules(self) -> None:
        self._module_status = {}
        for mod in ALL_CORE_MODULES:
            mdir = self.target_dir / "Sources" / mod
            if not mdir.is_dir():
                self._module_status[mod] = "missing"
            elif _module_is_placeholder_only(mdir):
                self._module_status[mod] = "placeholder"
            else:
                self._module_status[mod] = "implemented"

    def _unimplemented_modules(self, mods: set[str]) -> list[str]:
        return sorted(m for m in mods if self._module_status.get(m, "missing") != "implemented")

    def _build_params_payload(self) -> dict[str, Any]:
        return {
            c["id"]: c.get("probe_params", {})
            for c in self.active_cases
            if isinstance(c, dict) and "id" in c
        }

    def _run_package_stage(
        self,
        pkg_dir: Path,
        stage: _StageResult,
        swift_bin: str,
        is_full_harness: bool,
    ) -> None:
        stage.executed = True
        if not (pkg_dir / "Package.swift").is_file():
            stage.prereq_error = f"Harness Package.swift missing at {pkg_dir}"
            return

        default_target = self.harness_dir.resolve().parent.parent
        target_resolved = self.target_dir.resolve()
        needs_temp_staging = target_resolved != default_target

        params_payload = self._build_params_payload()

        def _invoke(work_dir: Path) -> None:
            env = os.environ.copy()
            with tempfile.NamedTemporaryFile(
                mode="w", suffix=".json", prefix="mivault_e2e_params_", encoding="utf-8", delete=True
            ) as pfile:
                json.dump(params_payload, pfile)
                pfile.flush()
                env["MIVAULT_E2E_PARAMS_FILE"] = pfile.name
                if len(json.dumps(params_payload)) <= 32768:
                    env["MIVAULT_E2E_PARAMS_JSON"] = json.dumps(params_payload)
                try:
                    proc = subprocess.run(
                        [swift_bin, "test"],
                        cwd=str(work_dir),
                        env=env,
                        capture_output=True,
                        text=True,
                        timeout=300,
                    )
                except Exception as exc:
                    stage.build_error = f"Failed to execute swift test: {exc}"
                    return

            stage.returncode = proc.returncode
            combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
            stage.test_map = parse_xctest_output(combined)

            if proc.returncode != 0:
                stage.failure_tail = " | ".join(combined.strip().splitlines()[-8:])
                has_explicit_fail = any(v == "FAIL" for v in stage.test_map.values())
                has_normal_summary = bool(_XCTEST_NORMAL_FAIL_SUMMARY_RE.search(combined))

                if proc.returncode not in (0, 1) or not has_normal_summary or not has_explicit_fail:
                    stage.crashed = True
                    if not stage.test_map:
                        stage.build_error = f"swift test failed (rc={proc.returncode}): {stage.failure_tail}"

        if needs_temp_staging:
            with tempfile.TemporaryDirectory(prefix="mivault_e2e_harness_") as tmp_dir:
                work_dir = Path(tmp_dir) / pkg_dir.name
                shutil.copytree(
                    pkg_dir,
                    work_dir,
                    ignore=shutil.ignore_patterns(".build", ".swiftpm"),
                )
                pkg_path = work_dir / "Package.swift"
                rewritten = _PKG_DEP_RE.sub(
                    f'.package(name: "AuPiDoX", path: {json.dumps(str(target_resolved))})',
                    pkg_path.read_text(encoding="utf-8"),
                )
                pkg_path.write_text(rewritten, encoding="utf-8")

                if is_full_harness:
                    sec_pkg = work_dir / "SecurityHarness/Package.swift"
                    if sec_pkg.is_file():
                        sec_rewritten = _PKG_DEP_RE.sub(
                            f'.package(name: "AuPiDoX", path: {json.dumps(str(target_resolved))})',
                            sec_pkg.read_text(encoding="utf-8"),
                        )
                        sec_pkg.write_text(sec_rewritten, encoding="utf-8")

                _invoke(work_dir)
        else:
            _invoke(pkg_dir)

    def ensure_executed(self) -> None:
        if self._executed:
            return
        self._executed = True

        swift_bin = find_swift_executable()
        pkg_swift = self.target_dir / "Package.swift"
        if not swift_bin:
            self._global_prereq_error = "Swift toolchain not installed in environment"
            return
        if not pkg_swift.is_file():
            self._global_prereq_error = f"Target Package.swift missing at {pkg_swift}"
            return
        if not (self.harness_dir / "Package.swift").is_file():
            self._global_prereq_error = f"SwiftE2EHarness Package.swift missing at {self.harness_dir}"
            return

        self._inspect_modules()

        # Stage 1: CoreSecurity-only SecurityHarness
        if self._module_status.get("CoreSecurity") != "implemented":
            self._sec_stage.prereq_error = (
                f"Target CoreSecurity module {self._module_status.get('CoreSecurity', 'missing')}"
            )
        else:
            self._run_package_stage(
                self.security_harness_dir,
                self._sec_stage,
                swift_bin=swift_bin,
                is_full_harness=False,
            )

        # Stage 2: Full M1-M5 SwiftE2EHarness (requires all 5 Core modules non-placeholder)
        unimpl_all = self._unimplemented_modules(set(ALL_CORE_MODULES))
        if unimpl_all:
            self._full_stage.prereq_error = (
                f"Target module(s) missing or placeholder-only: {unimpl_all}"
            )
        else:
            self._run_package_stage(
                self.harness_dir,
                self._full_stage,
                swift_bin=swift_bin,
                is_full_harness=True,
            )

    def evaluate_probe(self, probe_id: str, case: dict[str, Any] | None = None) -> ProbeResult:
        if probe_id not in SWIFT_PROBE_TO_XCTEST:
            return ProbeResult("FAIL", f"swift_behavioral:{probe_id}", f"Unknown swift probe_id {probe_id!r}")

        self.ensure_executed()
        if self._global_prereq_error:
            return ProbeResult("NOT_IMPLEMENTED", f"swift_behavioral:{probe_id}", self._global_prereq_error)

        case_obj = case if case is not None else {"probe_id": probe_id, "probe_params": {}}
        expected_tests = resolve_expected_tests(case_obj)

        # Verify module readiness specifically required by expected_tests
        needed_mods: set[str] = set()
        for test_name in expected_tests:
            cls = test_name.split(".", 1)[0]
            needed_mods.update(XCTEST_CLASS_MODULES.get(cls, set(ALL_CORE_MODULES)))
        unimpl = self._unimplemented_modules(needed_mods)
        if unimpl:
            return ProbeResult(
                "NOT_IMPLEMENTED",
                f"swift_behavioral:{probe_id}",
                f"Target module(s) missing or placeholder-only: {unimpl}",
            )

        sec_tests = [t for t in expected_tests if t.startswith("VaultSecurityTests.")]
        full_tests = [t for t in expected_tests if not t.startswith("VaultSecurityTests.")]

        if full_tests and self._full_stage.prereq_error:
            return ProbeResult("NOT_IMPLEMENTED", f"swift_behavioral:{probe_id}", self._full_stage.prereq_error)
        if sec_tests and self._sec_stage.prereq_error:
            return ProbeResult("NOT_IMPLEMENTED", f"swift_behavioral:{probe_id}", self._sec_stage.prereq_error)

        # Check build errors / crashes per involved stage
        stages_used: list[_StageResult] = []
        if sec_tests:
            stages_used.append(self._sec_stage)
        if full_tests:
            stages_used.append(self._full_stage)

        for st in stages_used:
            if st.build_error:
                return ProbeResult("FAIL", f"swift_behavioral:{probe_id}", st.build_error)

        combined_map: dict[str, str] = {}
        combined_map.update(self._sec_stage.test_map)
        combined_map.update(self._full_stage.test_map)

        failed = [t for t in expected_tests if combined_map.get(t) == "FAIL"]
        missing = [t for t in expected_tests if t not in combined_map]

        if failed:
            return ProbeResult(
                "FAIL",
                f"swift_behavioral:{probe_id}",
                f"Swift XCTest failed: {failed}",
            )

        for st in stages_used:
            if st.crashed:
                return ProbeResult(
                    "FAIL",
                    f"swift_behavioral:{probe_id}",
                    f"swift test exited abnormally (rc={st.returncode}); refusing PASS on partial/crashed run: {st.failure_tail}",
                )

        if missing:
            return ProbeResult(
                "FAIL",
                f"swift_behavioral:{probe_id}",
                f"Swift XCTest did not execute expected test(s): {missing}",
            )

        return ProbeResult(
            "PASS",
            f"swift_behavioral:{probe_id}",
            f"Executed and passed Swift XCTest(s): {expected_tests}",
        )


def run_swift_behavioral_probe(
    case: dict[str, Any],
    target_dir: Path,
    session: SwiftHarnessSession | None = None,
) -> ProbeResult:
    harness_dir = Path(__file__).resolve().parent.parent / "SwiftE2EHarness"
    sess = session or SwiftHarnessSession(
        target_dir=target_dir,
        harness_dir=harness_dir,
        active_cases=[case],
    )
    return sess.evaluate_probe(case["probe_id"], case=case)
