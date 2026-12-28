# Master Plan: Mi-Inspired, Zero-Clutter, AI-Powered & Fortress-Secure iOS Notes App

> **How to use this file in a new thread:**
> Start a new conversation (optionally using `/goal` or `/teamwork`), attach or reference `/home/antigravity/NOTES_APP_MASTER_PLAN.md`, and instruct the agent:
> *"Read `NOTES_APP_MASTER_PLAN.md` and execute it end-to-end using subagents/workers in a strict Build -> Test -> Audit -> Fix -> Repeat loop until every deliverable, test suite, CI workflow, and App Store compliance artifact is verified complete."*

---

## 1. Vision, Ownership & Business Mission

### 1.1 Product Vision
Build the most loved, trusted, and genuinely helpful **iOS (iPhone & iPad) Notes App** ever created:
* **Surface Simplicity (Mi Notes Heritage):** Instant launch into writing, soft card/list layouts, folder pills, `Notes | Tasks` segmented switch, floating `+` button, swipe gestures, and pull-down Secret Vault. **Zero clutter, zero ads, zero upsell popups.**
* **Safety First:** Defense-in-depth local encryption, zero mandatory accounts, zero tracking/analytics SDKs, instant auto-save, version history, and 30-day trash recovery.
* **Quiet Intelligence:** Embedded **on-device AI** (progressive disclosure behind a subtle `✦` pill) that turns voice into structured notes, finds notes by meaning, scans documents, and extracts action items—without ever touching locked notes.

### 1.2 100% Ownership & Year-1 Global Monetization Strategy
* **Full Intellectual Property Ownership:**
  * 100% clean-room Swift / SwiftUI codebase owned solely by the project owner.
  * Zero third-party ad networks, tracking SDKs, or copyleft (`GPL`/`AGPL`) dependencies.
  * Published exclusively under the owner's personal/company **Apple Developer Account**.
* **Year-1 Growth -> Multi-Currency Revenue Engine (USD `$`, EUR `€`, KWD/BHD/AED/SAR/INR, 175+ Regions):**
  * **Apple `StoreKit 2` Native Billing:** Built cleanly into the app so Apple automatically handles localized pricing, VAT/tax collection, and payouts in **USD, EUR, Dinar (KWD/BHD/JOD), AED, SAR, GBP, INR**, and 40+ App Store currencies directly to the owner's bank account.
  * **Ethical "Love-First" Business Model (Never Hold Existing Notes Hostage):**
    * **Free Forever Core:** Unlimited local notes, checklists, tasks, folders, Mi-style UI, Main Search, Secret Vault (Face ID + PIN + Vault Search), In-Note Find, basic OCR, and full Markdown/encrypted backup export. This guarantees organic 5-star reviews and word-of-mouth growth in Year 1.
    * **Optional Pro / Supporter Tier (Monthly, Annual, and Lifetime):** Unlocks high-value power features without crippling core utility:
      1. **End-to-End Encrypted (E2EE) Multi-Device Sync** (zero-knowledge CloudKit / private sync).
      2. **Unlimited Version Time-Machine** (30-day/unlimited note snapshots vs. recent snapshots on Free).
      3. **Advanced On-Device AI & BYOK Pack** (batch meeting/voice structuring, smart daily digest, optional Bring-Your-Own-Key encrypted cloud model connector for non-locked notes).
      4. **Pro Themes, Custom Paper Tints & Branded PDF/Markdown Publishing.**
      5. **Future Year-2 Expansion:** Encrypted Shared Family/Team Folders (B2C/SMB recurring revenue to scale business & employment generation).

---

## 2. Core Functional Architecture

### 2.1 Mi-Inspired, Zero-Clutter UX
* **Home Screen:**
  * Clean Top Bar: **Main Search Bar** (unlocked notes only), Grid/List toggle, Settings gear.
  * Horizontal **Folder Pills**: *All*, *Pinned*, *Personal*, *Work*, *+ New Folder*.
  * Segmented Switch: **`Notes` | `Tasks`** (Mi Notes signature: standalone quick checklist & recurring reminders without cluttering the notes grid).
  * **Floating `+` Button:** Single tap creates a new note with keyboard focused immediately; long-press starts instant **Voice-to-Structured-Note** or **Document Scan**.
  * **Swipe Gestures:** Swipe right -> Pin / Remind; Swipe left -> Move to Vault / Archive / Delete.
  * **Pull-Down Gesture:** Pull down past the top of the list (Mi Notes style) -> authenticates with Face ID / Touch ID / Vault PIN -> opens **Secret Vault**.
