#!/usr/bin/env bash
# Test suite for providers/azure.sh
# Uses mocked az CLI to avoid real Azure calls.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_ROOT/providers/azure.sh"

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

assert_contains() {
    local test_name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<< "$haystack"; then
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $test_name"
        echo "    expected to contain: $needle"
        echo "    actual: $haystack"
        FAIL=$((FAIL + 1))
    fi
}

assert_not_contains() {
    local test_name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<< "$haystack"; then
        echo "  FAIL: $test_name"
        echo "    expected not to contain: $needle"
        echo "    actual: $haystack"
        FAIL=$((FAIL + 1))
    else
        echo "  PASS: $test_name"
        PASS=$((PASS + 1))
    fi
}

# ---------------------------------------------------------------------------
# Mock az CLI: every call's argv goes to $AZ_LOG, one line per call, so the
# tests can assert which subscription each call named. `account set` fails:
# the provider must never change the user's default subscription.
# ---------------------------------------------------------------------------
AZ_LOG="$(mktemp)"
trap 'rm -f "$AZ_LOG"' EXIT
export AZ_LOG

az() {
    echo "$*" >> "$AZ_LOG"
    case "$*" in
        "account set"*)
            echo "UNEXPECTED az account set: $*" >&2
            return 1
            ;;
        "account show")
            echo '{"id":"mock-sub-id","name":"MockSubscription"}'
            ;;
        "account show --subscription BadSubscription"*)
            echo "ERROR: Subscription 'BadSubscription' not found." >&2
            return 1
            ;;
        "account show --subscription SubB --query id -o tsv")
            echo "sub-b-id"
            ;;
        "account show --subscription "*" --query id -o tsv"|"account show --query id -o tsv")
            echo "mock-sub-id"
            ;;
        "account show --subscription "*)
            echo '{"id":"mock-sub-id"}'
            ;;
        *"keyvault secret show"*"--name mock-secret"*)
            echo "mock-kv-value"
            ;;
        *"keyvault secret show"*"--name bad-secret"*)
            return 1
            ;;
        *"rest "*"--method post"*"listSecrets"*)
            echo "mock-apim-key"
            ;;
        *"apim nv show-secret"*)
            echo "mock-named-value"
            ;;
        *)
            echo "UNEXPECTED az call: $*" >&2
            return 1
            ;;
    esac
}
export -f az

# Run a command with a fresh az log; afterwards $calls holds its az calls
calls=""
run_logged() {
    : > "$AZ_LOG"
    result=$("$@" 2>/dev/null) || true
    calls=$(cat "$AZ_LOG")
}

echo "=== Azure Provider Tests ==="
echo ""

# Test 1: provider_azure_check succeeds with mock
echo "Test 1: azure check"
assert_exit_code "az check succeeds" 0 provider_azure_check

# Test 2: check subscription is read-only
echo "Test 2: check subscription"
assert_exit_code "valid subscription" 0 provider_azure_check_subscription "MockSubscription"
assert_exit_code "bad subscription" 1 provider_azure_check_subscription "BadSubscription"
err=$(provider_azure_check_subscription "BadSubscription" 2>&1 || true)
assert_contains "bad subscription is named" "Subscription 'BadSubscription' not found" "$err"
run_logged provider_azure_check_subscription "MockSubscription"
assert_eq "check uses account show --subscription" "account show --subscription MockSubscription" "$calls"

# Test 3: fetch keyvault
echo "Test 3: fetch keyvault"
run_logged provider_azure_fetch_keyvault "SubA" "my-vault" "mock-secret"
assert_eq "keyvault returns value" "mock-kv-value" "$result"
assert_eq "keyvault names the subscription" \
    "keyvault secret show --subscription SubA --vault-name my-vault --name mock-secret --query value --output tsv" "$calls"
run_logged provider_azure_fetch_keyvault "" "my-vault" "mock-secret"
assert_eq "keyvault without subscription still fetches" "mock-kv-value" "$result"
assert_not_contains "keyvault without subscription passes no flag" "--subscription" "$calls"

# Test 4: keyvault input validation
echo "Test 4: keyvault input validation"
assert_exit_code "empty vault" 1 provider_azure_fetch_keyvault "SubA" "" "mock-secret"
assert_exit_code "empty secret" 1 provider_azure_fetch_keyvault "SubA" "my-vault" ""

