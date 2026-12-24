#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAIL=0

fail() { echo "ISOLATION FAIL: $1" >&2; FAIL=1; }

# 1. MainSearchService must NEVER reference VaultStore, VaultDatabase, or VaultAccessGrant.
if grep -En '(VaultStore|VaultDatabase|VaultAccessGrant|vault_store\.sqlite)' "$ROOT/Sources/CoreSearch/MainSearchService.swift"; then
  fail "MainSearchService.swift references Vault types or storage!"
fi

# 2. Widgets must NEVER import Core* modules.
if grep -REn 'import\s+Core(Security|Storage|Search|AI|Monetization)' "$ROOT/Sources/Widgets"; then
  fail "Widgets target imports Core* modules!"
fi

# 3. CoreAI must NEVER import CoreStorage or CoreSecurity.
if grep -REn 'import\s+Core(Storage|Security)' "$ROOT/Sources/CoreAI"; then
  fail "CoreAI violates DAG by importing CoreStorage/CoreSecurity!"
fi

# 4. Zero third-party tracking/analytics SDK imports anywhere in Sources/.
if grep -REn 'import\s+(Firebase|Mixpanel|Amplitude|Segment|Facebook|Adjust|AppsFlyer|AppTrackingTransparency)' "$ROOT/Sources"; then
  fail "Third-party tracking SDK detected in Sources/!"
fi

# 5. VaultAccessGrant initializer must remain internal to CoreSecurity.
if ! grep -Eq 'internal init\(' "$ROOT/Sources/CoreSecurity/VaultCrypto.swift"; then
  fail "VaultAccessGrant internal init missing!"
fi

if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
echo "ISOLATION CHECK PASSED"
