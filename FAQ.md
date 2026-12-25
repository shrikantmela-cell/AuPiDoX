# AuPiDoX — Frequently Asked Questions (FAQ)

*Infinite Wisdom, Sealed in Gold.*

---

## 1. General & Product

### What is AuPiDoX?
AuPiDoX is a privacy-first, offline-first notes and tasks app for iPhone and iPad. It combines a calm, zero-clutter writing experience with **AES-256-GCM Secret Vault encryption**, **Dual-Boundary Search isolation**, and **on-device AI**—with zero ads, zero tracking SDKs, and no mandatory account.

### Do I need to create an account or sign in?
**No.** AuPiDoX works 100% locally with no sign-up wall, email verification, or cloud account required.

### What languages are supported?
The String Catalog (`Sources/Resources/Localizable.xcstrings`) includes localized core strings for **English (`en`)**, **Spanish (`es`)**, **Arabic (`ar`, RTL)**, **Hindi (`hi`)**, **French (`fr`)**, and **German (`de`)**.

### Does AuPiDoX show ads or track me?
**No.** `PrivacyInfo.xcprivacy` declares `NSPrivacyTracking = false` and an empty `NSPrivacyCollectedDataTypes` array. Custom SwiftLint rules and CI isolation scripts explicitly forbid importing third-party tracking or analytics SDKs.

---

## 2. Security, Encryption & Secret Vault

### How is the Secret Vault encrypted?
- **Cipher:** `AES-256-GCM` via Apple's native `CryptoKit` (with an OpenSSL `libcrypto` bridge used solely for Linux SwiftPM testing).
- **Nonces & Integrity:** Fresh random 96-bit CSPRNG nonce on every seal, with Associated Authenticated Data (AAD) binding each ciphertext to its exact `noteID` and `.vault` boundary to block tampering and cross-note replay attacks.
- **PIN & Password KDF:** Salted **`PBKDF2-HMAC-SHA256`** (`600,000` iterations by default) using unique random **32-byte salts** per vault and per `.vaultbackup` archive.
- **Biometrics & Keychain:** Uses `LocalAuthentication` (`LAContext`) for Face ID / Touch ID and `Security` (`SecItem*`) Keychain with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.

### What is Dual-Boundary Search?
AuPiDoX strictly separates searching into two independent boundaries:
1. **Main Search (`.main`):** Searches unlocked notes only. `MainSearchService` holds zero references to `VaultDatabase` or `VaultAccessGrant`, so searching for a secret keyword on the Home screen returns zero results and zero hints—even while the Vault is unlocked.
2. **Vault Search (`.vault`):** Lives exclusively inside the unlocked Secret Vault in a **RAM-only ephemeral index**. Leaving the Vault, locking, or backgrounding the app immediately triggers `purgeAndZeroize()`.

### What is the Duress / Decoy PIN?
You can configure an optional secondary **Decoy PIN** alongside your real Vault PIN. Entering the Decoy PIN issues a `.decoyVault` grant that renders an empty/benign view without revealing that real encrypted notes exist.

### What happens if someone guesses my Vault PIN repeatedly?
`VaultSessionManager` enforces **rate limiting and exponential backoff**. After **3 failed attempts**, unlocks (even with the correct PIN) are blocked during cooldown windows that escalate: `5s → 15s → 30s → 60s → 300s`. A valid unlock resets the counter.

### Are Vault notes protected if I switch apps or copy text?
- **App Switcher:** Moving out of `.active` immediately displays the **AuPiDoX privacy shield overlay**, locks the Vault, and purges the RAM-only Vault search index.
- **Clipboard:** `ClipboardGuard` automatically clears sensitive text copied from the Vault after **30 seconds** if the clipboard `changeCount` has not changed.

### Can Home Screen Widgets expose Vault notes?
**No.** The `MiVaultNotesWidgets` extension links **zero** `Core*` modules (enforced by `scripts/check_isolation.sh` and `.swiftlint.yml`) and reads only a sanitized `widget_snapshot.json` file that filters strictly to `.main`, non-deleted notes.

### What is the `.vaultbackup` archive format?
`EncryptedBackupArchive` uses a versioned `APDXBKP1` binary format:
```text
[MAGIC: "APDXBKP1" (8B)] [VERSION: 0x01 (1B)] [ITERATIONS: UInt32 BE (4B)] [SALT: random 32B] [AES-256-GCM ciphertext]
```
The entire header is bound as GCM AAD, so flipping a byte in the magic, version, iteration count, or salt causes decryption to fail immediately.

---

## 3. On-Device AI

### Does AuPiDoX send my private notes to cloud AI servers?
**No** by default. Text-to-structured-note, semantic embeddings, three-bullet summarization, action-item extraction, and sensitive-document pattern detection all run locally on-device *(live microphone/camera OCR capture UI is planned for a future update)*.

### Can optional BYOK (Bring-Your-Own-Key) cloud AI ever read Secret Vault notes?
**No.** `BYOKCloudConnector` requires a `SensitivityCheckedPayload`, whose failable initializer returns `nil` whenever `sensitivity == .vault`. Explicit user consent is also required.

---

## 4. Pricing & Monetization

### What stays free forever?
Under `FeatureGatePolicy`, the core experience is **free forever** and never held hostage:
- Unlimited local notes & quick tasks
- Secret Vault & RAM-only Vault Search
- In-Note Find (`⌘F` / editor search)
- Markdown and encrypted `.vaultbackup` exports

### What does AuPiDoX Pro unlock?
Defined in `Sources/Resources/StoreKitConfig.storekit`:
- **Pro Monthly:** `$2.99` / month *(localized automatically by Apple StoreKit 2)*
- **Pro Annual:** `$24.99` / year with a **7-day free trial**
- **Pro Lifetime:** `$49.99` one-time purchase

Pro gates power features including E2EE multi-device sync, unlimited Version Time-Machine history, Pro themes/PDF export, and advanced AI/BYOK connectors.

### How do I restore purchases or handle renewals?
Tap **Restore Purchases** in **Settings → AuPiDoX Pro**. `StoreKitManager` also runs a background **`Transaction.updates`** listener starting at app launch so renewals, refunds, family sharing, and Ask-to-Buy completions sync automatically.

---

## 5. Development, Testing & Current Scope

### Is data currently persisted across app restarts?
In the current MVP codebase, `MainDatabase` and `VaultDatabase` use in-memory actor storage to keep the core architecture cleanly testable across Linux and iOS. Backing them with on-disk **SQLite3 (`FTS5`)** + `NSFileProtectionComplete` is the top next-phase item prior to public App Store release.

### How can I build and test AuPiDoX without owning a Mac?
This repository includes `.github/workflows/ios-ci.yml`, which runs automatically on GitHub Actions using:
- **`ubuntu-latest`** for instant isolation & compliance checks (`~4s`).
- **`macos-26-intel`** (Xcode 26.6 / Swift 6.0 strict concurrency / iOS 26.5 Simulator) for `plutil -lint`, `xcodegen generate`, `swiftlint --strict`, all 5 Core `XCTest` suites (`16/16`), and `MiVaultNotesUITests`.

### Has AuPiDoX been tested on iOS 27?
It is built and verified on **Xcode 26.6 / iOS 26.5 Simulator** with a minimum deployment target of **iOS 17.0**. iOS 27 Simulator verification can be added once GitHub Actions provides `xcode-27` runners.

### Is the codebase free of third-party dependencies?
**Yes.** `Package.swift` has `dependencies: []` and `project.yml` links only native Apple frameworks (plus Linux-only `sqlite3`/`libcrypto` system bridges for Linux SPM testing).
