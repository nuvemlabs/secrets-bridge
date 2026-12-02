#!/usr/bin/env bash
# Azure provider for secrets-bridge
# Fetches secrets from Azure Key Vault, APIM subscriptions, and APIM named values.

# Check az CLI is available and logged in
provider_azure_check() {
    if ! command -v az &>/dev/null; then
        echo "Error: Azure CLI (az) is not installed" >&2
        return 1
    fi
    if ! az account show &>/dev/null 2>&1; then
        echo "Error: Not logged in to Azure. Run 'az login' first." >&2
        return 1
    fi
}

# Every call below names its subscription with --subscription instead of
# running `az account set`, which rewrites the login-wide default in ~/.azure:
# other shells (and terraform via the CLI credential) would follow it, and two
# runs in parallel would race on it. An empty subscription means "the user's
# current default", so no flag is passed.

# Check a subscription exists for this login, without making it the default
provider_azure_check_subscription() {
    local subscription="$1"
    [[ -z "$subscription" ]] && { echo "Error: subscription name required" >&2; return 1; }
    az account show --subscription "$subscription" &>/dev/null || {
        echo "Error: Subscription '$subscription' not found for this az login" >&2
        return 1
    }
}

# Fetch from Key Vault
provider_azure_fetch_keyvault() {
    local subscription="$1" vault="$2" secret_name="$3"
    [[ -z "$vault" || -z "$secret_name" ]] && { echo "Error: vault and secret name required" >&2; return 1; }
    az keyvault secret show ${subscription:+--subscription "$subscription"} \
        --vault-name "$vault" --name "$secret_name" --query "value" --output tsv
}

# Fetch APIM subscription key via REST API
provider_azure_fetch_apim_subscription() {
    local subscription="$1" rg="$2" service="$3" sub_id="$4" key_type="${5:-primary}"
    [[ -z "$rg" || -z "$service" || -z "$sub_id" ]] && { echo "Error: resource_group, service, and subscription_id required" >&2; return 1; }
    # The REST URI needs the subscription id; account show resolves a name or an id
    local azure_sub_id
    azure_sub_id=$(az account show ${subscription:+--subscription "$subscription"} --query id -o tsv) || return 1
    [[ -z "$azure_sub_id" ]] && { echo "Error: could not resolve the Azure subscription id" >&2; return 1; }
    az rest ${subscription:+--subscription "$subscription"} --method post \
        --uri "/subscriptions/${azure_sub_id}/resourceGroups/${rg}/providers/Microsoft.ApiManagement/service/${service}/subscriptions/${sub_id}/listSecrets?api-version=2022-08-01" \
        --query "${key_type}Key" --output tsv
}

# Fetch APIM named value
provider_azure_fetch_apim_named_value() {
    local subscription="$1" rg="$2" service="$3" nv_id="$4"
    [[ -z "$rg" || -z "$service" || -z "$nv_id" ]] && { echo "Error: resource_group, service, and named_value_id required" >&2; return 1; }
    az apim nv show-secret ${subscription:+--subscription "$subscription"} \
        --resource-group "$rg" --service-name "$service" --named-value-id "$nv_id" --query "value" --output tsv
}

# Dispatch fetch based on source type:
#   provider_azure_fetch <source> <subscription, may be empty> <source args...>
provider_azure_fetch() {
    local source="$1"
    shift
    case "$source" in
        keyvault)          provider_azure_fetch_keyvault "$@" ;;
        apim-subscription) provider_azure_fetch_apim_subscription "$@" ;;
        apim-named-value)  provider_azure_fetch_apim_named_value "$@" ;;
        *) echo "Error: Unknown Azure source type: $source" >&2; return 1 ;;
    esac
}
