# App Store Metadata — MiVaultNotes (iPhone & iPad)

- **Title**: MiVaultNotes
- **Subtitle**: Private Notes & Secret Vault
- **Bundle ID**: `com.mivaultnotes.app` (replace with owner reverse-DNS before submission)
- **Primary Category**: Productivity
- **Secondary Category**: Utilities
- **Age Rating**: 4+
- **Keywords**: notes,vault,private notes,encrypted,checklist,tasks,offline,ocr,voice notes,secure

## StoreKit 2 Products
| Reference Name | Product ID | Type | Price (USD) |
|---|---|---|---|
| MiVaultNotes Pro Monthly | `com.mivaultnotes.pro.monthly` | Auto-Renewable (P1M) | $2.99 |
| MiVaultNotes Pro Annual | `com.mivaultnotes.pro.annual` | Auto-Renewable (P1Y, 7-day trial) | $24.99 |
| MiVaultNotes Pro Lifetime | `com.mivaultnotes.pro.lifetime` | Non-Consumable | $49.99 |

## App Review Notes
- No account login is required.
- Pull down on the Home screen list (or open Secret Vault) and configure/enter a PIN to test Vault unlock, RAM-only Vault Search, and instant lock purge.
- Main Search strictly returns unlocked notes only, even while the Secret Vault is unlocked.
- Use `Sources/Resources/StoreKitConfig.storekit` in Xcode to verify Pro Monthly/Annual/Lifetime purchase and Restore Purchases flows.