* **Distraction-Free Editor:**
  * Auto-focus title & body, subtle Mi-inspired paper tints (Default, Warm Cream, Mint, Sky, OLED Pure Black Dark Mode).
  * Minimal contextual formatting bar (only shown while editing): Checklist, Heading, **Bold**, *Italic*, Highlight, Photo/Scan, Voice Memo, `✦` AI Pill.
  * Bidirectional Wiki-Links (`[[Note Title]]`) for effortless knowledge linking.
  * **Ephemeral Self-Destruct Notes:** Optional auto-shred timer (1h, 24h, 7d) for temporary codes/OTPs.

### 2.2 Dual-Boundary Search & Easy In-Note Find (Critical Security Requirement)
Search must be **both effortless and cryptographically isolated**:

1. **Main Search (Unlocked Notes ONLY):**
   * Searches titles, body text, checklists, tags, and OCR text of **non-locked notes only**.
   * Backed by local **SQLite FTS5** + **On-Device Semantic Vector Index** (`NLEmbedding`).
   * **Zero Leakage Guarantee:** Locked notes are **strictly excluded** from `FTS5`, semantic vectors, recent search history, iOS Spotlight (`CoreSpotlight`), Siri suggestions, and home widgets. Searching an exact secret keyword on the Home screen returns **zero results and zero hints**.
2. **Vault Search (Inside Unlocked Secret Vault ONLY):**
   * Hidden and unreachable until the user opens the Secret Vault and passes **Face ID / Touch ID / Vault PIN**.
   * Once unlocked, a dedicated **Vault Search Bar** searches across **all locked notes (titles + full decrypted contents, checklists, and OCR text)**.
   * **RAM-Only Ephemeral Index:** Plaintext tokens for locked notes exist **only in memory while the Vault is unlocked**. No plaintext Vault search index is ever written to disk.
   * **Instant Memory Purge:** Leaving the Vault, backgrounding the app, or hitting the auto-lock timeout immediately **zeroizes and destroys** the in-memory Vault index and clears Vault search queries.
3. **In-Note Find (Inside Any Open Note):**
   * Accessible in one tap (or `⌘F` / editor search icon) inside both normal notes and unlocked Vault notes.
   * Highlights all matches in place with `↑` / `↓` stepping and live match counter (e.g., `2 / 9`).

### 2.3 Fortress-Grade Security ("Safety First")
* **Three-Tier Storage Protection:**
  * **Tier 1 (Standard Notes):** Stored with `NSFileProtectionComplete` (iOS hardware AES-256 encrypted whenever the device is locked).
  * **Tier 2 (Secret Vault):** Per-note **AES-256-GCM** encryption via Apple `CryptoKit`, key derived via `HKDF-SHA256` backed by Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) + Biometrics (`LocalAuthentication`).
  * **Tier 3 (Optional Duress / Decoy PIN):** A separate decoy PIN unlocks an alternate empty/benign decoy vault without alerting anyone.
* **Anti-Leak Safeguards:**
  * **App Switcher Privacy Blur:** Covers app snapshot immediately on `scenePhase` `.inactive` / `.background`.
  * **Clipboard Auto-Clear:** Any text copied from a locked note schedules a 30-second clipboard wipe (if unchanged).
  * **Vault Auto-Lock:** Configurable (Immediate on exit, 30s, 1m, 5m).
* **Zero Data Loss & Zero Lock-In:**
  * Keystroke-level debounced auto-save + atomic writes.
  * **Local Version Time-Machine:** Automatic snapshots before major edits/AI rewrites; one-tap diff & restore.
  * **30-Day Recently Deleted** bin with restore/shred controls.
  * **Portable Exports:** Password-encrypted `.vaultbackup` (AES-256-GCM archive including locked notes) AND open standard Markdown + JSON `.zip` export.

### 2.4 Embedded Privacy-First On-Device AI
* **Strict Privacy Rule:** AI runs **100% on-device** by default using Apple frameworks (`Speech`, `Vision`, `VisionKit`, `NaturalLanguage`, `CoreML` / `FoundationModels` where supported, with deterministic fallback heuristics on older devices). Locked Vault notes are **never** scanned in the background; AI actions inside a Vault note only run locally in memory when explicitly tapped by the user while unlocked.
* **Core AI Capabilities:**
  1. **Voice-to-Structured-Note:** Speak naturally -> offline transcription -> structured Title + Bullet Summary + Actionable Checklist.
  2. **Semantic Search (Main Search only):** Find unlocked notes by concept/intent even without exact keywords.
  3. **Contextual `✦` AI Pill:** Select text or tap `✦` -> *Clean up & polish*, *Summarize (3 bullets)*, *Extract Tasks*, *Translate*. Always previews changes and saves a Version Snapshot before replacing text.
  4. **Smart Document Scan & OCR:** Camera scan -> searchable text + automatic sensitive-doc detection (e.g., ID/card patterns) offering one-tap *"Save directly to Secret Vault?"*.
  5. **Gentle Daily Digest (Opt-in):** Quiet card surfacing unchecked yesterday tasks & upcoming reminders.

