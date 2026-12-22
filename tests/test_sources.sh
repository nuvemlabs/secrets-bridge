#!/usr/bin/env bash
# Test suite for multi-source fetching: wallet, bitwarden, keyvault fallback
# chains and the --source filter. az, bw and secret-tool are mocked, so the
# real OS wallet and cloud accounts are never touched.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CLI="$REPO_ROOT/secrets-bridge.sh"
MANIFEST="$REPO_ROOT/tests/fixtures/sources-manifest.yml"

# The secrets library prefers macOS Keychain / Windows Credential Manager over
# secret-tool, so the mock below would not intercept: skip rather than write
# into a real wallet.
# Mirrors the library's backend detection: pwsh only means Credential Manager on Windows
if [[ "$OSTYPE" == darwin* || "$OSTYPE" == msys* || "$OSTYPE" == cygwin* ]] || command -v powershell.exe &>/dev/null; then
    echo "SKIP: test_sources.sh needs the libsecret backend (Linux) to mock the wallet"
    exit 0
fi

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

# ---------------------------------------------------------------------------
#   Mocks: secret-tool (file-backed), az, bw
# ---------------------------------------------------------------------------

MOCK_DIR="$(mktemp -d)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$MOCK_DIR" "$WORK_DIR"' EXIT
export MOCK_STORE="$MOCK_DIR/store"
: > "$MOCK_STORE"

cat > "$MOCK_DIR/secret-tool" <<'MOCK'
#!/usr/bin/env bash
# Minimal secret-tool: lines of "service<TAB>key<TAB>value" in $MOCK_STORE
cmd="$1"; shift
[[ "${1:-}" == --label=* ]] && shift
[[ "${1:-}" == --all ]] && shift
svc="$2"; key="${4:-}"
case "$cmd" in
    lookup)
        awk -F'\t' -v s="$svc" -v k="$key" '$1==s && $2==k {printf "%s", $3; found=1} END {exit !found}' "$MOCK_STORE"
        ;;
    store)
        value="$(cat)"
        grep -v -P "^\Q$svc\E\t\Q$key\E\t" "$MOCK_STORE" > "$MOCK_STORE.tmp" || true
        printf '%s\t%s\t%s\n' "$svc" "$key" "$value" >> "$MOCK_STORE.tmp"
        mv "$MOCK_STORE.tmp" "$MOCK_STORE"
        ;;
    clear)
        grep -v -P "^\Q$svc\E\t\Q$key\E\t" "$MOCK_STORE" > "$MOCK_STORE.tmp" || true
        mv "$MOCK_STORE.tmp" "$MOCK_STORE"
        ;;
    search)
        awk -F'\t' -v s="$svc" '$1==s {print "attribute.key = " $2}' "$MOCK_STORE" >&2
        ;;
esac
MOCK

# az logs each call's argv to $MOCK_AZ_LOG; `account set` fails, because a
# run must never change the user's default subscription.
export MOCK_AZ_LOG="$MOCK_DIR/az-calls"
: > "$MOCK_AZ_LOG"
cat > "$MOCK_DIR/az" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$MOCK_AZ_LOG"
if [[ -n "${MOCK_AZ_BAD_SUB:-}" && "$*" == "account show --subscription $MOCK_AZ_BAD_SUB"* ]]; then
    echo "ERROR: Subscription '$MOCK_AZ_BAD_SUB' not found." >&2; exit 1
fi
case "$*" in
    "account set"*) echo "ERROR: az account set called" >&2; exit 1 ;;
    "account show --subscription SUB_B --query id -o tsv") echo "sub-b-id" ;;
    "account show"*) echo '{"id":"00000000-0000-0000-0000-000000000000"}' ;;
    "rest --subscription SUB_B --method post --uri /subscriptions/sub-b-id/"*"/service/apim-shared/subscriptions/shared-sub/listSecrets"*)
        echo "apim-shared-key" ;;
    *"--vault-name kv-sub-a --name first"*) echo "first-a" ;;
    *"--vault-name kv-sub-a --name after"*) echo "after-a" ;;
    *"--vault-name kv-sub-b --name overridden"*) echo "overridden-b" ;;
    *"--vault-name kv-default --name after"*) echo "after-default" ;;
    *"--vault-name kv-sit --name client-secret"*) echo "sit-client-secret" ;;
    *"--vault-name kv-uat --name client-secret"*) echo "uat-client-secret" ;;
    *"--vault-name kv-home --name caddy-client-secret"*) echo "kv-caddy-secret" ;;
    *"--vault-name kv-home --name pve-token"*) echo "kv-pve-token" ;;
    *"--vault-name kv-home --name forbidden-secret"*)
        echo "WARNING: some az noise" >&2
        echo "ERROR: (Forbidden) Caller is not authorized to get secrets" >&2
        exit 1 ;;
    *) exit 1 ;;
