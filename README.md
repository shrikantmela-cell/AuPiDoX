<p align="center">
  <img src="Sources/Resources/Assets.xcassets/AuPiDoXBrandLockupLight.imageset/AuPiDoX_BrandName_TagLineLight.jpg" alt="AuPiDoX — Infinite Wisdom, Sealed in Gold" width="460" />
</p>

<p align="center">
  <strong>Infinite Wisdom, Sealed in Gold.</strong><br/>
  Zero-clutter, offline-first iOS &amp; iPadOS Notes with on-device AI, AES-256-GCM Secret Vault &amp; Dual-Boundary Search isolation.
</p>

<p align="center">
  <a href="https://github.com/shrikantmela-cell/AuPiDoX/actions/workflows/ios-ci.yml">
    <img src="https://github.com/shrikantmela-cell/AuPiDoX/actions/workflows/ios-ci.yml/badge.svg" alt="iOS CI" />
  </a>
  <img src="https://img.shields.io/badge/iOS-17.0%2B-1D3982" alt="iOS 17.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0_Strict_Concurrency-E6A32A" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/Tracking-Zero-success" alt="Zero Tracking" />
  <img src="https://img.shields.io/badge/Dependencies-Zero_Third--Party-1D3982" alt="Zero Third-Party Dependencies" />
</p>

---

## Overview

**AuPiDoX** is a clean-room, zero-dependency Swift & SwiftUI notes application for iPhone and iPad designed around three pillars:

- **Surface Simplicity:** Fast, distraction-free writing, folder pills, `Notes | Tasks` segmented switch, floating `+` action, paper tints, and pull-down Secret Vault access. Zero ads, zero accounts, zero tracking.
- **Hardened Dual-Boundary Security:** Standard notes and Secret Vault notes live in strictly isolated stores and search boundaries. Searching on the Home screen never reads, scores, or leaks Vault notes—even while the Vault is unlocked.
- **Privacy-First On-Device AI (`CoreAI`):** Core library helpers for text-based note structuring, summarization, action-item extraction, semantic search, and sensitive-document detection, with a type-level guard blocking `.vault` notes from external/BYOK connectors. (Live microphone/camera OCR capture UI is planned for a future release.)

---

## Supported Functionality

### Notes, Tasks & Editor
- **Dual-Boundary Note Model (`CoreStorage`):** Separate `.main` and `.vault` boundaries with folders, tags, pinning, OCR text, self-destruct timers (`1h`, `24h`, `7d`), paper tints (`defaultPaper`, `warmCream`, `mint`, `sky`, `oledBlack`, `proRoseGold`), and soft-delete / 30-day trash support.
- **Standalone Quick Tasks:** Checklists with completion state, due dates, and recurrence rules (`FeatureTasks`).
- **Home Workspace (`FeatureHome`):** Horizontal folder pills (`All`, `Pinned`, `Personal`, `Work`), `Notes | Tasks` segmented switch, Grid/List toggle, floating `+` button, Settings access, and pull-down Secret Vault trigger.
- **Distraction-Free Editor (`FeatureEditor`):** Title and body editing, keyboard toolbar with checklist insertion, In-Note Find (`↑`/`↓` match stepping with wrap-around and live counter), and one-tap `✦ AI` summarization.
- **3-Screen Onboarding (`FeatureOnboarding`):** Clean intro showcasing AuPiDoX branding and zero-account privacy guarantee.
- **Multi-Language Localization:** String Catalog (`Localizable.xcstrings`) with `en`, `es`, `ar` (RTL), `hi`, `fr`, and `de`.
- **Widgets (`AuPiDoXWidgets`):** Zero-`Core*` extension reading only sanitized `widget_snapshot.json` from the shared App Group—strictly excluding all `.vault` notes.

### Dual-Boundary Search (`CoreSearch`)
- **Main Search (`MainSearchService`):** Searches unlocked (`.main`) notes only using token/FTS scoring blended with on-device semantic similarity. Holds zero references to `VaultDatabase` or `VaultAccessGrant`.
- **Vault Search (`EphemeralVaultSearchService`):** RAM-only inverted index for the unlocked Secret Vault. Requires a valid `VaultAccessGrant` and immediately zeroizes and purges all index data on lock or app backgrounding.
- **In-Note Find (`InNoteFinder`):** Case-sensitive/insensitive match locator with wrap-around next/previous stepping.

