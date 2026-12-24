# App Store Metadata — AuPiDoX (iPhone & iPad)

- **App Name**: **AuPiDoX**
- **Tagline**: *Infinite Wisdom, Sealed in Gold*
- **Subtitle**: Private Notes & Secret Vault
- **Bundle ID**: `com.mivaultnotes.app` *(replace with owner's reverse-DNS e.g. `com.aupidox.app` before App Store Connect submission)*
- **Primary Category**: Productivity
- **Secondary Category**: Utilities
- **Age Rating**: 4+
- **Keywords**: notes,vault,private notes,encrypted,checklist,tasks,offline,ocr,voice notes,aupidox

## StoreKit 2 Products
| Reference Name | Product ID | Type | Price (USD) |
|---|---|---|---|
| AuPiDoX Pro Monthly | `com.mivaultnotes.pro.monthly` | Auto-Renewable (P1M) | $2.99 |
| AuPiDoX Pro Annual | `com.mivaultnotes.pro.annual` | Auto-Renewable (P1Y, 7-day trial) | $24.99 |
| AuPiDoX Pro Lifetime | `com.mivaultnotes.pro.lifetime` | Non-Consumable | $49.99 |

## Security Highlights
- **AES-256-GCM** encryption via Apple `CryptoKit` with per-note AAD binding.
- **Salted PBKDF2-HMAC-SHA256** (`600,000` iterations, random 32-byte per-vault & per-backup salts) for PINs and `.vaultbackup` archives (`APDXBKP1` header).
- **Exponential failed-PIN backoff** (`5s → 15s → 30s → 60s → 300s`).
- **`memset_s`** zeroization on Darwin/iOS + `OPENSSL_cleanse` on Linux.
- **Real `LAContext` Face ID/Touch ID** + **`SecItem*` Keychain** (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
- **Dual-Boundary Search isolation** — Main Search never leaks Vault data.
- **StoreKit 2 `Transaction.updates` listener** keeping entitlements in sync automatically.