---

## 3. Technical Stack & Repository Structure

* **Platform:** iOS 17.0+ / iOS 18+ (Swift 5.10 / Swift 6 strict concurrency ready).
* **UI:** SwiftUI, `WidgetKit` (Lock Screen & Home Screen quick-capture widgets—strictly never exposing Vault data), `AppIntents` (Action Button / Siri quick note).
* **Data & Search:** `SQLite3` (C API / lightweight Swift wrapper or `GRDB`-free zero-dependency Swift SQLite engine for zero third-party risk) with `FTS5` for Main Search + encrypted blob table for Vault notes + `NLEmbedding` vector cache for unlocked notes.
* **Security:** `CryptoKit`, `Security` (Keychain), `LocalAuthentication`.
* **Monetization:** `StoreKit 2` + local `.storekit` testing configuration (Monthly, Annual, Lifetime Pro).

### Target Project Layout
```text
AuPiDoX/
├── AuPiDoX.xcodeproj / Package.swift (App + Core Modules)
├── Sources/
│   ├── App/                     # Entry point, AppDelegate/ScenePhase privacy blur, DI container
│   ├── CoreSecurity/            # CryptoKit AES-GCM, Keychain, Biometrics, DuressPIN, ClipboardGuard, MemoryZeroizer
│   ├── CoreStorage/             # SQLite FTS5 MainStore, Encrypted VaultStore, AutoSave, VersionHistory, Trash, Backup/Export
│   ├── CoreSearch/              # Dual-Boundary SearchEngine (MainSearchService + EphemeralVaultSearchService + InNoteFinder)
│   ├── CoreAI/                  # On-device Speech-to-Note, Vision OCR, Semantic NLEmbedding, TextActions (strict Vault guard)
│   ├── CoreMonetization/        # StoreKit 2 Manager, Entitlements, Paywall Logic (ethical, non-intrusive)
│   ├── Features/
│   │   ├── Home/                # Mi-style grid/list, Folder pills, Notes|Tasks switch, Main Search, Pull-down Vault trigger
│   │   ├── Editor/              # Distraction-free note editor, checklists, paper tints, In-Note Find, [[WikiLinks]], ✦ AI sheet
│   │   ├── Tasks/               # Quick Tasks tab, recurring tasks, reminders
│   │   ├── Vault/               # Auth gate, Decoy mode, Vault note list, Dedicated Vault Search
│   │   ├── Settings/            # Security settings, Export/Import, Trust Charter, Privacy Policy, Pro Store
│   │   └── Onboarding/          # Clean 3-screen intro + privacy guarantee
│   ├── Widgets/                 # Quick Capture & Tasks Widgets (zero Vault exposure)
│   └── Resources/
│       ├── Info.plist           # All required usage descriptions
│       ├── PrivacyInfo.xcprivacy# Apple App Store Privacy Manifest
│       ├── Localizable.xcstrings# Multi-language localization foundation (EN, ES, AR, HI, FR, DE, etc.)
│       └── StoreKitConfig.storekit
├── Tests/
│   ├── CoreSecurityTests/       # Encryption, key derivation, decoy PIN, memory wipe, clipboard guard
│   ├── CoreSearchTests/         # CRITICAL: Prove zero cross-leakage between Main Search and Locked Vault
│   ├── CoreStorageTests/        # Auto-save, FTS5, version snapshots, 30-day trash, encrypted backup round-trip
│   ├── CoreMonetizationTests/   # StoreKit 2 entitlement tests
│   └── UITests/                 # Critical user journeys + accessibility checks
├── .github/workflows/
│   └── ios-ci.yml               # macOS runner: xcodebuild build + test + SwiftLint + Privacy Manifest validation
└── AppStoreSubmission/
    ├── COMPLIANCE_CHECKLIST.md  # Full Apple App Review Guidelines verification log
    ├── PRIVACY_POLICY.md        # Zero-tracking privacy policy & Trust Charter
    ├── EXPORT_COMPLIANCE.md     # ITSAppUsesNonExemptEncryption / CryptoKit guidance
    └── STORE_METADATA.md        # Title, subtitle, keywords, screenshots plan, review notes
```

---

## 4. Apple App Store Compliance Checklist (Mandatory Gate)

