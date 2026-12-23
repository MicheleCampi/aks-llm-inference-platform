#!/usr/bin/env bash
# Prints tests/session/model.yaml with the two account-specific values filled
# in, read with az from the subscription you are logged in to: the model
# reader's client id (models.tf) and the models storage account (bootstrap/).
# Usage: tests/session/render.sh | kubectl apply -f -
set -euo pipefail
cd "$(dirname "$0")/../.."
client_id=$(az identity show -g rg-aks-llm-session -n id-aks-llm-model-reader --query clientId -o tsv)
account=$(az storage account list -g rg-aks-llm-bootstrap --query "[?starts_with(name, 'aksllmmd')].name | [0]" -o tsv)
[[ "$client_id" =~ ^[0-9a-f-]{36}$ ]] || { echo "render.sh: no model reader identity in rg-aks-llm-session (cluster not applied?)" >&2; exit 1; }
[[ "$account" =~ ^aksllmmd[0-9a-f]{8}$ ]] || { echo "render.sh: no models storage account in rg-aks-llm-bootstrap" >&2; exit 1; }
sed -e "s/__MODEL_READER_CLIENT_ID__/$client_id/" -e "s/__MODELS_STORAGE_ACCOUNT__/$account/" tests/session/model.yaml
