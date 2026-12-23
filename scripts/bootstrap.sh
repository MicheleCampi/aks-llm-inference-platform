#!/usr/bin/env bash
# One-time setup of the subscription (bootstrap/), from Azure Cloud Shell
# (Bash), logged in as the subscription owner. Free or cents a month: two
# resource groups, two storage accounts, two Entra applications with GitHub
# federated credentials, role assignments, a budget. No cluster, no node.
#
#   1. terraform apply of bootstrap/ with local state (asks "yes")
#   2. the state migrated into the tfstate account it just created, so a
#      later run from another Cloud Shell reads the same state
#   3. prints the gh secret commands to run where gh is logged in (optim-dev)
#
# Safe to run again: step 1 then plans no change, step 2 finds the state
# already there.
# Usage: scripts/bootstrap.sh [REGION]   (default swedencentral)
set -euo pipefail
cd "$(dirname "$0")/../bootstrap"
LOC=${1:-swedencentral}
SUB=$(az account show --query id -o tsv)
SUFFIX=$(printf %s "$SUB" | sha256sum | cut -c1-8)
TF="aksllmtf$SUFFIX"
TF_VAR_budget_start=$(date -u +%Y-%m-01T00:00:00Z)
export TF_VAR_suffix=$SUFFIX TF_VAR_location=$LOC TF_VAR_budget_start
export ARM_SUBSCRIPTION_ID=$SUB

# Budgets are not supported on a free trial, whose spending limit already
# stops everything when the credit ends.
OFFER=$(az rest --method get --url "/subscriptions/$SUB?api-version=2022-12-01" --query subscriptionPolicies.quotaId -o tsv)
case "$OFFER" in
  FreeTrial*) export TF_VAR_enable_budget=false; echo "offer $OFFER: no budget resource, the spending limit applies" ;;
  "") echo "FAIL: the subscription's offer cannot be read"; exit 1 ;;
  *) export TF_VAR_enable_budget=true; echo "offer $OFFER: budget alert on" ;;
esac

write_backend() {
  cat > backend_override.tf <<HCL
terraform {
  backend "azurerm" {
    resource_group_name  = "rg-aks-llm-bootstrap"
    storage_account_name = "$TF"
    container_name       = "tfstate"
    key                  = "bootstrap.tfstate"
    use_azuread_auth     = true
  }
}
HCL
}

if [ "$(az storage blob exists --auth-mode login --account-name "$TF" -c tfstate -n bootstrap.tfstate --query exists -o tsv 2>/dev/null)" = true ]; then
  echo "$(date -u +%T) state found in $TF: using it"
  write_backend
  terraform init -input=false -reconfigure
  terraform apply
else
  echo "$(date -u +%T) first run: local state, then migrated to $TF"
  rm -f backend_override.tf
  terraform init -input=false
  terraform apply
  write_backend
  # The role on the state container can take a few minutes to reach the
  # data plane: retry the migration, one line per try.
  for i in $(seq 1 20); do
    if terraform init -input=false -migrate-state -force-copy >/dev/null 2>/tmp/migrate.err; then
      echo "$(date -u +%T) state migrated to $TF/tfstate/bootstrap.tfstate"; rm -f terraform.tfstate terraform.tfstate.backup; break
    fi
    echo "$(date -u +%T) migration try $i failed ($(tail -1 /tmp/migrate.err | cut -c1-80)), retry in 30 s"
    sleep 30
  done
  [ ! -f terraform.tfstate ] || { echo "state still local in $(pwd)/terraform.tfstate: do not close this shell; run the script again"; exit 1; }
fi

o() { terraform output -raw "$1"; }
cat <<TXT

Bootstrap done. On a machine where gh is logged in (optim-dev), run this
block as it is (the values are ids, not credentials; they are secrets so
GitHub masks them in logs):

R=MicheleCampi/aks-llm-inference-platform
gh secret set AZURE_TENANT_ID -R \$R -b '$(o tenant_id)'
gh secret set AZURE_SUBSCRIPTION_ID -R \$R -b '$(o subscription_id)'
gh secret set AZURE_CLIENT_ID -R \$R -b '$(o ci_live_client_id)'
gh secret set AZURE_MODELS_CLIENT_ID -R \$R -b '$(o ci_models_client_id)'
gh secret set AZURE_TFSTATE_STORAGE_ACCOUNT -R \$R -b '$(o tfstate_storage_account)'
gh secret set AZURE_MODELS_STORAGE_ACCOUNT -R \$R -b '$(o models_storage_account)'
gh secret set AZURE_MODELS_STORAGE_ACCOUNT_ID -R \$R -b '$(o models_storage_account_id)'
TXT