The build is **NOT** considered complete until every item below is implemented and verified:
1. **Privacy Manifest (`PrivacyInfo.xcprivacy`):** Declares `NSPrivacyTracking = false`, empty `NSPrivacyCollectedDataTypes`, and all required reason APIs (`NSPrivacyAccessedAPICategoryUserDefaults`, `NSPrivacyAccessedAPICategoryFileTimestamp`, `NSPrivacyAccessedAPICategoryDiskSpace` if used).
2. **`Info.plist` Purpose Strings (Guideline 5.1.1):** Clear, user-friendly descriptions for:
   * `NSFaceIDUsageDescription`
   * `NSMicrophoneUsageDescription`
   * `NSSpeechRecognitionUsageDescription`
   * `NSCameraUsageDescription`
   * `NSPhotoLibraryUsageDescription`
3. **Zero Account Required (Guideline 5.1.1(v)):** App works 100% locally with no sign-up wall, eliminating account-deletion rejection risk.
4. **StoreKit 2 & IAP Compliance (Guideline 3.1.2):**
   * Clear subscription period, localized price fetched dynamically from `Product.displayPrice`, auto-renewal disclosure, Terms & Privacy links inside paywall, and an explicit **Restore Purchases** button.
5. **Accessibility & UI Standards (Guideline 2.1 & 4.0):**
   * Dynamic Type support, VoiceOver labels on every icon/button, high-contrast Light & Dark modes, iPhone & iPad adaptive layout, zero placeholder text.
6. **Encryption Export Compliance:** Documented `ITSAppUsesNonExemptEncryption` declaration & Apple App Store Connect questionnaire answers for AES-256-GCM / CryptoKit usage.

---

## 5. Multi-Agent Execution Protocol (Build -> Test -> Fix -> Repeat)

When executing this plan in a dedicated build thread:

### Important Environment Note
* **Linux VM vs. macOS/Xcode:** Swift compilation, `xcodebuild`, iOS Simulator, and App Store IPA archiving require **macOS + Xcode**.
* If running inside a Linux cloud sandbox:
  1. Build the complete Swift/SwiftUI codebase, `Package.swift` / `XcodeGen` (`project.yml`) + `.xcodeproj`, unit/UI tests, `StoreKit` config, Privacy Manifest, and App Store metadata cleanly.
  2. Run Swift syntax/logic verification (install Swift toolchain on Linux where possible for pure-Swift `CoreSecurity`/`CoreStorage`/`CoreSearch` unit tests via `swift test`, isolating Apple-only frameworks behind clean protocols/mocks or `#if canImport(...)` where testable on Linux!).
  3. Generate `.github/workflows/ios-ci.yml` targeting `macos-15` with `xcodebuild test` so that pushing to GitHub immediately compiles and executes the full iOS test suite + Simulator UI tests on real macOS runners—and report any remaining Xcode-side build steps clearly so there are zero surprises.

### Recommended Agent Roster
1. **Lead Architect & Coordinator:** Owns module boundaries, `project.yml` / `Package.swift`, dependency-free discipline, and final release gate.
2. **Security & Vault Engineer:** Implements `CoreSecurity` (AES-256-GCM, Secure Enclave/Keychain, Biometrics, Duress PIN, Memory Zeroization, Privacy Blur, Clipboard Guard) + security unit tests.
3. **Search & Storage Engineer:** Implements SQLite FTS5 `MainStore`, encrypted `VaultStore`, **strict Search Isolation**, `InNoteFinder`, Version Time-Machine, 30-day Trash, and `.vaultbackup` / Markdown export + isolation tests.
4. **SwiftUI & UX Craftsperson:** Implements the Mi-inspired clutter-free UI, gestures (pull-down Vault, swipes), paper tints, `Tasks` tab, Widgets, Accessibility, and Dark Mode.
5. **On-Device AI & StoreKit Engineer:** Implements Voice-to-Note, Vision OCR, `NLEmbedding` semantic search, `✦` contextual text actions, and `StoreKit 2` multi-currency monetization.
6. **QA & App Store Compliance Auditor:** Runs tests, audits zero-leakage between Main Search and Vault, verifies `PrivacyInfo.xcprivacy`, `Info.plist`, StoreKit compliance, and generates `AppStoreSubmission/` release docs.

### Iterative Quality Loop
Repeat until all gates pass with zero failures:
1. **Build** module / feature + corresponding `XCTest` suite.
2. **Test** (run `swift test` on Linux-compatible core modules + lint/static checks + CI `xcodebuild` check if connected to GitHub).
3. **Audit** against Security Isolation Rules (especially Dual-Boundary Search), Zero-Clutter UX, and App Store Guidelines.
4. **Fix** every failing test, compiler warning, concurrency hazard, or compliance gap.
5. **Finalize** release checklist, App Store metadata, and owner handoff guide.
