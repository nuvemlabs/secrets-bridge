#!/usr/bin/env bash
# Test suite for providers/bitwarden.sh: the vault check waits for dotfiles'
# bw-unlock on a locked vault instead of asking for a per-shell BW_SESSION.
# bw and bw-unlock are stubs on a PATH built here, so the real bw-unlock
# (on PATH on Daniel's machine) never runs and no vault is touched.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_ROOT/providers/bitwarden.sh"

PASS=0
FAIL=0

assert_eq() {
    local test_name="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $test_name"
        echo "    expected: $expected"
        echo "    actual:   $actual"
        FAIL=$((FAIL + 1))
    fi
}

assert_contains() {
    local test_name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<< "$haystack"; then
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $test_name"
        echo "    expected to contain: $needle"
        echo "    actual output: $haystack"
        FAIL=$((FAIL + 1))
    fi
}

assert_not_contains() {
    local test_name="$1" needle="$2" haystack="$3"
    if ! grep -qF -- "$needle" <<< "$haystack"; then
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $test_name"
        echo "    expected NOT to contain: $needle"
        echo "    actual output: $haystack"
        FAIL=$((FAIL + 1))
    fi
}

# ---------------------------------------------------------------------------
#   Stubs and PATHs
# ---------------------------------------------------------------------------
# BASE_BIN holds only the real tools the provider and stubs need. BW_BIN adds
# the bw stub; UNLOCK_BIN adds a bw-unlock stub. The PATH given to the check
# is built from these alone, never the caller's PATH.
STUB_ROOT="$(mktemp -d)"
trap 'rm -rf "$STUB_ROOT"' EXIT
BASE_BIN="$STUB_ROOT/base"
BW_BIN="$STUB_ROOT/bw"
UNLOCK_BIN="$STUB_ROOT/unlock"
mkdir -p "$BASE_BIN" "$BW_BIN" "$UNLOCK_BIN"
for tool in bash python3 cat touch; do
    ln -s "$(command -v "$tool")" "$BASE_BIN/$tool"
done

# State the stubs share:
#   STATUS_FILE   status `bw status` reports until UNLOCKED_FILE exists
#   UNLOCKED_FILE created when the stub bw-unlock "sees" Daniel unlock
#   CALLS_FILE    one line per bw-unlock call, with its arguments
#   UNLOCK_RESULT ok = the unlock arrives; timeout = bw-unlock --wait gives up
export STATUS_FILE="$STUB_ROOT/status"
export UNLOCKED_FILE="$STUB_ROOT/unlocked"
export CALLS_FILE="$STUB_ROOT/calls"
export UNLOCK_RESULT=ok

cat > "$BW_BIN/bw" <<'STUB'
#!/usr/bin/env bash
if [[ "$*" == status ]]; then
    if [[ -e "$UNLOCKED_FILE" ]]; then
        status=unlocked
    else
        status=$(cat "$STATUS_FILE")
    fi
    printf '{"serverUrl":null,"status":"%s"}\n' "$status"
    exit 0
fi
echo "unexpected bw call: $*" >&2
exit 2
STUB

cat > "$UNLOCK_BIN/bw-unlock" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS_FILE"
if [[ "$UNLOCK_RESULT" == ok ]]; then
    touch "$UNLOCKED_FILE"
    exit 0
fi
echo "bw-unlock: still locked after waiting" >&2
exit 1
STUB
chmod +x "$BW_BIN/bw" "$UNLOCK_BIN/bw-unlock"

WITH_UNLOCK="$UNLOCK_BIN:$BW_BIN:$BASE_BIN"
WITHOUT_UNLOCK="$BW_BIN:$BASE_BIN"

# run_check <status> <PATH> [unlock result]: resets the stub state, runs the
# check under that PATH and sets RC, ERR and CALLS.
run_check() {
    printf '%s' "$1" > "$STATUS_FILE"
    rm -f "$UNLOCKED_FILE"
    : > "$CALLS_FILE"
    UNLOCK_RESULT="${3:-ok}"
    RC=0
    ERR=$(PATH="$2" provider_bitwarden_check 2>&1) || RC=$?
    CALLS=$(cat "$CALLS_FILE")
}

# ---------------------------------------------------------------------------
echo "=== stub PATH has no real bw-unlock ==="
assert_eq "fallback PATH finds no bw-unlock" "absent" \
    "$(PATH="$WITHOUT_UNLOCK" command -v bw-unlock &>/dev/null && echo present || echo absent)"
assert_eq "helper PATH finds the stub" "$UNLOCK_BIN/bw-unlock" \
    "$(PATH="$WITH_UNLOCK" command -v bw-unlock)"

echo "=== unlocked: no wait ==="
run_check unlocked "$WITH_UNLOCK"
assert_eq "check passes" "0" "$RC"
assert_eq "bw-unlock not called" "" "$CALLS"
assert_eq "silent" "" "$ERR"

echo "=== locked, bw-unlock present, unlock arrives ==="
run_check locked "$WITH_UNLOCK" ok
assert_eq "check passes after the wait" "0" "$RC"
assert_eq "waits with bw-unlock --wait" "--wait" "$CALLS"
assert_eq "no error" "" "$ERR"

echo "=== locked, bw-unlock present, wait times out ==="
run_check locked "$WITH_UNLOCK" timeout
assert_eq "check fails" "1" "$RC"
assert_eq "waited once" "--wait" "$CALLS"
assert_contains "names bw-unlock" "Run: bw-unlock (once, in any terminal)" "$ERR"
assert_contains "says the vault is locked" "Bitwarden vault is locked" "$ERR"
assert_not_contains "no per-shell export hint" "BW_SESSION" "$ERR"

echo "=== locked, no bw-unlock: fallback hint ==="
run_check locked "$WITHOUT_UNLOCK"
assert_eq "check fails" "1" "$RC"
assert_contains "keeps the export line" "Run: export BW_SESSION=\"\$(bw unlock --raw)\"" "$ERR"
assert_not_contains "does not name bw-unlock" "bw-unlock (once" "$ERR"

echo "=== unauthenticated: fail at once ==="
run_check unauthenticated "$WITH_UNLOCK"
assert_eq "check fails" "1" "$RC"
assert_eq "no wait" "" "$CALLS"
assert_contains "says logged out" "Bitwarden vault is unauthenticated" "$ERR"

echo "=== unavailable (bw status prints nothing): fail at once ==="
run_check "" "$WITH_UNLOCK"
assert_eq "check fails" "1" "$RC"
assert_eq "no wait" "" "$CALLS"
assert_contains "says unavailable" "Bitwarden vault is unavailable" "$ERR"

echo "=== no bw CLI ==="
RC=0
ERR=$(PATH="$UNLOCK_BIN:$BASE_BIN" provider_bitwarden_check 2>&1) || RC=$?
assert_eq "check fails" "1" "$RC"
assert_contains "says bw is missing" "Bitwarden CLI (bw) is not installed" "$ERR"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
