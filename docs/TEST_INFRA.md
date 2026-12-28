# AuPiDoX E2E Testing Infrastructure (`TEST_INFRA.md`)

## 1. Purpose & Opaque-Box Principles
This document defines the independent, opaque-box End-to-End (E2E) test infrastructure for **AuPiDoX**, located exclusively under `/home/antigravity/AuPiDoX/E2ESuite/`.

- **Requirements-Driven (Opaque-Box):** All test cases are derived strictly from `/home/antigravity/.agents/teamwork/ORIGINAL_REQUEST.md`, `/home/antigravity/NOTES_APP_MASTER_PLAN.md`, `/home/antigravity/PROJECT.md` (§4 Feature Inventory & §6 Interface Contracts), and `/home/antigravity/.agents/teamwork/teamwork_preview_spec_miner_survey_3/handoff.md` (`F1`–`F40` / 36 feature groups and `E1`–`E16` edge cases)—never from private implementation internals.
- **Strict Ownership Isolation:** `E2ESuite/` never modifies `AuPiDoX/Package.swift`, `AuPiDoX/project.yml`, `AuPiDoX/Sources/`, `AuPiDoX/Tests/`, `AuPiDoX/scripts/`, or `AuPiDoX/AppStoreSubmission/`.
- **Zero Rubber-Stamping:** Every check executes real assertions against files, schemas, plists, JSON, cryptographic/SQLite invariants, and public Swift APIs. Missing targets or unimplemented features report `FAIL` / `NOT_IMPLEMENTED` (never fake passes).

---

## 2. Four-Tier E2E Coverage Matrix

| Tier | Scope | Minimum Required | Implemented Target | Focus |
|---|---|---|---|---|
| **Tier 1** | Feature Coverage (`F1`–`F36` + `F37`–`F40`) | `>= 5` per feature (`>= 180`) | `200` cases (`5` each for `F1`–`F40`) | Equivalence-class happy paths & core behavioral contracts |
| **Tier 2** | Boundary, Corner & Security Cases (`E1`–`E16`) | `>= 5` per feature (`>= 180`) | `200` cases (`5` each for `F1`–`F40`, covering all `E1`–`E16`) | Limits, malformed inputs, permission denials, tamper resistance, isolation |
| **Tier 3** | Cross-Feature Pairwise Interactions | `>= 36` cases | `40` cases | Multi-module interaction invariants (Search+Vault, AI+Snapshot, OCR+Vault, StoreKit+FreeCore, etc.) |
| **Tier 4** | Real-World Application Scenarios | `>= 18` cases | `20` cases | Full multi-step end-user workflows from launch through backup/restore/lock/purchase |
| **Total** | All Tiers | `>= 414` cases | `460` cases | Complete opaque-box verification |

---

## 3. Directory Structure (`/home/antigravity/AuPiDoX/E2ESuite/`)

```text
AuPiDoX/E2ESuite/
├── README.md
├── run_e2e.py                       # Main Python runner (#!/usr/bin/python3)
├── run_e2e.sh                       # Shell wrapper invoking /usr/bin/python3
├── specs/
│   ├── tier1_features.json          # 200 Tier 1 test specifications (F1-F40)
│   ├── tier2_boundaries.json        # 200 Tier 2 boundary/edge specifications (F1-F40, E1-E16)
│   ├── tier3_pairwise.json          # 40 Tier 3 pairwise interaction specifications
│   └── tier4_scenarios.json         # 20 Tier 4 end-to-end user scenario specifications
├── validators/
│   ├── __init__.py
│   ├── spec_schema.py               # Validates spec structure, thresholds, unique IDs, non-trivial assertions
│   ├── static_compliance_probes.py  # Plist, PrivacyInfo, StoreKit JSON, Localization, DAG/Isolation, AppStore docs
│   ├── sqlite_crypto_probes.py      # SQLite3 FTS5 + OpenSSL libcrypto AES-256-GCM/HKDF-SHA256 black-box probes
│   └── swift_bridge.py              # Invokes SwiftE2EHarness when Swift toolchain & Package.swift are present
├── tests/
│   └── test_e2e_suite_self.py       # Unit/mutant self-tests proving positive pass & negative fail behavior
├── SwiftE2EHarness/
│   ├── Package.swift                # Full M1-M5 Swift 6.0 package (depends on SecurityHarness + 5 Core modules)
│   ├── SecurityHarness/             # Decoupled M1 CoreSecurity-only Swift 6.0 package
│   │   ├── Package.swift            # Depends ONLY on CoreSecurity (../../..)
│   │   ├── Sources/
│   │   │   └── SwiftE2ESecuritySupport/ # OpaqueTestClock, OpaqueMockPasteboard, OpaqueSecurityFactory, WAL/SHM scanner
│   │   └── Tests/
│   │       └── SwiftE2ESecurityTests/   # VaultSecurityTests.swift (compiles & runs immediately on M1)
│   ├── Sources/
│   │   └── SwiftE2EHarness/         # PublicContractProbes (SemanticQueryProviding double + re-exported security doubles)
│   └── Tests/
│       └── SwiftE2EHarnessTests/    # DualBoundarySearchTests, StorageBackupLifecycleTests, AIAndMonetizationTests
```

