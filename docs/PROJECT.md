# Project: AuPiDoX

## 1. Architecture & Dual Build-Manifest Strategy
- **Repository Root:** `/home/antigravity/AuPiDoX/`
- **Platform:** iOS 17.0+ / iOS 18+ (Swift 6.0 / Swift 5.10 strict concurrency ready), 100% clean-room zero third-party dependency Swift/SwiftUI codebase.
- **Dual Build-Manifests (Over Shared `Sources/*` & `Tests/*`):**
  1. `Package.swift` (`swift-tools-version: 6.0`, zero external dependencies): Builds and tests cross-platform core modules (`CoreSecurity`, `CoreStorage`, `CoreSearch`, `CoreAI`, `CoreMonetization`) on both **Linux** (via local Linux-only `.systemLibrary` targets `CSQLiteLinux` (`pkgConfig: "sqlite3"`) and `COpenSSLLinux` (`pkgConfig: "libcrypto"`), gated `.when(platforms: [.linux])`) and **macOS** (native `CryptoKit`, `SQLite3`, `NaturalLanguage`, `StoreKit`).
  2. `project.yml` -> `AuPiDoX.xcodeproj` (XcodeGen canonical spec + valid baseline `project.pbxproj` + shared schemes): Defines all Core targets, `DesignSystem`, `Features/*`, `AuPiDoXWidgets`, `AuPiDoX` App, Unit Test targets, and `AuPiDoXUITests` directly over `Sources/*` & `Tests/*` (NO `XCLocalSwiftPackageReference` to `.`, NO Linux shims).
- **Module Dependency DAG (Acyclic):**
  - Level 0 (Linux SPM only): `CSQLiteLinux`, `COpenSSLLinux`
  - Level 1 (Leaves): `CoreSecurity`, `CoreAI`, `CoreMonetization`, `DesignSystem`
  - Level 2: `CoreStorage` -> `CoreSecurity` (+ `CSQLiteLinux` on Linux)
  - Level 3: `CoreSearch` -> `CoreStorage`, `CoreSecurity`, `CoreAI` (only `SemanticQueryProviding` protocol/contract if needed, or protocol injected by `App`)
  - Level 4 (Features):
    - `FeatureHome` -> `CoreStorage`, `CoreSearch` (`MainSearchService` only), `CoreAI`, `CoreMonetization`, `CoreSecurity`, `DesignSystem`
    - `FeatureEditor` -> `CoreStorage`, `CoreSearch` (`InNoteFinder`), `CoreAI`, `CoreSecurity` (`ClipboardGuard`), `DesignSystem`
    - `FeatureTasks` -> `CoreStorage`, `CoreMonetization`, `DesignSystem`
    - `FeatureVault` -> `CoreSecurity`, `CoreStorage` (`VaultStore`), `CoreSearch` (`EphemeralVaultSearchService`), `CoreAI` (in-RAM manual only), `DesignSystem`
    - `FeatureSettings` -> `CoreSecurity`, `CoreStorage`, `CoreMonetization`, `DesignSystem`
    - `FeatureOnboarding` -> `DesignSystem`
  - Level 5 (App & Extensions):
    - `AuPiDoXWidgets` -> `WidgetKit`, `AppIntents`, App Group `widget_snapshot.json` ONLY (**ZERO** `Core*` module links!)
    - `AuPiDoX` (`App`) -> All `Core*`, `DesignSystem`, all `Features/*`, embeds `AuPiDoXWidgets`

## 2. Four-Layer Security & Dual-Boundary Isolation
1. **Storage Layer:** `MainDatabase` (`main_notes.sqlite`, `NSFileProtectionComplete`, `FTS5` + `semantic_embeddings`) is physically separate from `VaultDatabase` (`vault_store.sqlite`, `NSFileProtectionComplete`, AES-256-GCM blobs ONLY, zero `FTS5` / plaintext columns). `NoteMover` atomically encrypts into `VaultDatabase` and purges from `MainDatabase` with `PRAGMA secure_delete = ON`.
2. **Type / Capability Layer:** `VaultAccessGrant` (`CoreSecurity`) has an `internal` initializer accessible only via `VaultSessionManager.authenticate(...)`. Every `VaultStore` and `EphemeralVaultSearchService` read/search requires `VaultAccessGrant`. `MainSearchService` accepts ONLY `MainSearchableStore` and holds zero reference to `VaultStore` or `VaultAccessGrant`.
3. **Module DAG Layer:** `CoreAI` has zero dependency on `CoreStorage` / `CoreSecurity`. `BYOKCloudConnector` requires `SensitivityCheckedPayload` (rejects `.vault` via `NoteSensitivityGuard`). `AuPiDoXWidgets` links zero `Core*` targets and reads only App Group `widget_snapshot.json` (which excludes Vault items).
4. **Static & CI Audit Layer:** `scripts/check_isolation.sh`, `.swiftlint.yml` custom rules, and `CoreSearchTests` zero-leakage suite.

