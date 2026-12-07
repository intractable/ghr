#!/usr/bin/env bash
# Creates the private sandbox repository and one draft PR per diff case.
# Rerunning reuses the repository, branches and PRs that already exist.
set -euo pipefail

REPO="${GHR_SANDBOX_REPO:-intractable/ghr-sandbox}"
WORK="${GHR_SANDBOX_WORK:-$(cd "$(dirname "$0")/../.." && pwd)/.sandbox/checkout}"
TITLE_PREFIX="[ghr-sandbox] DO NOT MERGE:"

log() { printf '%s\n' "$*" >&2; }

ensure_repo() {
  if ! gh repo view "$REPO" --json name >/dev/null 2>&1; then
    log "creating $REPO"
    gh repo create "$REPO" --private --description "Fixtures for ghr tests. Nothing here is meant to merge."
  fi
  if [ ! -d "$WORK/.git" ]; then
    mkdir -p "$(dirname "$WORK")"
    git clone -q "git@github.com:$REPO.git" "$WORK" 2>/dev/null || {
      mkdir -p "$WORK"
      git -C "$WORK" init -q -b main
      git -C "$WORK" remote add origin "git@github.com:$REPO.git"
    }
  fi
  git -C "$WORK" fetch -q origin || true
}

seed_main() {
  if git -C "$WORK" rev-parse -q --verify origin/main >/dev/null; then
    git -C "$WORK" checkout -q -B main origin/main
    return
  fi
  log "seeding main"
  git -C "$WORK" checkout -q -B main
  mkdir -p "$WORK/src/Ledger" "$WORK/rust/src" "$WORK/docs"

  cat >"$WORK/src/Ledger/Account.hs" <<'EOF'
module Ledger.Account
  ( Account (..)
  , AccountId (..)
  , balance
  , deposit
  , withdraw
  ) where

newtype AccountId = AccountId Int
  deriving (Eq, Ord, Show)

data Account = Account
  { accountId :: AccountId
  , accountOwner :: String
  , accountCents :: Integer
  }
  deriving (Eq, Show)

balance :: Account -> Integer
balance = accountCents

deposit :: Integer -> Account -> Account
deposit cents account = account {accountCents = accountCents account + cents}

withdraw :: Integer -> Account -> Either String Account
withdraw cents account
  | cents <= 0 = Left "withdrawal must be positive"
  | cents > accountCents account = Left "insufficient funds"
  | otherwise = Right account {accountCents = accountCents account - cents}
EOF

  cat >"$WORK/src/Ledger/Transfer.hs" <<'EOF'
module Ledger.Transfer
  ( transfer
  ) where

import Ledger.Account

transfer :: Integer -> Account -> Account -> Either String (Account, Account)
transfer cents from to = do
  from' <- withdraw cents from
  let to' = deposit cents to
  pure (from', to')
EOF

  cat >"$WORK/rust/src/lib.rs" <<'EOF'
pub mod parse;

pub fn add(left: u64, right: u64) -> u64 {
    left + right
}

pub fn clamp_percent(value: i64) -> u8 {
    value.clamp(0, 100) as u8
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adds() {
        assert_eq!(add(2, 2), 4);
    }

    #[test]
    fn clamps() {
        assert_eq!(clamp_percent(-5), 0);
        assert_eq!(clamp_percent(500), 100);
    }
}
EOF

  cat >"$WORK/rust/src/parse.rs" <<'EOF'
pub fn parse_pair(input: &str) -> Option<(String, String)> {
    let (key, value) = input.split_once('=')?;
    let key = key.trim();
    if key.is_empty() {
        return None;
    }
    Some((key.to_string(), value.trim().to_string()))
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

  cat >"$WORK/docs/README.md" <<'EOF'
# ghr sandbox

Fixture repository for ghr tests. Every pull request here is a draft that is never merged.

## Layout

- `src/Ledger`: a small Haskell ledger.
- `rust/src`: a small Rust library.
- `docs/long.txt`: a long file for large diffs.
EOF

  for i in $(seq 1 400); do
    printf 'line %03d: the quick brown fox jumps over the lazy dog\n' "$i"
  done >"$WORK/docs/long.txt"

  git -C "$WORK" add -A
  git -C "$WORK" commit -q -m "Seed sandbox fixtures"
  git -C "$WORK" push -q -u origin main
  git -C "$WORK" fetch -q origin
}

# case_<name> edits the checkout on top of main. The script runs in the fork's dev shell, so
# sed and awk are the GNU versions.
case_additions() {
  cat >>"$WORK/src/Ledger/Account.hs" <<'EOF'

-- | Interest in basis points, rounded down.
accrue :: Integer -> Account -> Account
accrue basisPoints account =
  account {accountCents = accountCents account + accountCents account * basisPoints `div` 10000}
EOF
}

case_deletions() {
  cat >"$WORK/rust/src/lib.rs" <<'EOF2'
pub mod parse;

pub fn add(left: u64, right: u64) -> u64 {
    left + right
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adds() {
        assert_eq!(add(2, 2), 4);
    }
}
EOF2
}

case_mixed() {
  sed -i 's/Left "insufficient funds"/Left ("insufficient funds in " <> show (accountId account))/' \
    "$WORK/src/Ledger/Account.hs"
  sed -i 's/^balance = accountCents$/balance account = max 0 (accountCents account)/' \
    "$WORK/src/Ledger/Account.hs"
  cat >"$WORK/src/Ledger/Transfer.hs" <<'EOF2'
module Ledger.Transfer
  ( transfer
  ) where

import Ledger.Account

transfer :: Integer -> Account -> Account -> Either String (Account, Account)
transfer cents from to
  | accountId from == accountId to = Left "cannot transfer to the same account"
  | otherwise = do
      from' <- withdraw cents from
      let to' = deposit cents to
      pure (from', to')
EOF2
  cat >"$WORK/rust/src/parse.rs" <<'EOF2'
pub fn parse_pair(input: &str) -> Option<(String, String)> {
    let (key, value) = input.split_once('=')?;
    let key = key.trim().to_ascii_lowercase();
    if key.is_empty() || key.contains(' ') {
        return None;
    }
    Some((key, value.trim().to_string()))
}

pub fn parse_list(input: &str) -> Vec<String> {
    input
        .split(',')
        .map(str::trim)
        .filter(|item| !item.is_empty())
        .map(str::to_string)
        .collect()
}
EOF2
}

case_rename() {
  git -C "$WORK" mv rust/src/parse.rs rust/src/parsing.rs
  sed -i 's/^pub mod parse;/pub mod parsing;/' "$WORK/rust/src/lib.rs"
  sed -i "s/\.split(',')/.split([',', ';'])/" "$WORK/rust/src/parsing.rs"
}

case_large() {
  awk '{
    if (NR % 7 == 0) { }
    else if (NR % 3 == 0) { sub(/lazy dog/, "sleepy cat"); print }
    else print
    if (NR % 50 == 0) printf "inserted after line %03d\n", NR
  }' "$WORK/docs/long.txt" >"$WORK/docs/long.txt.new"
  mv "$WORK/docs/long.txt.new" "$WORK/docs/long.txt"
}