---

## 4. Environment & Cross-Platform Execution

### 4.1 Linux Sandbox Execution
- **Python Runtime Trap Mitigation:** System `/usr/bin/python3` (3.12.3) includes `PyYAML`, `sqlite3` (3.45.1 with `ENABLE_FTS5`), `plistlib`, `json`, `zipfile`, and `ctypes`, whereas `$PATH` `python3` (`/opt/pyenv/shims/python3`) lacks `PyYAML`. All E2E scripts explicitly use `#!/usr/bin/python3` / `/usr/bin/python3`.
- **Two-Stage Swift Behavioral Execution & `--target` Isolation:**
  1. **Stage 1 (`SecurityHarness`):** Whenever `Sources/CoreSecurity` is non-placeholder, `swift_bridge.py` compiles and executes `SecurityHarness` (`VaultSecurityTests`) against `--target` (staging into a `TemporaryDirectory` with rewritten package path when `--target` differs from the default repo).
  2. **Stage 2 (`SwiftE2EHarness`):** While M2–M5 (`CoreStorage`, `CoreSearch`, `CoreAI`, `CoreMonetization`) contain only official `*Placeholder.swift` stubs, M2–M5 probes honestly report `NOT_IMPLEMENTED`. Once all 5 Core modules are implemented, `SwiftE2EHarness` compiles and executes against `--target` strictly via public APIs (`PROJECT.md §6`).
  3. **Parameter Forwarding:** `run_e2e.py` and `swift_bridge.py` forward per-case `probe_params` via `MIVAULT_E2E_PARAMS_FILE` to `OpaqueProbeHelper.loadSpecParams()` and route specialized edge-case assertions dynamically.

### 4.2 macOS / iOS CI Execution
- On `macos-15` (Xcode 16+ / Swift 6.0), `SecurityHarness` and `SwiftE2EHarness` execute against Apple-native `CryptoKit`, `SQLite3`, `NaturalLanguage`, and `StoreKit`, and `run_e2e.py` validates `project.yml`, `AuPiDoX.xcodeproj`, `PrivacyInfo.xcprivacy`, `Info.plist`, `StoreKitConfig.storekit`, `Localizable.xcstrings`, `.github/workflows/ios-ci.yml`, and `AppStoreSubmission/`.

---

## 5. How to Run

### 5.1 Suite Self-Check (No Implementation Required)
Verifies spec schema, test count thresholds (`>=180 / >=180 / >=36 / >=18`), `F1`–`F36`/`F40` & `E1`–`E16` coverage, non-trivial assertion integrity, and positive/negative mutant tests inside isolated temporary directories:
```bash
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --self-check
```

### 5.2 Progressive Tier Verification (Against Live `AuPiDoX/` Repo)
```bash
# Run individual tiers
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 1
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 2
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 3
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 4

# Run full suite (all 4 tiers) with JSON output
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier all --json
```

### 5.3 Standalone Swift Opaque-Box Behavioral Harnesses
```bash
# M1 CoreSecurity behavioral suite (runs immediately once CoreSecurity is implemented)
swift test --package-path /home/antigravity/AuPiDoX/E2ESuite/SwiftE2EHarness/SecurityHarness

# Full M1-M5 behavioral suite (runs once CoreStorage, CoreSearch, CoreAI, CoreMonetization are implemented)
swift test --package-path /home/antigravity/AuPiDoX/E2ESuite/SwiftE2EHarness
```

---

## 6. Pass/Fail Semantics
- **Exit Code `0`:** Every test case in the requested tier(s) passed genuinely against the target repository (or `--self-check` passed 100% of self-tests and mutant probes).
- **Exit Code `1`:** One or more test cases failed, detected a security/isolation/compliance violation, or required implementation modules/artifacts are missing (`NOT_IMPLEMENTED`).
- **Crash / Abnormal Exit Guard:** In `swift_bridge.py`, any abnormal `swift test` exit (`returncode not in (0, 1)` such as `SIGSEGV`/`SIGABRT`, missing `Executed N tests, with M failures` XCTest summary, or zero explicit `FAIL` entries) marks the stage crashed and refuses `PASS` for **all** probes in that stage (`FAIL`). Only a normal XCTest completion (`returncode == 1` with valid summary and explicit `FAIL` test case(s)) reports `FAIL` for failing probe(s) and `PASS` for passing probe(s).
- Every test record outputs `id`, `tier`, `feature_ids`, `edge_case_ids`, `status` (`PASS` | `FAIL` | `NOT_IMPLEMENTED`), `probe_type`, and concrete diagnostic `details`.