## 3. Code Layout (`/home/antigravity/AuPiDoX/`)
```text
AuPiDoX/
├── Package.swift
├── project.yml
├── AuPiDoX.xcodeproj/
│   ├── project.pbxproj
│   └── xcshareddata/xcschemes/
├── .swiftlint.yml
├── .gitignore
├── scripts/
│   ├── check_isolation.sh
│   └── validate_compliance.sh
├── Sources/
│   ├── CSQLiteLinux/          (Linux-only SPM systemLibrary)
│   ├── COpenSSLLinux/         (Linux-only SPM systemLibrary)
│   ├── CoreSecurity/
│   ├── CoreStorage/
│   ├── CoreSearch/
│   ├── CoreAI/
│   ├── CoreMonetization/
│   ├── DesignSystem/
│   ├── Features/
│   │   ├── Home/
│   │   ├── Editor/
│   │   ├── Tasks/
│   │   ├── Vault/
│   │   ├── Settings/
│   │   └── Onboarding/
│   ├── Widgets/
│   ├── App/
│   └── Resources/
│       ├── Info.plist
│       ├── AuPiDoX.entitlements
│       ├── Widgets.entitlements
│       ├── PrivacyInfo.xcprivacy
│       ├── Localizable.xcstrings
│       ├── Assets.xcassets/
│       └── StoreKitConfig.storekit
├── Tests/
│   ├── CoreSecurityTests/
│   ├── CoreStorageTests/
│   ├── CoreSearchTests/
│   ├── CoreAITests/
│   ├── CoreMonetizationTests/
│   └── UITests/
├── E2ESuite/                  (Owned by E2E Testing Track)
├── .github/workflows/ios-ci.yml
└── AppStoreSubmission/
    ├── COMPLIANCE_CHECKLIST.md
    ├── PRIVACY_POLICY.md
    ├── EXPORT_COMPLIANCE.md
    └── STORE_METADATA.md
```

