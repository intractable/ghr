#!/usr/bin/env bash
# Creates the three walkthrough PRs in the sandbox repository:
#   tour-1  a change with no reviews or comments, for writing a self-review in ghr;
#   tour-2  a change with a pending review already drafted, the way /prr leaves one;
#   tour-3  a change with posted review threads and a pending review that replies to one.
#
# Usage: walkthrough.sh          create what is missing, print the PR URLs
#        walkthrough.sh reset    also delete every review and comment on the three PRs, then
#                                recreate the starting state; tour 1 is replaced with a new PR
#                                when it holds a submitted review
# Run it inside the fork's dev shell, after setup.sh.
set -euo pipefail

REPO="${GHR_SANDBOX_REPO:-intractable/ghr-sandbox}"
OWNER="${REPO%%/*}"
NAME="${REPO##*/}"
WORK="${GHR_SANDBOX_WORK:-$(cd "$(dirname "$0")/../.." && pwd)/.sandbox/checkout}"
TITLE_PREFIX="[ghr-sandbox] DO NOT MERGE:"
MODE="${1:-create}"

log() { printf '%s\n' "$*" >&2; }

[ -d "$WORK/.git" ] || { log "run setup.sh first"; exit 1; }
git -C "$WORK" fetch -q origin

tour_1() {
  cat >"$WORK/rust/src/retry.rs" <<'EOF'
use std::time::Duration;

/// Delay before each retry, doubling from `base` up to `max`.
pub struct Backoff {
    base: Duration,
    max: Duration,
    attempt: u32,
}

impl Backoff {
    pub fn new(base: Duration, max: Duration) -> Self {
        Self { base, max, attempt: 0 }
    }

    pub fn next_delay(&mut self) -> Duration {
        let factor = 2u32.saturating_pow(self.attempt);
        self.attempt += 1;
        self.base.saturating_mul(factor).min(self.max)
    }

    pub fn reset(&mut self) {
        self.attempt = 0;
    }
}

pub fn retry<T, E>(attempts: u32, mut op: impl FnMut() -> Result<T, E>) -> Result<T, E> {
    let mut last = op();
    for _ in 1..attempts {
        if last.is_ok() {
            break;
        }
        last = op();
    }
    last
}
EOF
  sed -i 's/^pub mod parse;$/pub mod parse;\npub mod retry;/' "$WORK/rust/src/lib.rs"
  cat >>"$WORK/docs/README.md" <<'EOF'
- `rust/src/retry.rs`: exponential backoff and a retry helper.
EOF
}

tour_2() {
  cat >"$WORK/src/Ledger/Account.hs" <<'EOF'
module Ledger.Account
  ( Account (..)
  , AccountId (..)
  , balance
  , deposit
  , withdraw
  , overdraftLimit
  ) where

newtype AccountId = AccountId Int
  deriving (Eq, Ord, Show)

data Account = Account
  { accountId :: AccountId
  , accountOwner :: String
  , accountCents :: Integer
  , accountOverdraftCents :: Integer
  }
  deriving (Eq, Show)

balance :: Account -> Integer
balance = accountCents

overdraftLimit :: Account -> Integer
overdraftLimit account = negate (accountOverdraftCents account)

deposit :: Integer -> Account -> Account
deposit cents account = account {accountCents = accountCents account + cents}

withdraw :: Integer -> Account -> Either String Account
withdraw cents account
  | cents <= 0 = Left "withdrawal must be positive"
  | accountCents account - cents < overdraftLimit account = Left "overdraft limit exceeded"
  | otherwise = Right account {accountCents = accountCents account - cents}
EOF
  cat >"$WORK/src/Ledger/Transfer.hs" <<'EOF'
module Ledger.Transfer
  ( transfer
  , transferFeeCents
  ) where

import Ledger.Account

transferFeeCents :: Integer
transferFeeCents = 25

transfer :: Integer -> Account -> Account -> Either String (Account, Account)
transfer cents from to = do
  from' <- withdraw (cents + transferFeeCents) from
  let to' = deposit cents to
  pure (from', to')
EOF
}

tour_3() {
  cat >"$WORK/rust/src/parse.rs" <<'EOF'
#[derive(Debug, PartialEq, Eq)]
pub enum ParseError {
    MissingEquals,
    EmptyKey,
}

pub fn parse_pair(input: &str) -> Result<(String, String), ParseError> {
    let (key, value) = input.split_once('=').ok_or(ParseError::MissingEquals)?;
    let key = key.trim();
    if key.is_empty() {
        return Err(ParseError::EmptyKey);
    }
    Ok((key.to_string(), value.trim().to_string()))
}

pub fn parse_pairs(input: &str) -> Result<Vec<(String, String)>, ParseError> {
    input.lines().filter(|line| !line.trim().is_empty()).map(parse_pair).collect()
}

pub fn parse_list(input: &str) -> Vec<String> {
    input
        .split(',')
        .map(str::trim)
        .filter(|item| !item.is_empty())
        .map(str::to_string)
        .collect()
}
EOF
}

