#!/usr/bin/env bash
# Cases 1 and 8: launch into a PR's diff side by side, toggle with w, and fall back to unified in
# a narrow terminal.
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

PR_URL="https://github.com/intractable/ghr-sandbox/pull/3"
PAIRED='- +let key = key\.trim\(\);.*\+ +let key = key\.trim\(\)\.to_ascii_lowercase'
CONFIG='[defaults]
diff_layout = "side-by-side"
'

# Case 1: 260 columns leaves the Details pane over the 120-column minimum at the default split.
name=side-by-side
home=$(printf '%s' "$CONFIG" | e2e_home "$name")
e2e_start "$name" "$home" 260 60 "$PR_URL"
e2e_wait "$name" 'diff loaded'
e2e_wait "$name" "$PAIRED"
e2e_snap "$name" 1-open
e2e_keys "$name" w
e2e_wait "$name" 'diff layout: unified'
e2e_absent "$name" "$PAIRED"
e2e_wait "$name" '^.*- +let key = key\.trim\(\);'
e2e_snap "$name" 2-unified
e2e_keys "$name" w
e2e_wait "$name" 'diff layout: side-by-side'
e2e_wait "$name" "$PAIRED"
e2e_snap "$name" 3-side-by-side
e2e_keys "$name" q
sleep 1
if rex capture -b "$(e2e_block "$name")" >/dev/null 2>&1 && e2e_screen "$name" | grep -q 'diff loaded'; then
  e2e_fail "$name" "q in the startup diff did not exit ghr"
fi
e2e_stop "$name"
e2e_pass "$name"

# Case 8: at 200 columns the Details pane is about 98 columns, so side-by-side falls back.
name=narrow
home=$(printf '%s' "$CONFIG" | e2e_home "$name")
e2e_start "$name" "$home" 200 50 "$PR_URL"
e2e_wait "$name" 'diff loaded'
e2e_wait "$name" '- +let key = key\.trim\(\);'
e2e_absent "$name" "$PAIRED"
e2e_snap "$name" 1-open
e2e_keys "$name" w
e2e_wait "$name" 'diff layout: unified'
e2e_keys "$name" w
e2e_wait "$name" 'side-by-side needs 120 columns'
e2e_snap "$name" 2-toggle
e2e_stop "$name"
e2e_pass "$name"