case_whitespace() {
  sed -i 's/^  /    /' "$WORK/src/Ledger/Transfer.hs"
}

CASES=(additions deletions mixed rename large whitespace)

ensure_case() {
  local name="$1" branch="sandbox/$1"
  if ! git -C "$WORK" rev-parse -q --verify "origin/$branch" >/dev/null; then
    log "creating branch $branch"
    git -C "$WORK" checkout -q -B "$branch" origin/main
    "case_$name"
    git -C "$WORK" add -A
    git -C "$WORK" commit -q -m "Sandbox case: $name"
    git -C "$WORK" push -q -u origin "$branch"
    git -C "$WORK" checkout -q main
  fi
  local number
  number=$(gh pr list -R "$REPO" --head "$branch" --state open --json number --jq '.[0].number // empty')
  if [ -z "$number" ]; then
    log "opening draft PR for $branch"
    gh pr create -R "$REPO" --draft --base main --head "$branch" \
      --title "$TITLE_PREFIX $name" \
      --body "Fixture for ghr tests ($name diff). Never merge." >/dev/null
    number=$(gh pr list -R "$REPO" --head "$branch" --state open --json number --jq '.[0].number')
  fi
  printf '%s\t%s\n' "$name" "https://github.com/$REPO/pull/$number"
}

ensure_repo
seed_main
for name in "${CASES[@]}"; do
  ensure_case "$name"
done
