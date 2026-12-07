#!/usr/bin/env bash
# Runs every end-to-end case against GHR_BIN (default: this checkout's release build) in the Rex
# session $E2E_SESSION. Run it inside the fork's dev shell, which provides gh.
set -euo pipefail
cd "$(dirname "$0")/.."
export GHR_BIN="${GHR_BIN:-$PWD/target/release/ghr}"
rm -rf e2e/captures
bash e2e/cases/layout.sh
bash e2e/cases/pending.sh
