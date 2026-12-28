# AuPiDoX Opaque-Box E2E Test Suite (`E2ESuite`)

Independent, requirements-driven End-to-End (E2E) verification suite for **AuPiDoX**, derived strictly from `NOTES_APP_MASTER_PLAN.md`, `PROJECT.md` (§4 & §6), and `spec_miner_survey_3/handoff.md`.

## Architecture

- `specs/`: Structured 4-tier JSON specifications (**460 total cases**):
  - `tier1_features.json`: **200** cases (`5` per feature `F1`–`F40`).
  - `tier2_boundaries.json`: **200** boundary/error/security/corner cases (`5` per `F1`–`F40`, covering all 16 edge cases `E1`–`E16`).
  - `tier3_pairwise.json`: **40** cross-feature pairwise interaction cases.
  - `tier4_scenarios.json`: **20** realistic multi-step end-user scenarios.
- `validators/`:
  - `spec_schema.py`: Validates JSON structure, unique IDs/titles, tier thresholds (`>=180 / >=180 / >=36 / >=18`), `F1`–`F40` & `E1`–`E16` coverage, and non-trivial assertion specs.
  - `static_compliance_probes.py`: Validates `PrivacyInfo.xcprivacy` (TN3183, strict root keys), `Info.plist`, `StoreKitConfig.storekit`, `Localizable.xcstrings`, `Package.swift`, `project.yml` DAG, `.github/workflows/ios-ci.yml`, `.swiftlint.yml`, `AppStoreSubmission/*.md`, comment-stripped source isolation invariants (`CoreSearch` full scan + `MainSearchService`, `Sources/App` `.inactive` blur), and `Paywall*` compliance.
  - `sqlite_crypto_probes.py`: Executes live OpenSSL `libcrypto.so.3` (NIST SP 800-38D AES-256-GCM + RFC 5869 HKDF-SHA256 + 1-bit tamper rejection), SQLite 3.45.1 FTS5 + `PRAGMA secure_delete = ON`, WAL/SHM raw-byte isolation, `.vaultbackup`, and `.zip` (`metadata.json` + all `.json`/`.md`) probes, distinguishing official M1 `*Placeholder.swift` (`NOT_IMPLEMENTED`) from comment-only stubs (`FAIL`).
  - `swift_bridge.py`: Runs Stage 1 (`SecurityHarness`, `CoreSecurity` only) and Stage 2 (`SwiftE2EHarness`, full M1–M5), staging into a temporary directory for non-default `--target` repos, forwarding `probe_params` via `MIVAULT_E2E_PARAMS_FILE`, and refusing `PASS` on crashed/abnormal exits.
- `SwiftE2EHarness/`:
  - `SecurityHarness/`: Decoupled Swift 6.0 SPM package importing `CoreSecurity` only (`SwiftE2ESecuritySupport` + `VaultSecurityTests`).
  - `Package.swift`: Full M1–M5 Swift 6.0 SPM package depending on `SecurityHarness` + all 5 Core modules strictly via public contracts (`PROJECT.md §6`).
- `tests/test_e2e_suite_self.py`: Positive and negative-mutant `unittest` suite proving every validator catches compliance, DAG, isolation, Paywall, privacy-blur, SQLite WAL/SHM, ZIP, and Swift bridge violations.

## Quick Commands

```bash
# 1. Self-check (validates all 460 specs + runs positive/negative mutant tests)
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --self-check

# 2. Run E2E tiers against /home/antigravity/AuPiDoX
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 1
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 2
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 3
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier 4
bash /home/antigravity/AuPiDoX/E2ESuite/run_e2e.sh --tier all --json
```

> **Note:** All scripts explicitly invoke `/usr/bin/python3` (which includes `PyYAML`, `sqlite3` FTS5, `plistlib`, `zipfile`, and `ctypes`). Exit code `0` is returned only when 100% of evaluated cases genuinely `PASS`.
