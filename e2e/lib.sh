# Rex driver for ghr end-to-end runs. Source it from a case script.
#
# Each case runs ghr in its own background window in the Rex session $E2E_SESSION, in a block
# labelled ghr-e2e-<case>, so it never takes focus or resizes another pane. A window nobody
# views has no owning client, so the terminal size can be set exactly.
#
# Required: GHR_BIN, the ghr binary under test.

E2E_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
E2E_SESSION="${E2E_SESSION:-ghr-lab}"
E2E_CAPTURES="${E2E_CAPTURES:-$E2E_ROOT/captures}"
E2E_STATE="${E2E_STATE:-$E2E_ROOT/../.ghr-test}"
E2E_TIMEOUT="${E2E_TIMEOUT:-30}"

e2e_block() { printf 'ghr-e2e-%s' "$1"; }

e2e_fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  e2e_snap "$1" failure || true
  e2e_stop "$1" || true
  exit 1
}

# e2e_home CASE: a fresh state directory for the case, with config.toml from stdin.
e2e_home() {
  local home="$E2E_STATE/$1"
  rm -rf "$home"
  mkdir -p "$home"
  cat >"$home/config.toml"
  printf '%s' "$home"
}

# e2e_start CASE HOME COLUMNS ROWS ARGS...: run ghr with GHR_HOME=HOME at COLUMNS x ROWS.
e2e_start() {
  local name="$1" home="$2" columns="$3" rows="$4"
  shift 4
  local block
  block=$(e2e_block "$name")
  rex block close "$block" >/dev/null 2>&1 || true
  rex run -s "$E2E_SESSION" --label "$block" --focus=false --shell=none \
    --env "GHR_HOME=$home" -- "$GHR_BIN" "$@" >/dev/null
  e2e_resize "$name" "$columns" "$rows"
}

e2e_resize() {
  rex block call -b "$(e2e_block "$1")" resize "{\"columns\":$2,\"rows\":$3}" >/dev/null
}

e2e_screen() { rex capture -b "$(e2e_block "$1")"; }

# e2e_wait CASE PATTERN [TIMEOUT]: poll the screen until an extended regex matches.
e2e_wait() {
  local name="$1" pattern="$2" timeout="${3:-$E2E_TIMEOUT}" start
  start=$(date +%s)
  while ! e2e_screen "$name" | grep -E -q -- "$pattern"; do
    if [ $(($(date +%s) - start)) -ge "$timeout" ]; then
      e2e_fail "$name" "timed out after ${timeout}s waiting for /$pattern/"
    fi
    sleep 0.5
  done
}

# e2e_absent CASE PATTERN: fail if the screen matches.
e2e_absent() {
  if e2e_screen "$1" | grep -E -q -- "$2"; then
    e2e_fail "$1" "unexpected /$2/"
  fi
}

e2e_keys() {
  local name="$1"
  shift
  rex send-key -b "$(e2e_block "$name")" "$@"
}

e2e_text() { rex send -b "$(e2e_block "$1")" "$2"; }

e2e_snap() {
  mkdir -p "$E2E_CAPTURES"
  e2e_screen "$1" >"$E2E_CAPTURES/$1-$2.txt"
}

e2e_stop() { rex block close "$(e2e_block "$1")" >/dev/null 2>&1 || true; }

e2e_pass() { printf 'PASS %s\n' "$1"; }

# e2e_after CASE ANCHOR TARGET [LINES]: TARGET matches within LINES lines after the first line
# matching ANCHOR. Checks that an inline comment sits under the diff line it belongs to.
e2e_after() {
  local name="$1" anchor="$2" target="$3" lines="${4:-4}" screen at
  screen=$(e2e_screen "$name")
  at=$(printf '%s\n' "$screen" | grep -n -E -m 1 -- "$anchor" | cut -d: -f1 || true)
  [ -n "$at" ] || e2e_fail "$name" "no line matches /$anchor/"
  if ! printf '%s\n' "$screen" | sed -n "$((at + 1)),$((at + lines))p" | grep -E -q -- "$target"; then
    e2e_fail "$name" "/$target/ is not within $lines lines after /$anchor/"
  fi
}

# e2e_select_comment CASE BODY: press n until the selected comment (marked with the selection
# arrow) is the one whose body matches BODY. A selected review comment in Conversation shows its
# diff hunk above the body, so the search runs from the arrow to the next comment header, whose
# action links include "open".
e2e_select_comment() {
  local name="$1" tries
  for tries in $(seq 1 16); do
    if e2e_screen "$name" | E2E_BODY="$2" awk '
        /▸/ { inside = 1; stop = NR + 14; next }
        inside && /  open  / { inside = 0 }
        inside && NR <= stop && $0 ~ ENVIRON["E2E_BODY"] { ok = 1 }
        END { exit ok ? 0 : 1 }'; then
      return 0
    fi
    e2e_keys "$name" n
    sleep 0.5
  done
  e2e_fail "$name" "could not select the comment /$2/"
}

# e2e_gone CASE PATTERN [TIMEOUT]: poll the screen until the extended regex no longer matches.
e2e_gone() {
  local name="$1" pattern="$2" timeout="${3:-$E2E_TIMEOUT}" start
  start=$(date +%s)
  while e2e_screen "$name" | grep -E -q -- "$pattern"; do
    if [ $(($(date +%s) - start)) -ge "$timeout" ]; then
      e2e_fail "$name" "still showing /$pattern/ after ${timeout}s"
    fi
    sleep 0.5
  done
}
