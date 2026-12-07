#!/usr/bin/env bash
# Cases 2 to 7: pending reviews created outside ghr, refreshed, added to, edited, deleted,
# submitted and discarded. Run inside the fork's dev shell, which provides gh.
#
# PR 3 keeps the fixture review from scripts/sandbox/pending.sh; cases that write to it remove
# what they add. PRs 2 and 4 start and end with no reviews.
set -euo pipefail
source "$(dirname "$0")/../lib.sh"
source "$(dirname "$0")/../sandbox.sh"

RUN="e2e-$(date +%s)"
CONFIG='[defaults]
diff_layout = "side-by-side"
'

open_pr() {
  local name="$1" pr="$2" home
  home=$(printf '%s' "$CONFIG" | e2e_home "$name")
  e2e_start "$name" "$home" 260 70 "$(sandbox_url "$pr")"
  e2e_wait "$name" 'diff loaded' 40
}

# Removes what an interrupted run left: e2e comments on the fixture PR, and pending reviews and
# e2e comments on PRs 2 and 4.
cleanup_fixture() {
  sandbox_pending_comments 3 | awk -F '\t' '$2 ~ /^\[e2e-/ { print $1 }' |
    while read -r node; do sandbox_delete_comment "$node"; done
  local pr review
  for pr in 2 4; do
    for review in $(gh api "repos/$SANDBOX_REPO/pulls/$pr/reviews" --jq '.[] | select(.state == "PENDING") | .id'); do
      gh api -X DELETE "repos/$SANDBOX_REPO/pulls/$pr/reviews/$review" >/dev/null
    done
    sandbox_posted_comments "$pr" | awk -F '\t' '$2 ~ /^\[e2e-/ { print $1 }' |
      while read -r node; do sandbox_delete_comment "$node"; done
  done
}
trap cleanup_fixture EXIT
cleanup_fixture

has_pending_body() { sandbox_pending_comments "$1" | grep -q -- "$2"; }
lacks_pending_body() { ! has_pending_body "$@"; }
no_pending_review() { [ "$(sandbox_reviews "$1" PENDING)" = 0 ]; }

# Case 2: the fixture review renders inline, under the line and on the side it targets.
case_2() {
  local name=fixture
  open_pr "$name" 3
  e2e_wait "$name" 'pending review: [0-9]+ comments'
  e2e_after "$name" '4 │ 📝 - +if key\.is_empty\(\) \{' 'LEFT range 3-4' 5
  e2e_snap "$name" 1-parse
  e2e_keys "$name" ']'
  e2e_wait "$name" 'Ledger/Account\.hs'
  e2e_after "$name" '20 │ 📝 - +balance = accountCents' 'LEFT single line' 5
  e2e_after "$name" '28 │ - .*28 │ 📝 \+ ' 'RIGHT single line' 5
  e2e_wait "$name" '📝 L intractable'
  e2e_wait "$name" '📝 R intractable'
  e2e_snap "$name" 2-account
  e2e_stop "$name"
  e2e_pass "$name"
}

# Case 3: a comment added through gh while ghr is open appears, then disappears when deleted.
case_3() {
  local name=refresh
  open_pr "$name" 3
  body="[$RUN] case 3 added through gh"
  node=$(sandbox_add_pending 3 rust/src/parse.rs 7 RIGHT "$body")
  e2e_wait "$name" "case 3 added through gh" 40
  e2e_snap "$name" 1-appeared
  sandbox_delete_comment "$node"
  e2e_gone "$name" "case 3 added through gh" 40
  e2e_snap "$name" 2-removed
  e2e_stop "$name"
  e2e_pass "$name"
}

# Case 4: a comment written in ghr joins the existing pending review.
case_4() {
  local name=add
  open_pr "$name" 3
  e2e_wait "$name" 'pending review: [0-9]+ comments'
  e2e_keys "$name" c
  e2e_wait "$name" '\[add to pending review\]'
  e2e_text "$name" "[$RUN] case 4 written in ghr"
  e2e_snap "$name" 1-dialog
  e2e_keys "$name" ctrl+o
  sandbox_until "case 4 comment in the pending review" 30 has_pending_body 3 "case 4 written in ghr" ||
    e2e_fail "$name" "comment did not reach the pending review"
  [ "$(sandbox_reviews 3 PENDING)" = 1 ] || e2e_fail "$name" "expected exactly one pending review"
  e2e_wait "$name" "case 4 written in ghr" 40
  e2e_snap "$name" 2-added
  sandbox_pending_comments 3 | awk -F '\t' '/case 4 written in ghr/ { print $1 }' |
    while read -r node; do sandbox_delete_comment "$node"; done
  e2e_stop "$name"
  e2e_pass "$name"
}

