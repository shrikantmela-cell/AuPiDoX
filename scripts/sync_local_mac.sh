#!/usr/bin/env bash
set -euo pipefail

# Sync a local Mac/laptop clone cleanly with GitHub (origin/main) and regenerate Xcode project if XcodeGen is installed.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

if [ -n "$(git status --porcelain)" ]; then
    echo "Working tree has local changes. Commit or stash before syncing." >&2
    exit 1
fi

git fetch origin --prune
git checkout main
git pull --ff-only origin main

if command -v xcodegen >/dev/null 2>&1; then
    xcodegen generate --spec project.yml
fi

echo "AuPiDoX local replica synced cleanly to $(git rev-parse --short HEAD) on main."
