#!/usr/bin/env bash
# Test suite for secrets-bridge.sh CLI
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CLI="$REPO_ROOT/secrets-bridge.sh"
MANIFEST="$REPO_ROOT/tests/fixtures/sample-manifest.yml"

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
    if echo "$haystack" | grep -qF "$needle"; then
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $test_name"
        echo "    expected to contain: $needle"
        echo "    actual output: $haystack"
        FAIL=$((FAIL + 1))
    fi
}

assert_exit_code() {
    local test_name="$1" expected_code="$2"
    shift 2
    local actual_code=0
    "$@" >/dev/null 2>&1 || actual_code=$?
    if [[ "$expected_code" == "$actual_code" ]]; then
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $test_name"
        echo "    expected exit code: $expected_code"
        echo "    actual exit code:   $actual_code"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== CLI Tests ==="
echo ""

# Test 1: --version prints version
echo "Test 1: --version"
result=$(bash "$CLI" --version 2>&1)
assert_contains "version string" "secrets-bridge v1.1.1" "$result"

# Test 2: --help prints usage
echo "Test 2: --help"
result=$(bash "$CLI" --help 2>&1)
assert_contains "help shows usage" "Usage:" "$result"
assert_contains "help shows commands" "validate" "$result"
assert_contains "help shows plan" "plan" "$result"
assert_contains "help shows fetch" "fetch" "$result"
assert_contains "help shows sync" "sync" "$result"

# Test 3: no args prints usage
echo "Test 3: no args"
result=$(bash "$CLI" 2>&1)
assert_contains "no args shows usage" "Usage:" "$result"

# Test 4: validate with valid fixture manifest
echo "Test 4: validate with fixture manifest"
result=$(bash "$CLI" --manifest "$MANIFEST" validate 2>&1)
assert_contains "validate shows project" "td-postman" "$result"
assert_contains "validate shows provider" "azure" "$result"
assert_contains "validate shows valid" "Manifest is valid" "$result"
assert_contains "validate shows env" "sit:" "$result"

# Test 5: validate with no manifest file
echo "Test 5: validate with no manifest"
# Run from /tmp where no manifest exists
actual_code=0
(cd /tmp && bash "$CLI" validate) >/dev/null 2>&1 || actual_code=$?
assert_eq "no manifest exits 1" "1" "$actual_code"

# Test 6: plan with fixture manifest (mock az check by just testing output format)
echo "Test 6: plan sit with fixture"
result=$(bash "$CLI" --manifest "$MANIFEST" plan sit 2>&1)
assert_contains "plan shows project" "td-postman" "$result"
assert_contains "plan shows env" "sit" "$result"
assert_contains "plan shows NAME header" "NAME" "$result"
assert_contains "plan shows SOURCE header" "SOURCE" "$result"
assert_contains "plan shows keyvault secret" "client_secret_td" "$result"
assert_contains "plan shows static" "baseurl" "$result"

# Test 7: plan shows azure_subscription override for APIM entries
echo "Test 7: plan shows subscription override"
result=$(bash "$CLI" --manifest "$MANIFEST" plan sit 2>&1)
assert_contains "plan shows subscription override" "[INZ_PaaS_SHARED_SIT]" "$result"

# Test 8: unknown command returns exit 1
echo "Test 8: unknown command"
assert_exit_code "unknown command exits 1" 1 bash "$CLI" --manifest "$MANIFEST" notacommand

# Test 9: --manifest with nonexistent file
echo "Test 9: --manifest with bad path"
assert_exit_code "bad manifest path" 1 bash "$CLI" --manifest "/tmp/nonexistent-manifest.yml" validate

# Test 10: plan without env arg
echo "Test 10: plan without env"
assert_exit_code "plan no env" 1 bash "$CLI" --manifest "$MANIFEST" plan

# Test 11: generate never runs a manifest secret name as shell. A stub
# secrets library answers every read, so no real keychain is touched.
echo "Test 11: secret name with \$(...) is not executed by generate"
INJECT_DIR="$(mktemp -d)"
cat > "$INJECT_DIR/secrets.sh" <<'STUB'
secret() { printf 'value-for-%s' "$1"; }
STUB
cat > "$INJECT_DIR/manifest.yml" <<YAML
project: injection-test
environments:
  dev:
    secrets:
      - name: 'pwn\$(touch $INJECT_DIR/PWNED)'
        value: static
    outputs:
      - format: dotenv
        file: $INJECT_DIR/.env.dev
YAML
inject_rc=0
(cd "$INJECT_DIR" && SECRETS_LIB_PATH="$INJECT_DIR/secrets.sh" bash "$CLI" --manifest "$INJECT_DIR/manifest.yml" generate dev >/dev/null 2>&1) || inject_rc=$?
assert_eq "generate succeeds" "0" "$inject_rc"
assert_eq "command in secret name not executed" "absent" "$([[ -e "$INJECT_DIR/PWNED" ]] && echo present || echo absent)"
assert_contains "name reaches the keychain read verbatim" "value-for-pwn\$(touch $INJECT_DIR/PWNED)" "$(cat "$INJECT_DIR/.env.dev" 2>/dev/null)"
rm -rf "$INJECT_DIR"

# Test 12: status never runs a manifest secret name as shell either. The
# quote in the name would close a single-quoted shell string. Same stub
# library; HOME points at an empty dir so no real secrets library or
# keychain can answer instead of the stub.
echo "Test 12: secret name with \$(...) is not executed by status"
INJECT_DIR="$(mktemp -d)"
cat > "$INJECT_DIR/secrets.sh" <<'STUB'
secret() { [[ "$1" == "present" ]] && printf 'value-for-%s' "$1"; }
STUB
cat > "$INJECT_DIR/manifest.yml" <<YAML
project: injection-test
environments:
  dev:
    secrets:
      - name: "pwn'\$(touch $INJECT_DIR/PWNED)'"
        value: static
      - name: present
        value: static
YAML
mkdir "$INJECT_DIR/home"
status_rc=0
status_out=$(cd "$INJECT_DIR" && HOME="$INJECT_DIR/home" SECRETS_LIB_PATH="$INJECT_DIR/secrets.sh" bash "$CLI" --manifest "$INJECT_DIR/manifest.yml" status dev 2>&1) || status_rc=$?
assert_eq "status succeeds" "0" "$status_rc"
assert_eq "command in secret name not executed" "absent" "$([[ -e "$INJECT_DIR/PWNED" ]] && echo present || echo absent)"
assert_contains "injected name is reported missing" "1 cached, 1 missing" "$status_out"
rm -rf "$INJECT_DIR"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="

if [[ "$FAIL" -gt 0 ]]; then
    exit 1
fi
