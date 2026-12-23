#!/usr/bin/env bash
# The session's recorder, run by workflow session-watch on a GitHub runner
# (Cloud Shell ends a session after 20 minutes without typing, and a laptop
# SSH drops: the record must not depend on either). Every 30 s one line of
# state to watch.log and the probe's lines to probe-raw.jsonl (the
# collector of eks live A-030, here in CI). Re-logs in with a fresh GitHub
# OIDC token every 40 min (an Azure token from a federated login lasts about
# an hour and cannot be refreshed without a new assertion).
# Ends after MINUTES, or 3 minutes after the namespace inference-test is
# gone (teardown started).
# Env: CLIENT_ID TENANT_ID SUBSCRIPTION_ID MINUTES OUT (directory)
set -uo pipefail
export PATH="$PWD/.ci-bin:$PATH"
G=rg-aks-llm-session C=aks-llm
mkdir -p "$OUT"
log() { echo "$*" | tee -a "$OUT/watch.log"; }
login() {
  local t
  t=$(curl -fsS -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=api://AzureADTokenExchange" | jq -r .value)
  az login --service-principal -u "$CLIENT_ID" -t "$TENANT_ID" --federated-token "$t" --only-show-errors --output none \
    && az account set -s "$SUBSCRIPTION_ID" \
    && az aks get-credentials -g $G -n $C --overwrite-existing --only-show-errors >/dev/null \
    && kubelogin convert-kubeconfig -l azurecli
}
login || { log "$(date -u +%FT%TZ) LOGIN FAILED"; exit 1; }
log "$(date -u +%FT%TZ) watcher start, $MINUTES min; can-i get pods/log in inference-test: $(kubectl auth can-i get pods --subresource=log -n inference-test 2>&1)"
end=$(( $(date +%s) + MINUTES * 60 )); relog=$(( $(date +%s) + 2400 )); gone=0; i=0
while [ "$(date +%s)" -lt "$end" ]; do
  if [ "$(date +%s)" -ge "$relog" ]; then login && relog=$(( $(date +%s) + 2400 )) || log "$(date -u +%FT%TZ) relogin failed"; fi
  cp=$(az aks show -g $G -n $C --query '[currentKubernetesVersion,provisioningState]' -o tsv 2>/dev/null | paste -sd/)
  pools=$(az aks nodepool list -g $G --cluster-name $C --query '[].[name,currentOrchestratorVersion,provisioningState,count]' -o tsv 2>/dev/null | tr '\t' ':' | paste -sd' ')
  nodes=$(kubectl get nodes --no-headers 2>/dev/null | awk '{split($1,a,"-"); print a[3]"-"substr($1,length($1)-5)"="$2"/"$5}' | paste -sd' ')
  model=$(kubectl -n inference-test get pods -l app=qwen-0-5b-cpu --no-headers -o wide 2>/dev/null | awk '{print $2"@"substr($7,length($7)-5)}' | paste -sd' ')
  probe=$(kubectl -n inference-test get pods -l app=probe --no-headers 2>/dev/null | awk '{print $2}' | paste -sd' ')
  log "$(date -u +%FT%TZ) cp=$cp pools=[$pools] nodes=[$nodes] model=[$model] probe=[$probe]"
  # Pod by pod: one probe pod still being created must not hide the other's
  # lines, and an evicted pod's lines are gone with it.
  for p in $(kubectl -n inference-test get pods -l app=probe -o name 2>/dev/null); do
    kubectl -n inference-test logs "$p" --since=150s --tail=-1 >> "$OUT/probe-raw.jsonl" 2>>"$OUT/probe.err"
  done
  if kubectl get ns inference-test >/dev/null 2>&1; then gone=0; else gone=$((gone + 1)); fi
  if [ "$gone" -ge 6 ] && [ "$i" -gt 20 ]; then log "$(date -u +%FT%TZ) namespace gone: watcher stops"; break; fi
  i=$((i + 1)); sleep 30
done
kubectl get events -A --sort-by=.lastTimestamp -o wide > "$OUT/events-last.txt" 2>&1 || true
sort -u "$OUT/probe-raw.jsonl" > "$OUT/probe.jsonl" 2>/dev/null || true
log "$(date -u +%FT%TZ) watcher end: $(wc -l < "$OUT/probe.jsonl" 2>/dev/null || echo 0) probe lines"