esac
MOCK

# bw reports $MOCK_BW_STATUS (default unlocked) until the bw-unlock stub
# below has "seen" the unlock. That stub shadows the real bw-unlock on PATH.
export MOCK_BW_UNLOCKED="$MOCK_DIR/bw-unlocked" MOCK_BW_UNLOCK_CALLS="$MOCK_DIR/bw-unlock-calls"
cat > "$MOCK_DIR/bw" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
    "status")
        if [[ -e "$MOCK_BW_UNLOCKED" ]]; then
            echo '{"status":"unlocked"}'
        else
            printf '{"status":"%s"}\n' "${MOCK_BW_STATUS:-unlocked}"
        fi
        ;;
    "get password homelab/grafana") printf 'bw-grafana-pass' ;;
    "get item homelab/tmdb") echo '{"fields":[{"name":"api_key","value":"bw-tmdb-key"}]}' ;;
    *) echo "Not found." >&2; exit 1 ;;
esac
MOCK

cat > "$MOCK_DIR/bw-unlock" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$MOCK_BW_UNLOCK_CALLS"
[[ "${MOCK_BW_UNLOCK_RESULT:-ok}" == ok ]] || { echo "bw-unlock: still locked" >&2; exit 1; }
: > "$MOCK_BW_UNLOCKED"
MOCK
chmod +x "$MOCK_DIR"/*
export PATH="$MOCK_DIR:$PATH"

# Seed the "local wallet": only the Grafana user lives there
printf 'homelab\tgrafana-user\twallet-admin\n' >> "$MOCK_STORE"

cp "$MANIFEST" "$WORK_DIR/.secrets-manifest.yml"
cd "$WORK_DIR"

# ---------------------------------------------------------------------------
#   Tests
# ---------------------------------------------------------------------------

echo "=== fetch-plan normalization ==="

plan_json=$(python3 "$REPO_ROOT/lib/manifest.py" .secrets-manifest.yml fetch-plan caddy)
assert_eq "chain keeps declared order" "wallet,keyvault" \
    "$(python3 -c "import json,sys; e=json.loads(sys.stdin.readline()); print(','.join(s['source'] for s in e['sources']))" <<< "$plan_json")"
assert_eq "alias azure-keyvault -> keyvault" "keyvault" \
    "$(python3 "$REPO_ROOT/lib/manifest.py" .secrets-manifest.yml fetch-plan terraform | python3 -c "import json,sys; print(json.loads(sys.stdin.readline())['sources'][0]['source'])")"

echo "=== plan ==="

plan_out=$(bash "$CLI" plan caddy)
assert_contains "plan shows fallback row" "keyvault" "$plan_out"
assert_contains "plan shows wallet resource" "homelab/caddy-client-secret" "$plan_out"

echo "=== fetch: wallet miss falls back to keyvault ==="

fetch_out=$(bash "$CLI" sync caddy)
assert_contains "falls back to keyvault" "AZURE_CLIENT_SECRET from keyvault... OK" "$fetch_out"
assert_contains "dotenv has fetched value" "AZURE_CLIENT_SECRET=kv-caddy-secret" "$(cat .env.caddy)"
assert_contains "dotenv has static value" "AZURE_TENANT_ID=tenant-1" "$(cat .env.caddy)"

echo "=== fetch: wallet + bitwarden ==="

fetch_out=$(bash "$CLI" sync torrent)
assert_contains "wallet hit" "GRAFANA_USER from wallet... OK" "$fetch_out"
assert_contains "bitwarden password" "GRAFANA_PASSWORD from bitwarden... OK" "$fetch_out"
assert_contains "bitwarden custom field" "TMDB_API_KEY=bw-tmdb-key" "$(cat .env.torrent)"
assert_contains "wallet value in dotenv" "GRAFANA_USER=wallet-admin" "$(cat .env.torrent)"

echo "=== fetch: locked vault waits once for bw-unlock ==="

rm -f "$MOCK_BW_UNLOCKED"; : > "$MOCK_BW_UNLOCK_CALLS"
locked_out=$(MOCK_BW_STATUS=locked bash "$CLI" fetch torrent 2>&1)
assert_contains "bitwarden fetched after the unlock" "GRAFANA_PASSWORD from bitwarden... OK" "$locked_out"
assert_contains "second bitwarden secret fetched" "TMDB_API_KEY from bitwarden... OK" "$locked_out"
assert_eq "one bw-unlock --wait for the whole run" "--wait" "$(cat "$MOCK_BW_UNLOCK_CALLS")"

rm -f "$MOCK_BW_UNLOCKED"; : > "$MOCK_BW_UNLOCK_CALLS"
rc=0
timeout_out=$(MOCK_BW_STATUS=locked MOCK_BW_UNLOCK_RESULT=timeout bash "$CLI" fetch torrent 2>&1) || rc=$?
assert_eq "exit 1 when the vault stays locked" "1" "$rc"
assert_contains "names bw-unlock" "Run: bw-unlock (once, in any terminal)" "$timeout_out"
assert_contains "failed secret points at the error" "bitwarden: vault not unlocked (see the error above)" "$timeout_out"
assert_contains "wallet secret still fetched" "GRAFANA_USER from wallet... OK" "$timeout_out"
assert_eq "waits once, not per secret" "--wait" "$(cat "$MOCK_BW_UNLOCK_CALLS")"

rm -f "$MOCK_BW_UNLOCKED"; : > "$MOCK_BW_UNLOCK_CALLS"
rc=0
unauth_out=$(MOCK_BW_STATUS=unauthenticated bash "$CLI" fetch torrent 2>&1) || rc=$?
assert_eq "exit 1 when logged out" "1" "$rc"
assert_contains "says logged out" "Bitwarden vault is unauthenticated" "$unauth_out"
assert_eq "logged out never waits" "" "$(cat "$MOCK_BW_UNLOCK_CALLS")"

echo "=== --source filter ==="

filter_out=$(bash "$CLI" --source wallet fetch torrent || true)
assert_contains "non-wallet secrets skipped" "GRAFANA_PASSWORD... SKIP (no wallet source)" "$filter_out"
assert_contains "summary counts skips" "skipped 2" "$filter_out"

filter_out=$(SECRETS_BRIDGE_SOURCE=keyvault bash "$CLI" fetch caddy)
assert_contains "env var filter forces keyvault" "AZURE_CLIENT_SECRET from keyvault... OK" "$filter_out"

echo "=== failure reporting ==="

rc=0
fail_out=$(bash "$CLI" fetch broken) || rc=$?
assert_eq "exit 1 when nothing resolves" "1" "$rc"
assert_contains "lists every source tried" "from wallet -> bitwarden... FAILED" "$fail_out"
assert_contains "shows bw's error" "bitwarden: Not found." "$fail_out"

rc=0
nofield_out=$(bash "$CLI" fetch bwnofield) || rc=$?
assert_eq "exit 1 when a custom field is missing" "1" "$rc"
assert_contains "names the missing custom field" "bitwarden: Error: field 'no_such_field' not found on item" "$nofield_out"
assert_contains "missing item beats a JSON traceback" "bitwarden: Not found." "$nofield_out"

echo "=== inline keyvault spec keeps its secret name ==="

assert_eq "inline keyvault spec carries secret" "pve-token" \
    "$(python3 "$REPO_ROOT/lib/manifest.py" .secrets-manifest.yml fetch-plan terraform | python3 -c "import json,sys; print(json.loads(sys.stdin.readline())['sources'][0].get('secret',''))")"
assert_eq "boolean secret flag stays off the source spec" "" \
    "$(python3 "$REPO_ROOT/lib/manifest.py" .secrets-manifest.yml fetch-plan kvdenied | sed -n 2p | python3 -c "import json,sys; print(json.loads(sys.stdin.readline())['sources'])" | tr -d '[]')"
tf_out=$(bash "$CLI" sync terraform)
assert_contains "inline keyvault fetched" "TF_VAR_proxmox_api_token from keyvault... OK" "$tf_out"
assert_contains "inline keyvault value in dotenv" "TF_VAR_PROXMOX_API_TOKEN=kv-pve-token" "$(cat .env.terraform)"
assert_contains "generate prints the absolute path" "Generated $PWD/.env.terraform (dotenv)" "$tf_out"

echo "=== failure diagnostics ==="

rc=0
denied_out=$(bash "$CLI" sync kvdenied 2>&1) || rc=$?
assert_eq "sync exits 1 on a failed secret" "1" "$rc"
assert_contains "shows the provider's error" "keyvault: ERROR: (Forbidden) Caller is not authorized to get secrets" "$denied_out"
assert_contains "summary names the failed secrets" "Failed: DENIED" "$denied_out"
assert_contains "says no files were written" "No output files written" "$denied_out"
assert_contains "shows where the file would go" "$PWD/.env.kvdenied (not present)" "$denied_out"
assert_eq "no file written on failure" "absent" "$([[ -e .env.kvdenied ]] && echo present || echo absent)"

gen_out=$(bash "$CLI" generate kvdenied 2>&1)
assert_contains "forced generate flags missing values" "missing: DENIED" "$gen_out"

echo "=== Azure subscription: named per call, never switched ==="

: > "$MOCK_AZ_LOG"
azsubs_out=$(bash "$CLI" sync azsubs 2>&1 || true)
azsubs_calls=$(cat "$MOCK_AZ_LOG")
assert_contains "override secret fetched" "SHARED_KEY from apim-subscription... OK" "$azsubs_out"
assert_contains "secret after the override fetched" "AFTER from keyvault... OK" "$azsubs_out"
assert_contains "env subscription checked read-only" "account show --subscription SUB_A" "$azsubs_calls"
assert_eq "no az account set in the run" "" "$(grep 'account set' "$MOCK_AZ_LOG" || true)"
assert_eq "first fetch used the env subscription" \
    "keyvault secret show --subscription SUB_A --vault-name kv-sub-a --name first --query value --output tsv" \
    "$(grep -- '--name first' "$MOCK_AZ_LOG")"
assert_contains "override resolved its own subscription id" "account show --subscription SUB_B --query id -o tsv" "$azsubs_calls"
assert_contains "override REST call named SUB_B" "rest --subscription SUB_B --method post --uri /subscriptions/sub-b-id/" "$azsubs_calls"
assert_eq "fetch after the override used the env subscription again" \
    "keyvault secret show --subscription SUB_A --vault-name kv-sub-a --name after --query value --output tsv" \
    "$(grep -- '--name after' "$MOCK_AZ_LOG")"
assert_contains "override value in dotenv" "SHARED_KEY=apim-shared-key" "$(cat .env.azsubs)"

: > "$MOCK_AZ_LOG"
nodefault_out=$(bash "$CLI" sync azsubs-nodefault 2>&1 || true)
assert_contains "no-env-sub secret after override fetched" "AFTER from keyvault... OK" "$nodefault_out"
assert_eq "no az account set without an env subscription" "" "$(grep 'account set' "$MOCK_AZ_LOG" || true)"
assert_eq "override fetch named SUB_B" \
    "keyvault secret show --subscription SUB_B --vault-name kv-sub-b --name overridden --query value --output tsv" \
    "$(grep -- '--name overridden' "$MOCK_AZ_LOG")"
assert_eq "fetch after the override names no subscription" \
    "keyvault secret show --vault-name kv-default --name after --query value --output tsv" \
    "$(grep -- '--name after' "$MOCK_AZ_LOG")"

: > "$MOCK_AZ_LOG"
rc=0
badsub_out=$(MOCK_AZ_BAD_SUB=SUB_A bash "$CLI" fetch azsubs 2>&1) || rc=$?
assert_eq "unknown env subscription fails the run" "1" "$rc"
assert_contains "names the environment's subscription" "Cannot use Azure subscription 'SUB_A' for environment 'azsubs'" "$badsub_out"
assert_eq "unknown env subscription fetches nothing" "" "$(grep -v '^account show' "$MOCK_AZ_LOG" || true)"

echo "=== cache: each environment keeps its own values ==="

# sit and uat both declare CLIENT_SECRET, from different vaults. A shared
# cache entry would hand uat's files sit's value (or the reverse).
bash "$CLI" fetch sit > /dev/null
status_out=$(bash "$CLI" status uat 2>&1 || true)
assert_contains "uat secret missing before any uat fetch" "CLIENT_SECRET                       missing" "$status_out"
gen_out=$(bash "$CLI" generate uat 2>&1)
assert_contains "generate uat before its fetch reports it missing" "missing: CLIENT_SECRET" "$gen_out"
assert_eq "generate uat before its fetch never writes sit's value" "" \
    "$(grep -F sit-client-secret .env.uat || true)"

bash "$CLI" fetch uat > /dev/null
bash "$CLI" generate sit > /dev/null
bash "$CLI" generate uat > /dev/null
assert_contains "generate sit writes the sit value" "CLIENT_SECRET=sit-client-secret" "$(cat .env.sit)"
assert_contains "generate uat writes the uat value" "CLIENT_SECRET=uat-client-secret" "$(cat .env.uat)"
assert_contains "status uat after its fetch says cached" "CLIENT_SECRET                       cached" \
    "$(bash "$CLI" status uat 2>&1 || true)"
assert_eq "cache entry is keyed by project and environment" \
    "secrets-bridge:sources-test:sit	CLIENT_SECRET
secrets-bridge:sources-test:uat	CLIENT_SECRET" \
    "$(awk -F'\t' '$2=="CLIENT_SECRET" {print $1 "\t" $2}' "$MOCK_STORE" | sort)"

echo "=== validate ==="

validate_out=$(bash "$CLI" validate)
assert_contains "wallet backend reported" "Provider check (wallet): backend libsecret" "$validate_out"
assert_contains "bw reported" "Provider check (bitwarden): bw CLI found" "$validate_out"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