# Case 5: edit, then delete, a pending comment from the diff.
case_5() {
  local name=edit-delete
  sandbox_add_pending 3 rust/src/parse.rs 7 RIGHT "[$RUN] case 5 to edit" >/dev/null
  open_pr "$name" 3
  e2e_wait "$name" "case 5 to edit" 40
  e2e_select_comment "$name" "case 5 to edit"
  e2e_keys "$name" e
  e2e_wait "$name" 'Ctrl\+O: send'
  e2e_keys "$name" end
  e2e_text "$name" " and edited"
  e2e_snap "$name" 1-editing
  e2e_keys "$name" ctrl+o
  sandbox_until "edited body on GitHub" 30 has_pending_body 3 "case 5 to edit and edited" ||
    e2e_fail "$name" "edit did not reach GitHub"
  e2e_wait "$name" "case 5 to edit and edited" 40
  e2e_select_comment "$name" "case 5 to edit and edited"
  e2e_keys "$name" x
  e2e_wait "$name" '[Dd]elete'
  e2e_snap "$name" 2-confirm
  e2e_keys "$name" y
  sandbox_until "deleted comment gone from GitHub" 30 lacks_pending_body 3 "case 5 to edit" ||
    e2e_fail "$name" "delete did not reach GitHub"
  e2e_snap "$name" 3-deleted
  e2e_stop "$name"
  e2e_pass "$name"
}

# Case 6: submit a pending review as a comment review.
case_6() {
  local name=submit
  [ "$(sandbox_reviews 2 PENDING)" = 0 ] || e2e_fail "$name" "PR 2 already has a pending review"
  sandbox_add_pending 2 rust/src/lib.rs 7 LEFT "[$RUN] case 6 to submit" >/dev/null
  open_pr "$name" 2
  e2e_wait "$name" 'pending review: 1 comment\b'
  e2e_keys "$name" s
  sleep 1
  e2e_snap "$name" 1-summary
  e2e_keys "$name" ctrl+o
  sandbox_until "review submitted" 30 no_pending_review 2 ||
    e2e_fail "$name" "review still pending"
  [ "$(sandbox_reviews 2 COMMENTED)" -ge 1 ] || e2e_fail "$name" "no submitted comment review"
  sandbox_posted_comments 2 | grep -q "case 6 to submit" || e2e_fail "$name" "comment not posted"
  e2e_wait "$name" "case 6 to submit" 40
  e2e_gone "$name" 'pending review: 1 comment\b' 40
  e2e_snap "$name" 2-submitted
  sandbox_posted_comments 2 | awk -F '\t' '/case 6 to submit/ { print $1 }' |
    while read -r node; do sandbox_delete_comment "$node"; done
  e2e_stop "$name"
  e2e_pass "$name"
}

# Case 7: discard a pending review.
case_7() {
  local name=discard
  [ "$(sandbox_reviews 4 PENDING)" = 0 ] || e2e_fail "$name" "PR 4 already has a pending review"
  sandbox_add_pending 4 rust/src/lib.rs 1 RIGHT "[$RUN] case 7 to discard" >/dev/null
  open_pr "$name" 4
  e2e_wait "$name" 'pending review: 1 comment\b'
  e2e_keys "$name" ctrl+d
  e2e_wait "$name" 'Discard pending review with 1 comment\?'
  e2e_snap "$name" 1-confirm
  e2e_keys "$name" escape
  e2e_wait "$name" 'discard cancelled'
  [ "$(sandbox_reviews 4 PENDING)" = 1 ] || e2e_fail "$name" "Esc discarded the review"
  e2e_keys "$name" ctrl+d
  e2e_wait "$name" 'Discard pending review with 1 comment\?'
  e2e_keys "$name" y
  sandbox_until "review discarded" 30 no_pending_review 4 ||
    e2e_fail "$name" "review still pending"
  e2e_gone "$name" 'case 7 to discard' 40
  e2e_snap "$name" 2-discarded
  e2e_stop "$name"
  e2e_pass "$name"
}

for n in ${E2E_CASES:-2 3 4 5 6 7}; do
  "case_$n"
done