# Test 5: fetch APIM subscription key
echo "Test 5: fetch APIM subscription key"
run_logged provider_azure_fetch_apim_subscription "SubB" "my-rg" "my-apim" "my-sub"
assert_eq "apim sub returns key" "mock-apim-key" "$result"
assert_contains "id resolved from the named subscription" "account show --subscription SubB --query id -o tsv" "$calls"
assert_contains "REST URI uses that subscription's id" "rest --subscription SubB --method post --uri /subscriptions/sub-b-id/resourceGroups/my-rg/" "$calls"
run_logged provider_azure_fetch_apim_subscription "" "my-rg" "my-apim" "my-sub"
assert_eq "apim sub without subscription still fetches" "mock-apim-key" "$result"
assert_not_contains "apim sub without subscription passes no flag" "--subscription" "$calls"
assert_contains "apim sub without subscription uses the default id" "/subscriptions/mock-sub-id/" "$calls"

# Test 6: APIM subscription input validation
echo "Test 6: APIM subscription input validation"
assert_exit_code "empty rg" 1 provider_azure_fetch_apim_subscription "SubA" "" "my-apim" "my-sub"
assert_exit_code "empty service" 1 provider_azure_fetch_apim_subscription "SubA" "my-rg" "" "my-sub"
assert_exit_code "empty sub_id" 1 provider_azure_fetch_apim_subscription "SubA" "my-rg" "my-apim" ""
assert_exit_code "unknown subscription fails before the REST call" 1 \
    provider_azure_fetch_apim_subscription "BadSubscription" "my-rg" "my-apim" "my-sub"
run_logged provider_azure_fetch_apim_subscription "BadSubscription" "my-rg" "my-apim" "my-sub"
assert_not_contains "no REST call for an unknown subscription" "rest " "$calls"

# Test 7: fetch APIM named value
echo "Test 7: fetch APIM named value"
run_logged provider_azure_fetch_apim_named_value "SubA" "my-rg" "my-apim" "my-nv"
assert_eq "apim nv returns value" "mock-named-value" "$result"
assert_contains "apim nv names the subscription" "apim nv show-secret --subscription SubA --resource-group my-rg" "$calls"
run_logged provider_azure_fetch_apim_named_value "" "my-rg" "my-apim" "my-nv"
assert_not_contains "apim nv without subscription passes no flag" "--subscription" "$calls"

# Test 8: APIM named value input validation
echo "Test 8: APIM named value input validation"
assert_exit_code "empty rg" 1 provider_azure_fetch_apim_named_value "SubA" "" "my-apim" "my-nv"
assert_exit_code "empty service" 1 provider_azure_fetch_apim_named_value "SubA" "my-rg" "" "my-nv"
assert_exit_code "empty nv_id" 1 provider_azure_fetch_apim_named_value "SubA" "my-rg" "my-apim" ""

# Test 9: fetch dispatcher
echo "Test 9: fetch dispatcher"
result=$(provider_azure_fetch keyvault "SubA" "my-vault" "mock-secret")
assert_eq "dispatch keyvault" "mock-kv-value" "$result"
result=$(provider_azure_fetch apim-subscription "SubA" "my-rg" "my-apim" "my-sub")
assert_eq "dispatch apim-subscription" "mock-apim-key" "$result"
result=$(provider_azure_fetch apim-named-value "" "my-rg" "my-apim" "my-nv")
assert_eq "dispatch apim-named-value" "mock-named-value" "$result"

# Test 10: unknown source type
echo "Test 10: unknown source type"
assert_exit_code "unknown source" 1 provider_azure_fetch "unknown-source" "SubA" "arg1" "arg2"

# Test 11: check subscription input validation
echo "Test 11: check subscription empty"
assert_exit_code "empty subscription" 1 provider_azure_check_subscription ""

# Test 12: nothing in this suite changed the default subscription
echo "Test 12: no az account set"
: > "$AZ_LOG"
provider_azure_check_subscription "MockSubscription" >/dev/null 2>&1 || true
provider_azure_fetch keyvault "SubA" "my-vault" "mock-secret" >/dev/null 2>&1 || true
provider_azure_fetch apim-subscription "SubB" "my-rg" "my-apim" "my-sub" >/dev/null 2>&1 || true
provider_azure_fetch apim-named-value "SubA" "my-rg" "my-apim" "my-nv" >/dev/null 2>&1 || true
all_calls=$(cat "$AZ_LOG")
assert_not_contains "no call runs az account set" "account set" "$all_calls"
assert_eq "every call named a subscription" "" "$(grep -v -- '--subscription' "$AZ_LOG" || true)"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="

if [[ "$FAIL" -gt 0 ]]; then
    exit 1
fi
