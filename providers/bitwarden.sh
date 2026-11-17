#!/usr/bin/env bash
# Bitwarden provider for secrets-bridge.
# Reads items from a Bitwarden (or Vaultwarden) vault with the official `bw` CLI.
# The vault must be unlocked. With dotfiles' bw-unlock on PATH, a locked vault
# waits (bw-unlock --wait, up to BW_UNLOCK_WAIT seconds) for one `bw-unlock` in
# any terminal; this provider never asks for the master password itself.
# Without bw-unlock (e.g. macOS without dotfiles), unlock per shell with:
#   export BW_SESSION="$(bw unlock --raw)"
#
# Manifest fields:
#   item   item name or id (as accepted by `bw get item`)
#   field  password (default) | username | notes | totp | <custom field name>

_bitwarden_vault_status() {
    bw status 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('status',''))" 2>/dev/null
}

provider_bitwarden_check() {
    if ! command -v bw &>/dev/null; then
        echo "Error: Bitwarden CLI (bw) is not installed" >&2
        return 1
    fi
    local status
    status=$(_bitwarden_vault_status)
    # One bw-unlock serves every shell of the login: wait for it instead of
    # asking for a per-shell session. Only a locked vault waits; logged out or
    # unreachable cannot be fixed by an unlock, so those fail at once.
    if [[ "$status" == locked ]] && command -v bw-unlock &>/dev/null; then
        bw-unlock --wait && status=$(_bitwarden_vault_status)
    fi
    if [[ "$status" != "unlocked" ]]; then
        if command -v bw-unlock &>/dev/null; then
            echo "Error: Bitwarden vault is ${status:-unavailable}. Run: bw-unlock (once, in any terminal)" >&2
        else
            echo "Error: Bitwarden vault is ${status:-unavailable}. Run: export BW_SESSION=\"\$(bw unlock --raw)\"" >&2
        fi
        return 1
    fi
}

provider_bitwarden_fetch() {
    local item="$1" field="${2:-password}"
    [[ -z "$item" ]] && { echo "Error: bitwarden item required" >&2; return 1; }
    case "$field" in
        password|username|notes|totp)
            bw get "$field" "$item"
            ;;
        *)
            # Custom field: read it from the item JSON inside python so the
            # value only ever travels on stdout. A failed `bw get item` prints
            # nothing here; exit quietly so bw's own error stays the reason.
            bw get item "$item" | python3 -c "
import json, sys
field = sys.argv[1]
raw = sys.stdin.read()
if not raw.strip():
    sys.exit(1)
item = json.loads(raw)
for f in item.get('fields') or []:
    if f.get('name') == field:
        sys.stdout.write(f.get('value') or '')
        sys.exit(0)
sys.stderr.write('Error: field %r not found on item\\n' % field)
sys.exit(1)
" "$field"
            ;;
    esac
}