### Security & Hardened Vault (`CoreSecurity` & `CoreStorage`)
- **AES-256-GCM Encryption:** Fresh 96-bit CSPRNG nonces per seal with AAD binding (`noteID|vault`) via Apple `CryptoKit` (OpenSSL `libcrypto` bridge for Linux SPM testing).
- **Salted `PBKDF2-HMAC-SHA256`:** Password-stretching KDF (`600,000` iterations default via `CommonCrypto` on Darwin / OpenSSL on Linux) for Vault PINs and `.vaultbackup` archives.
- **Random Per-Vault & Per-Backup Salts:** Unique 32-byte random salts generated per vault session manager and per backup export (zero hardcoded static salts).
- **Duress / Decoy PIN:** Separate decoy PIN routes to an empty/benign decoy vault view without exposing real vault notes.
- **Failed-PIN Rate Limiting & Exponential Backoff:** After 3 failed attempts, enforces cooldowns (`5s → 15s → 30s → 60s → 300s`).
- **Biometrics & Keychain:** Real `LAContext` (`LocalAuthenticationBiometrics`) and `SecItem*` Keychain (`SecurityKeychainStore` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
- **Memory Zeroization (`MemoryZeroizer`):** Non-optimizable `memset_s` on Darwin/iOS and `OPENSSL_cleanse` on Linux.
- **Clipboard Auto-Clear (`ClipboardGuard`):** Clears copied Vault text after 30 seconds if the pasteboard `changeCount` is unchanged.
- **App Switcher Privacy Shield:** Branded AuPiDoX privacy blur overlay triggered immediately when `scenePhase != .active`, locking the Vault and purging the RAM search index.
- **Atomic Vault Move (`NoteMover`):** Encrypts to `VaultDatabase`, verifies round-trip decryption, and permanently purges from `MainDatabase` (including semantic vectors and version snapshots).
- **Versioned Encrypted Backups (`EncryptedBackupArchive`):** `APDXBKP1` binary format (`[MAGIC 8B][VERSION 1B][ITERATIONS 4B][SALT 32B][AES-256-GCM]`) with AAD-bound header tamper detection.
- **Configurable Auto-Lock:** Immediate, 30 seconds, 1 minute, or 5 minutes.

### On-Device AI (`CoreAI`)
- **Voice-to-Structured-Note:** Deterministic structuring into title, summary bullets, and action items.
- **On-Device Semantic Embedder:** Local vector embeddings and cosine similarity for unlocked Main Search.
- **Contextual `✦` Text Actions:** Three-bullet summarization and action-item extraction.
- **Sensitive-Document Detection:** Detects passport/SSN/recovery-code/CVV/IBAN/long-digit patterns in OCR text to prompt saving directly to the Secret Vault.
- **Strict Vault AI Guard (`SensitivityCheckedPayload`):** Type-level block preventing `.vault` notes from being constructed for `BYOKCloudConnector`.

### Monetization & Compliance (`CoreMonetization` & `AppStoreSubmission`)
- **Ethical "Love-First" Policy (`FeatureGatePolicy`):** Local notes, tasks, Secret Vault, search, In-Note Find, and Markdown/encrypted backup exports are **free forever**.
- **StoreKit 2 Integration (`StoreKitManager`):** Dynamic localized pricing (`Product.displayPrice`), Monthly (`$2.99`), Annual (`$24.99` w/ 7-day free trial), Lifetime (`$49.99`), Restore Purchases, and background `Transaction.updates` listener launched at app startup.
- **App Store Compliance:** `PrivacyInfo.xcprivacy` (`NSPrivacyTracking = false`, empty `NSPrivacyCollectedDataTypes`, `CA92.1`/`C617.1`/`E174.1`), `Info.plist` with all 5 purpose strings, `ITSAppUsesNonExemptEncryption = false`, and `AppStoreSubmission/` documentation.

### Accurate Scope & Next-Phase Roadmap
- **Implemented & Verified Now:** Real SQLite3 + `FTS5` storage (`MainDatabaseStore` & `VaultDatabaseStore` with `PRAGMA secure_delete = ON` and `NSFileProtectionComplete`), Dual-Boundary Search + In-Note Find + `[[WikiLinks]]`, `CoreSecurity` (`VaultCrypto`, `VaultSessionManager`, `DuressPINManager`, `AutoLockTimer`, `ClipboardGuard`, `MemoryZeroizer`), `CoreAI` (`NLEmbedding` semantic search + fallback, Voice structuring, OCR sensitivity guard, `✦` preview), `CoreMonetization` (`StoreKit 2`), `WidgetKit` snapshot widget, and `AuPiDoXUITests`.
- **Not Yet Implemented (Next Phase):** Zero-knowledge **CloudKit E2EE multi-device sync**, live microphone `AVAudioEngine` streaming UI, and external BYOK network transport.

---

## Architecture

```text
Sources/
├── CoreSecurity/      # AES-256-GCM, PBKDF2-HMAC-SHA256, LAContext, Keychain, AutoLock, Zeroizer, ClipboardGuard
├── CoreStorage/       # SQLite3 + FTS5 MainDatabaseStore, VaultDatabaseStore, NoteMover, APDXBKP1 + PKZIP Export
├── CoreSearch/        # MainSearchService (unlocked only), EphemeralVaultSearchService (RAM-only), InNoteFinder
├── CoreAI/            # SensitivityCheckedPayload, NLEmbedding SemanticEmbedder, LocalAIAssistant, BYOKCloudConnector
├── CoreMonetization/  # StoreKitManager (Transaction.updates), FeatureGatePolicy
├── DesignSystem/      # AuPiDoX palette (royalNavy, brandGold, sealCyan) & adaptive paper tints
├── Features/          # Home, Editor, Tasks, Vault, Settings, PaywallView, Onboarding
├── Widgets/           # Zero-Core WidgetKit + AppIntent extension (widget_snapshot.json only)
├── App/               # AuPiDoXApp entry, .inactive/.background privacy shield, DI wiring
└── Resources/         # Info.plist, Widgets-Info.plist, PrivacyInfo.xcprivacy, StoreKitConfig, Localizable.xcstrings, Assets.xcassets
```

---

## Verified CI & Test Suite

Verified on **Linux Swift 6.0.3**, **`E2ESuite` (460/460 Specs)**, and **GitHub Actions (`macos-15`, Xcode 16+, Swift 6.0 strict concurrency, iOS Simulator)**:

| Check / Suite | Result |
|---|---|
| `scripts/check_isolation.sh` | Passed (0 violations) |
| `scripts/validate_compliance.sh` | Passed |
| `E2ESuite/run_e2e.sh --self-check` | 30 / 30 passed |
| `E2ESuite/run_e2e.sh --tier all` | 460 / 460 passed (T1–T4) |
| `SwiftE2EHarness` + `SecurityHarness` | 25 / 25 passed (`17 + 8`) |
| `CoreSecurityTests` | 42 / 42 passed (Linux SwiftPM & iOS Simulator) |
| `CoreStorageTests`, `CoreSearchTests`, `CoreAITests`, `CoreMonetizationTests` | 10 / 10 passed (`3 + 2 + 3 + 2`; `52 / 52` unit tests total) |
| `AuPiDoXUITests` (app + embedded widget launch) | 1 / 1 passed on `macos-15` iOS Simulator |
| `swiftlint --strict` | 0 violations in 53 files |

---

## Documentation

- [FAQ.md](FAQ.md) — Answers on security, Dual-Boundary Search, Vault & Decoy PIN, pricing, backups, and building without a Mac.
- [AppStoreSubmission/](AppStoreSubmission/) — Compliance checklist, Privacy Policy & Trust Charter, Export Compliance, and Store Metadata.
- [docs/NOTES_APP_MASTER_PLAN.md](docs/NOTES_APP_MASTER_PLAN.md), [docs/PROJECT.md](docs/PROJECT.md), [docs/TEST_INFRA.md](docs/TEST_INFRA.md) — Master architecture plan, module spec, and test infrastructure mirror.
- [scripts/sync_local_mac.sh](scripts/sync_local_mac.sh) — Helper script to keep a local Mac/laptop clone synced with `origin/main`.
- [project.yml](project.yml) — Canonical XcodeGen specification (run `xcodegen generate --spec project.yml` on macOS).
- [Package.swift](Package.swift) — Swift 6.0 SwiftPM manifest for cross-platform Core modules.

---

## Pre-Release Owner Checklist

Before submitting **AuPiDoX** to App Store Connect:
1. ~~Update bundle ID prefix to `com.aupidox.*` and App Group to `group.com.aupidox.shared`~~ *(Done)*. Replace placeholder `DEVELOPMENT_TEAM` (`XXXXXXXXXX`) with your Apple Developer Team ID.
2. Replace placeholder Privacy Policy, Terms of Use, and support email links in `SettingsView.swift` and `AppStoreSubmission/`.
3. Register `com.aupidox.app`, `com.aupidox.app.widgets`, `group.com.aupidox.shared`, and StoreKit 2 products (`com.aupidox.pro.*`) in App Store Connect and verify Sandbox/TestFlight purchase + restore.
4. Complete formal trademark filing (IP India Class 9 & 42 / WIPO), capture final App Store screenshots, and submit via TestFlight / Xcode Cloud.
