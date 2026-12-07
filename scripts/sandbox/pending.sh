#!/usr/bin/env bash
# Adds a pending review to the sandbox "mixed" PR the way /prr does: one REST call that creates
# the review with its inline comments and no event. Then adds a file-level comment through
# GraphQL, which the REST review endpoint cannot create.
#
# With a pending review already present, prints its id and changes nothing.
#
# Usage: pending.sh [pr-number]   (default: the open PR for sandbox/mixed)
set -euo pipefail

REPO="${GHR_SANDBOX_REPO:-intractable/ghr-sandbox}"
OWNER="${REPO%%/*}"
NAME="${REPO##*/}"
PR="${1:-$(gh pr list -R "$REPO" --head sandbox/mixed --state open --json number --jq '.[0].number')}"

pending_review() {
  gh api graphql \
    -f query='query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          reviews(states: PENDING, first: 1) { nodes { id databaseId } }
        }
      }
    }' \
    -F owner="$OWNER" -F name="$NAME" -F number="$PR" \
    --jq '.data.repository.pullRequest.reviews.nodes[0] // empty | "\(.databaseId) \(.id)"'
}

existing=$(pending_review)
if [ -n "$existing" ]; then
  printf 'pending review exists: %s\n' "$existing"
  exit 0
fi

gh api -X POST "repos/$REPO/pulls/$PR/reviews" --input - >/dev/null <<'EOF'
{
  "body": "[fixture] pending review summary",
  "comments": [
    {
      "path": "src/Ledger/Account.hs",
      "line": 28,
      "side": "RIGHT",
      "body": "[fixture] RIGHT single line: the account id belongs in a structured error."
    },
    {
      "path": "src/Ledger/Account.hs",
      "line": 20,
      "side": "LEFT",
      "body": "[fixture] LEFT single line: the old balance could go negative."
    },
    {
      "path": "src/Ledger/Transfer.hs",
      "start_line": 8,
      "start_side": "RIGHT",
      "line": 10,
      "side": "RIGHT",
      "body": "[fixture] RIGHT range 8-10: the same-account guard."
    },
    {
      "path": "rust/src/parse.rs",
      "start_line": 3,
      "start_side": "LEFT",
      "line": 4,
      "side": "LEFT",
      "body": "[fixture] LEFT range 3-4: the old key handling."
    }
  ]
}
EOF

read -r _ review_node < <(pending_review)
gh api graphql \
  -f query='mutation($review: ID!, $path: String!, $body: String!) {
    addPullRequestReviewThread(input: {
      pullRequestReviewId: $review, path: $path, body: $body, subjectType: FILE
    }) { thread { id } }
  }' \
  -f review="$review_node" -f path="rust/src/parse.rs" \
  -f body="[fixture] FILE level: this module needs tests." >/dev/null

printf 'pending review created: %s\n' "$(pending_review)"
