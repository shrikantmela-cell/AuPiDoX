# Export Compliance — MiVaultNotes

- **Encryption Framework**: Apple native `CryptoKit` (`AES.GCM`, `HKDF<SHA256>`) on iOS/macOS (OpenSSL `libcrypto` bridge is Linux-only for SPM testing and never shipped in the iOS app).
- **`Info.plist` Setting**: `ITSAppUsesNonExemptEncryption` is set to `false` in `Sources/Resources/Info.plist`.
- **Justification**: Standard local data protection using OS-provided cryptographic frameworks plus App Store/StoreKit HTTPS.
- Confirm current Apple/BIS guidance with legal counsel before releasing any future custom network encryption or cloud sync transport.