## 4. Feature Inventory (All 36 Feature Groups / 40 Specs + 16 Edge Cases Assigned)
| # | Feature | Description | Milestone | Source |
|---|---------|-------------|-----------|--------|
| F1 | Instant Launch & Zero-Clutter Home | Immediate workspace launch, zero ads/login/upsell, adaptive iPhone/iPad | M4 | NOTES_APP_MASTER_PLAN §1.1, §2.1 |
| F2 | Top Bar Controls | Main Search Bar (unlocked only), Grid/List toggle, Settings gear | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F3 | Horizontal Folder Pills | All, Pinned, Personal, Work, custom folders + `+ New Folder` | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F4 | `Notes \| Tasks` Segmented Switch | Toggle between Notes grid/list and standalone Tasks | M4 | NOTES_APP_MASTER_PLAN §1.1, §2.1 |
| F5 | Floating `+` Action Button | Tap = focused new note; Long-press = Voice-to-Note or Document Scan | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F6 | Row/Card Swipe Gestures | Swipe right: Pin/Remind; Swipe left: Move to Vault / Archive / Delete | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F7 | Pull-Down Secret Vault Gesture | Overscroll pull-down trigger (M4) -> biometric/PIN Vault gate (M5) | M4, M5 | NOTES_APP_MASTER_PLAN §2.1 |
| F8 | 3-Screen Privacy Onboarding | Clean intro + local-only zero-account privacy guarantee | M5 | NOTES_APP_MASTER_PLAN §3 |
| F9 | Settings & Trust Charter | Security config, exports, Trust Charter, Privacy Policy, Pro Store | M5 | NOTES_APP_MASTER_PLAN §3 |
| F10 | Multi-Language & RTL Localization | `Localizable.xcstrings` (`en`, `es`, `ar` RTL, `hi`, `fr`, `de`) | M4 | NOTES_APP_MASTER_PLAN §3 |
| F11 | Distraction-Free Editor | Auto-focus title & body, responsive large-note editing | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F12 | Paper Tints & Pro Themes | Default, Warm Cream, Mint, Sky, OLED Pure Black + Pro custom tints | M4 | NOTES_APP_MASTER_PLAN §1.2, §2.1 |
| F13 | Contextual Edit Formatting Bar | Checklist, Heading, Bold, Italic, Highlight, Photo/Scan, Voice, `✦` | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F14 | Bidirectional `[[WikiLinks]]` | Link autocomplete & backlinks (strictly excludes Vault notes from outside) | M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F15 | Ephemeral Self-Destruct Notes | `1h`, `24h`, `7d` auto-shred engine (M2) + editor selector (M4) | M2, M4 | NOTES_APP_MASTER_PLAN §2.1 |
| F16 | Quick Tasks & Recurring Reminders | Standalone checklists, due dates, recurrence, local notifications | M2, M4 | NOTES_APP_MASTER_PLAN §2.1, §3 |
| F17 | Debounced Auto-Save & Atomic Writes | Keystroke debounce + synchronous flush + atomic SQLite transactions | M2 | NOTES_APP_MASTER_PLAN §2.3 |
| F18 | Version Time-Machine & 30-Day Trash | Auto snapshots + diff/restore + 30-day Recently Deleted bin | M2, M4, M5 | NOTES_APP_MASTER_PLAN §1.2, §2.3 |
| F19 | Main Search (Unlocked Only) | SQLite FTS5 + NLEmbedding over unlocked notes only, zero Vault leakage | M2 | NOTES_APP_MASTER_PLAN §2.2 |
| F20 | Dedicated Vault Search | RAM-only ephemeral index requiring `VaultAccessGrant`, instant purge | M2, M5 | NOTES_APP_MASTER_PLAN §2.2 |
| F21 | In-Note Find (`⌘F`) | `InNoteFinder` range stepper + wrap-around + `current / total` UI | M2, M4 | NOTES_APP_MASTER_PLAN §2.2 |
| F22 | Three-Tier Storage + Duress PIN | `NSFileProtectionComplete`, AES-256-GCM + HKDF-SHA256 + Keychain/LA, Decoy PIN | M1, M2, M5 | NOTES_APP_MASTER_PLAN §2.3 |
| F23 | App Switcher Privacy Blur | Immediate overlay on `scenePhase` `.inactive`/`.background` | M1, M5 | NOTES_APP_MASTER_PLAN §2.3 |
| F24 | 30-Second Clipboard Guard | Auto-clear after 30s if `changeCount` unchanged | M1, M5 | NOTES_APP_MASTER_PLAN §2.3 |
| F25 | Configurable Vault Auto-Lock | Immediate, 30s, 1m, 5m auto-lock + key/index zeroization | M1, M5 | NOTES_APP_MASTER_PLAN §2.3 |
| F26 | Portable `.vaultbackup` & `.zip` | AES-256-GCM `.vaultbackup` round-trip + Markdown/JSON `.zip` + Pro PDF | M2, M5 | NOTES_APP_MASTER_PLAN §1.2, §2.3 |
| F27 | Voice-to-Structured-Note | Offline `Speech` + deterministic Title/Summary/Checklist structuring | M3, M4 | NOTES_APP_MASTER_PLAN §2.4 |
| F28 | Semantic Search (`NLEmbedding`) | On-device vector similarity blended with FTS5 for Main Search only | M3, M2 | NOTES_APP_MASTER_PLAN §2.4 |
| F29 | Contextual `✦` AI Pill | Clean up, Summarize (3 bullets), Extract Tasks, Translate + preview + snapshot | M3, M4 | NOTES_APP_MASTER_PLAN §2.4 |
| F30 | Smart Document Scan & OCR | `VisionKit`/`Vision` OCR + sensitive-doc detection + direct Vault save prompt | M3, M4 | NOTES_APP_MASTER_PLAN §2.4 |
| F31 | Gentle Daily Digest (Opt-In) | Quiet Home card for yesterday's tasks & upcoming reminders (no Vault) | M3, M4 | NOTES_APP_MASTER_PLAN §2.4 |
| F32 | Strict Vault AI Guard | Zero background AI on Vault; in-RAM manual `✦` only; BYOK hard-blocked | M3, M5 | NOTES_APP_MASTER_PLAN §2.4 |
| F33 | `WidgetKit` & `AppIntents` | Quick Capture/Tasks widgets + Action Button/Siri intents (zero Vault access) | M5 | NOTES_APP_MASTER_PLAN §2.2, §3 |
| F34 | Non-Hostage Free Forever Core | Unlimited notes/tasks/folders/Vault/Search/Export free forever | M3, M5 | NOTES_APP_MASTER_PLAN §1.2 |
| F35 | StoreKit 2 Pro & E2EE Sync | Monthly/Annual/Lifetime IAP, `Product.displayPrice`, Restore + Sync coord | M3, M5 | NOTES_APP_MASTER_PLAN §1.2, §3 |
| F36 | Pro AI/BYOK & Compliance UI | Pro entitlement gating + Guideline 3.1.2 Paywall + 5.1.2 BYOK consent | M3, M5 | NOTES_APP_MASTER_PLAN §1.2, §4 |
| F37 | Compliant Paywall UI | Dynamic localized prices, auto-renew terms, Restore, Terms/Privacy links | M5 | NOTES_APP_MASTER_PLAN §4 |
| F38 | Privacy Manifest (`PrivacyInfo.xcprivacy`) | `NSPrivacyTracking=false`, empty collected data, TN3183 reason codes | M1, M6 | NOTES_APP_MASTER_PLAN §4 |
| F39 | `Info.plist` & Export Compliance | 5 usage strings + `ITSAppUsesNonExemptEncryption=false` | M1, M6 | NOTES_APP_MASTER_PLAN §4 |
| F40 | CI Pipeline & `AppStoreSubmission/` | `.github/workflows/ios-ci.yml` + 4 compliance docs + static audit scripts | M6 | NOTES_APP_MASTER_PLAN §3, §4, §5 |

