# gh helpers for end-to-end cases against the sandbox repository. Source after lib.sh.

SANDBOX_REPO="${GHR_SANDBOX_REPO:-intractable/ghr-sandbox}"
SANDBOX_OWNER="${SANDBOX_REPO%%/*}"
SANDBOX_NAME="${SANDBOX_REPO##*/}"

sandbox_url() { printf 'https://github.com/%s/pull/%s' "$SANDBOX_REPO" "$1"; }

sandbox_pr_node() {
  gh api graphql -f query='query($o: String!, $n: String!, $p: Int!) {
      repository(owner: $o, name: $n) { pullRequest(number: $p) { id } } }' \
    -F o="$SANDBOX_OWNER" -F n="$SANDBOX_NAME" -F p="$1" --jq '.data.repository.pullRequest.id'
}

# sandbox_add_pending PR PATH LINE SIDE BODY: prints the new comment's node id.
sandbox_add_pending() {
  gh api graphql -f query='mutation($pr: ID!, $path: String!, $line: Int!, $side: DiffSide!, $body: String!) {
      addPullRequestReviewThread(input: {
        pullRequestId: $pr, path: $path, line: $line, side: $side, body: $body
      }) { thread { comments(first: 1) { nodes { id } } } } }' \
    -f pr="$(sandbox_pr_node "$1")" -f path="$2" -F line="$3" -f side="$4" -f body="$5" \
    --jq '.data.addPullRequestReviewThread.thread.comments.nodes[0].id'
}

sandbox_delete_comment() {
  gh api graphql -f query='mutation($id: ID!) {
      deletePullRequestReviewComment(input: { id: $id }) { clientMutationId } }' \
    -f id="$1" >/dev/null
}

# sandbox_pending_comments PR: one line per pending comment, "<node id>\t<body>".
sandbox_pending_comments() {
  gh api graphql -f query='query($o: String!, $n: String!, $p: Int!) {
      repository(owner: $o, name: $n) { pullRequest(number: $p) {
        reviews(states: PENDING, first: 1) { nodes { comments(first: 100) { nodes { id body } } } }
      } } }' \
    -F o="$SANDBOX_OWNER" -F n="$SANDBOX_NAME" -F p="$1" \
    --jq '.data.repository.pullRequest.reviews.nodes[0].comments.nodes[]? | "\(.id)\t\(.body)"'
}

# sandbox_reviews PR STATE: the number of the viewer's reviews in STATE.
sandbox_reviews() {
  gh api "repos/$SANDBOX_REPO/pulls/$1/reviews" --jq "[.[] | select(.state == \"$2\")] | length"
}

# sandbox_posted_comments PR: one line per posted review comment, "<node id>\t<body>".
sandbox_posted_comments() {
  gh api "repos/$SANDBOX_REPO/pulls/$1/comments" --jq '.[] | "\(.node_id)\t\(.body)"'
}

# sandbox_until DESCRIPTION TIMEOUT COMMAND...: poll until COMMAND succeeds.
sandbox_until() {
  local description="$1" timeout="$2" start
  shift 2
  start=$(date +%s)
  until "$@"; do
    if [ $(($(date +%s) - start)) -ge "$timeout" ]; then
      printf 'FAIL: timed out after %ss waiting for %s\n' "$timeout" "$description" >&2
      return 1
    fi
    sleep 2
  done
}
