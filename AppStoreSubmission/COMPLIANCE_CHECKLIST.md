# App Store Compliance Checklist — AuPiDoX (iOS & iPadOS)

| # | Gate | Artifact | Status |
|---|---|---|---|
| 1 | Privacy Manifest (`NSPrivacyTracking=false`, empty `NSPrivacyCollectedDataTypes`, `CA92.1`, `C617.1`, `E174.1`) | `Sources/Resources/PrivacyInfo.xcprivacy` | Verified locally |
| 2 | 5 `Info.plist` Purpose Strings (`NSFaceID`, `NSMicrophone`, `NSSpeechRecognition`, `NSCamera`, `NSPhotoLibrary`) | `Sources/Resources/Info.plist` | Verified locally |
| 3 | Zero Account Required (Guideline 5.1.1(v)) | `Sources/App/AuPiDoXApp.swift`, `Features/Onboarding` | Implemented |
| 4 | StoreKit 2 IAP Compliance (Guideline 3.1.2): dynamic `displayPrice`, period label, auto-renew text, Terms/Privacy links, Restore Purchases | `Features/Settings/PaywallView.swift`, `StoreKitConfig.storekit` | Verified locally |
| 5 | Design, Performance & Accessibility (Guidelines 2.1 & 4.0; EN, ES, AR RTL, HI, FR, DE) | `Sources/Resources/Localizable.xcstrings`, VoiceOver & Dynamic Type | Verified locally |
| 6 | Export Compliance (`ITSAppUsesNonExemptEncryption=false`) | `Sources/Resources/Info.plist`, `EXPORT_COMPLIANCE.md` | Documented |
| 7 | Dual-Boundary Search & Zero-Core Widgets Isolation | `scripts/check_isolation.sh`, `CoreSearchTests` | Verified statically |
| 8 | Xcode Simulator Build & `xcodebuild test` | `.github/workflows/ios-ci.yml` (`macos-15`) | Passed (macOS-15 iOS CI run 52179809049) |