TITLES=(
  [1]="walkthrough 1, write a self-review"
  [2]="walkthrough 2, pending review drafted"
  [3]="walkthrough 3, threads and a pending review"
)

ensure_pr() {
  local n="$1" branch="tour/$1"
  if ! git -C "$WORK" rev-parse -q --verify "origin/$branch" >/dev/null; then
    log "creating branch $branch"
    git -C "$WORK" checkout -q -B "$branch" origin/main
    "tour_$n"
    git -C "$WORK" add -A
    git -C "$WORK" commit -q -m "Walkthrough $n"
    git -C "$WORK" push -q -u origin "$branch"
    git -C "$WORK" checkout -q main
  fi
  local number
  number=$(gh pr list -R "$REPO" --head "$branch" --state open --json number --jq '.[0].number // empty')
  if [ -z "$number" ]; then
    gh pr create -R "$REPO" --draft --base main --head "$branch" \
      --title "$TITLE_PREFIX ${TITLES[$n]}" \
      --body "Walkthrough PR for ghr. Never merge." >/dev/null 2>&1
    number=$(gh pr list -R "$REPO" --head "$branch" --state open --json number --jq '.[0].number')
  fi
  printf '%s' "$number"
}

# line_of N PATH TEXT: the line number of the first line containing TEXT in PATH on tour/N.
line_of() {
  git -C "$WORK" show "origin/tour/$1:$2" | grep -n -F -m 1 -- "$3" | cut -d: -f1
}
# base_line_of PATH TEXT: the same, on main.
base_line_of() {
  git -C "$WORK" show "origin/main:$1" | grep -n -F -m 1 -- "$2" | cut -d: -f1
}

pr_node() {
  gh api graphql -f query='query($o: String!, $n: String!, $p: Int!) {
      repository(owner: $o, name: $n) { pullRequest(number: $p) { id } } }' \
    -F o="$OWNER" -F n="$NAME" -F p="$1" --jq '.data.repository.pullRequest.id'
}

pending_review_node() {
  gh api graphql -f query='query($o: String!, $n: String!, $p: Int!) {
      repository(owner: $o, name: $n) { pullRequest(number: $p) {
        reviews(states: PENDING, first: 1) { nodes { id } } } } }' \
    -F o="$OWNER" -F n="$NAME" -F p="$1" --jq '.data.repository.pullRequest.reviews.nodes[0].id // empty'
}

# add_pending PR PATH LINE SIDE BODY [START_LINE]
add_pending() {
  local args=(-f pr="$(pr_node "$1")" -f path="$2" -F line="$3" -f side="$4" -f body="$5")
  local start=""
  if [ -n "${6:-}" ]; then
    args+=(-F start="$6" -f startSide="$4")
    start=', startLine: $start, startSide: $startSide'
  fi
  gh api graphql -f query="mutation(\$pr: ID!, \$path: String!, \$line: Int!, \$side: DiffSide!, \$body: String!${6:+, \$start: Int!, \$startSide: DiffSide!}) {
      addPullRequestReviewThread(input: {
        pullRequestId: \$pr, path: \$path, line: \$line, side: \$side, body: \$body$start
      }) { thread { id } } }" "${args[@]}" --jq '.data.addPullRequestReviewThread.thread.id'
}

clear_pr() {
  local pr="$1" review node
  for review in $(gh api "repos/$REPO/pulls/$pr/reviews" --jq '.[] | select(.state == "PENDING") | .id'); do
    gh api -X DELETE "repos/$REPO/pulls/$pr/reviews/$review" >/dev/null
  done
  for node in $(gh api "repos/$REPO/pulls/$pr/comments" --jq '.[].node_id'); do
    gh api graphql -f query='mutation($id: ID!) {
        deletePullRequestReviewComment(input: { id: $id }) { clientMutationId } }' \
      -f id="$node" >/dev/null 2>&1 || true
  done
  for node in $(gh api "repos/$REPO/issues/$pr/comments" --jq '.[].id'); do
    gh api -X DELETE "repos/$REPO/issues/comments/$node" >/dev/null
  done
}

has_activity() {
  [ "$(gh api "repos/$REPO/pulls/$1/reviews" --jq length)" != 0 ] ||
    [ "$(gh api "repos/$REPO/pulls/$1/comments" --jq length)" != 0 ]
}