## 5. Milestones
| # | Name | Scope | Dependencies | Status |
|---|------|-------|-------------|--------|
| M1 | Toolchain, Build Infra & `CoreSecurity` | Linux Swift 6.0.3 setup, `Package.swift`, `project.yml`, baseline `.xcodeproj`, `.swiftlint.yml`, `CSQLiteLinux`, `COpenSSLLinux`, `scripts/`, `CoreSecurity` + `CoreSecurityTests`, `Info.plist`, `PrivacyInfo.xcprivacy` | none | IN_PROGRESS (`c0f54e929b0ccee52457f2094874a128`) |
| M2 | `CoreStorage` & `CoreSearch` | `CoreStorage` (SQLite3 FTS5, Vault blobs, NoteMover, AutoSave, VersionHistory, 30d Trash, SelfDestruct, `.vaultbackup`, `.zip`, `WidgetSnapshotStore`) + `CoreSearch` (Dual-Boundary `MainSearchService`, `EphemeralVaultSearchService`, `InNoteFinder`) + `CoreStorageTests` & `CoreSearchTests` | M1 | PLANNED |
| M3 | `CoreAI` & `CoreMonetization` | `CoreAI` (`NoteSensitivityGuard`, VoiceToNote, DocumentOCR, SemanticEmbedder, TextActions, DailyDigest, BYOKConnector) + `CoreMonetization` (`StoreKitManager`, `FeatureGatePolicy`, `StoreKitConfig.storekit`) + `CoreAITests` & `CoreMonetizationTests` | M1 | PLANNED |
| M4 | Core UX (`DesignSystem`, `Home`, `Editor`, `Tasks`, Localization) | `DesignSystem`, `Features/{Home,Editor,Tasks}`, `Localizable.xcstrings`, `Assets.xcassets` | M1, M2, M3 | PLANNED |
| M5 | Security UX, `Widgets`, `App` & `UITests` | `Features/{Vault,Settings,Onboarding}`, `Widgets`, `App`, `.entitlements`, `Tests/UITests` | M1, M2, M3, M4 | PLANNED |
| M6 | CI Pipeline, Static Audit & App Store Compliance | `.github/workflows/ios-ci.yml`, `scripts/check_isolation.sh`, `scripts/validate_compliance.sh`, `AppStoreSubmission/*.md` | M1–M5 | PLANNED |
| E2E | E2E Testing Track (Parallel) | `TEST_INFRA.md`, opaque-box 4-tier test suite (`E2ESuite/`), `TEST_READY.md` | none | IN_PROGRESS (`f9d7b8bff7a36e5601c0e2bb170112ae`) |
| Final | Final Milestone (E2E Tiers 1–4 + Tier 5 + Whole-Project Audit) | Pass 100% E2E Tiers 1–4 + Tier 5 adversarial hardening + whole-project audit | M1–M6, E2E | PLANNED |

