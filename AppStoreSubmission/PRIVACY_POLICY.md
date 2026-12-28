# Privacy Policy & Trust Charter — AuPiDoX

*Infinite Wisdom, Sealed in Gold.*

1. **Zero Tracking & Zero Ads**: AuPiDoX sets `NSPrivacyTracking = false` and integrates zero third-party analytics, advertising, or tracking SDKs.
2. **Zero Data Collection (100% Local On-Device Storage)**: All notes, tasks, voice transcripts, OCR text, and Secret Vault blobs remain in local encrypted storage on your device unless you explicitly export a password-encrypted `.vaultbackup` archive.
3. **Hardened Dual-Boundary Secret Vault**: Locked notes are encrypted with AES-256-GCM (`CryptoKit`) and authenticated associated data. PINs and `.vaultbackup` archives use salted `PBKDF2-HMAC-SHA256` (`600,000` iterations, unique random 32-byte salts) and exponential brute-force backoff.
4. **No Account Required**: Write, search, lock, and export unlimited notes forever with no sign-up wall.
5. **Contact**: Replace `support@aupidox.example` with your live domain email before App Store submission.