seed_tour_2() {
  local pr="$1" f=src/Ledger/Account.hs t=src/Ledger/Transfer.hs
  add_pending "$pr" "$f" "$(line_of 2 $f 'accountOverdraftCents :: Integer')" RIGHT \
    "Every existing \`Account\` construction site now needs this field. Is there a migration story for stored accounts, or are these only built in tests today?" >/dev/null
  add_pending "$pr" "$f" "$(line_of 2 $f 'overdraftLimit account = negate')" RIGHT \
    "Storing the overdraft as a positive amount and negating it here is easy to misread at the call site. A name like \`overdraftFloor\` would say what it returns." >/dev/null
  add_pending "$pr" "$f" "$(base_line_of $f 'Left "insufficient funds"')" LEFT \
    "We lose the \"insufficient funds\" message for accounts without an overdraft. Callers that match on that string will break." >/dev/null
  add_pending "$pr" "$t" "$(line_of 2 $t 'pure (from'"'"', to'"'"')')" RIGHT \
    "The fee leaves the sender but never arrives anywhere. Should it credit a fee account, or is it intentionally burned?" \
    "$(line_of 2 $t 'from'"'"' <- withdraw')" >/dev/null
}

seed_tour_3() {
  local pr="$1" f=rust/src/parse.rs sha first
  sha=$(gh api "repos/$REPO/pulls/$pr" --jq .head.sha)
  first=$(gh api -X POST "repos/$REPO/pulls/$pr/comments" -f commit_id="$sha" -f path="$f" \
    -F line="$(line_of 3 $f 'pub enum ParseError')" -f side=RIGHT \
    -f body="Should \`ParseError\` implement \`std::error::Error\` so callers can use \`?\` with \`anyhow\`?" --jq .id)
  gh api -X POST "repos/$REPO/pulls/$pr/comments/$first/replies" \
    -f body="Good call. I will add \`Display\` and \`Error\` impls in a follow-up commit." >/dev/null
  gh api -X POST "repos/$REPO/pulls/$pr/comments" -f commit_id="$sha" -f path="$f" \
    -F line="$(line_of 3 $f 'input.lines().filter')" -f side=RIGHT \
    -f body="\`parse_pairs\` stops at the first bad line. Is that what the config loader wants, or should it collect every error?" >/dev/null
  add_pending "$pr" "$f" "$(line_of 3 $f 'let key = key.trim();')" RIGHT \
    "Keys are no longer lowercased here. Was that dropped on purpose? \`parse_pair(\"Key=1\")\` and \`parse_pair(\"key=1\")\` now differ." >/dev/null
  add_pending "$pr" "$f" "$(base_line_of $f 'Some((key.to_string(), value.trim().to_string()))')" LEFT \
    "Nit: the old \`Option\` return is gone, so the doc in README still describes \`None\` on bad input." >/dev/null
  local review thread
  review=$(pending_review_node "$pr")
  thread=$(gh api graphql -f query='query($o: String!, $n: String!, $p: Int!) {
      repository(owner: $o, name: $n) { pullRequest(number: $p) {
        reviewThreads(first: 20) { nodes { id comments(first: 1) { nodes { body state } } } } } } }' \
    -F o="$OWNER" -F n="$NAME" -F p="$pr" \
    --jq '.data.repository.pullRequest.reviewThreads.nodes[] | select(.comments.nodes[0].state != "PENDING") | select(.comments.nodes[0].body | startswith("`parse_pairs`")) | .id')
  gh api graphql -f query='mutation($review: ID!, $thread: ID!, $body: String!) {
      addPullRequestReviewThreadReply(input: {
        pullRequestReviewId: $review, pullRequestReviewThreadId: $thread, body: $body
      }) { comment { id } } }' \
    -f review="$review" -f thread="$thread" \
    -f body="Collecting every error would be friendlier for config files. Pending until I check what the loader does today." >/dev/null
}

for n in 1 2 3; do
  pr=$(ensure_pr "$n")
  if [ "$MODE" = reset ]; then
    log "resetting PR $pr"
    clear_pr "$pr"
    # A submitted review with a summary cannot be deleted, so tour 1 gets a fresh PR.
    if [ "$n" = 1 ] && [ "$(gh api "repos/$REPO/pulls/$pr/reviews" --jq length)" != 0 ]; then
      log "replacing PR $pr"
      gh pr close "$pr" -R "$REPO" --delete-branch >/dev/null 2>&1
      git -C "$WORK" fetch -q --prune origin
      pr=$(ensure_pr "$n")
    fi
  fi
  if [ "$n" != 1 ] && ! has_activity "$pr"; then
    log "seeding PR $pr"
    "seed_tour_$n" "$pr"
  fi
  printf 'tour-%s\thttps://github.com/%s/pull/%s\n' "$n" "$REPO" "$pr"
done