## 6. Interface Contracts
### `CoreSecurity` Exported Contracts
- `public struct VaultAccessGrant: Sendable` (initializer `internal` to `CoreSecurity`; invalidated on lock/background).
- `public protocol VaultCryptoProviding: Sendable` (`seal(_:key:associatedData:)`, `open(_:key:associatedData:)`, `deriveKey(masterKey:salt:info:)`).
- `public protocol KeychainStoring: Sendable` (`saveRootKey(_:account:requireBiometry:)`, `loadRootKey(account:context:)`, `deleteRootKey(account:)`).
- `public protocol BiometricAuthenticating: Sendable` (`canEvaluateBiometrics()`, `evaluate(reason:)`).
- `public final class VaultSessionManager` (`unlockWithBiometrics()`, `unlockWithPIN(_:) -> VaultAuthOutcome` returning `.realVault(VaultAccessGrant)` | `.decoyVault(VaultAccessGrant)` | `.denied`, `lock()`, `setAutoLockInterval(_:)`, `checkAutoLockIfNeeded()`).
- `public final class MemoryZeroizer` (`zeroize(_ bytes: inout [UInt8])`, `zeroize(_ data: inout Data)`).
- `public final class ClipboardGuard` (`copySensitive(_ text: String, expiresAfter: TimeInterval = 30)`).

### `CoreStorage` <-> `CoreSearch` Contracts
- `public protocol MainSearchableStore: Sendable` (`searchFTS(query:limit:) async throws -> [MainSearchHit]`, `fetchSemanticCandidates() async throws -> [SemanticCandidate]`).
- `public protocol VaultSearchableStore: Sendable` (`fetchDecryptedNotes(grant: VaultAccessGrant) async throws -> [Note]`).
- `public protocol MainNoteStoring: Sendable` (CRUD for unlocked notes, folders, tasks, versions, trash, `WidgetSnapshotStore`).
- `public final class NoteMover` (`moveToVault(noteID:grant:)` encrypts into `VaultDatabase` -> verifies GCM tag -> deletes note, FTS5 row, version snapshots, and semantic vectors from `MainDatabase` with `PRAGMA secure_delete = ON`).

### `CoreSearch` Exported Contracts
- `public final class MainSearchService` (`init(store: any MainSearchableStore, semanticProvider: (any SemanticQueryProviding)?)` — zero references to `VaultStore` or `VaultAccessGrant`).
- `public final class EphemeralVaultSearchService` (`rebuildIndex(from: [Note], grant: VaultAccessGrant)`, `search(query: String, grant: VaultAccessGrant) -> [VaultSearchHit]`, `purgeAndZeroize()`).
- `public struct InNoteFinder` (`findMatches(query: String, in text: String) -> [Range<String.Index>]`, `stepNext/stepPrevious`).

### `CoreAI` & `CoreMonetization` Contracts
- `public protocol SemanticQueryProviding: Sendable` (`cosineSimilarity(query: String, documentVector: [Double]) -> Double?`, `embed(text: String) -> [Double]?`).
- `public enum NoteSensitivity: Sendable { case unlocked, vault }` + `public struct SensitivityCheckedPayload: Sendable` (`init?(text: String, sensitivity: NoteSensitivity)` returns `nil` or throws if `.vault` for cloud).
- `public protocol MonetizationManaging: Sendable` (`loadProducts()`, `purchase(_:)`, `restorePurchases()`, `currentEntitlement: ProEntitlement`).
