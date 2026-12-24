#!/usr/bin/env bash
# The session's recorder, run by workflow session-watch on a GitHub runner
# (Cloud Shell ends a session after 20 minutes without typing, and a laptop
# SSH drops: the record must not depend on either). Every 30 s one line of
# state to watch.log and the probe's lines to probe-raw.jsonl (the
# collector of eks live A-030, here in CI). Re-logs in with a fresh GitHub
# OIDC token every 40 min (an Azure token from a federated login lasts about
# an hour and cannot be refreshed without a new assertion), and after every
# second failed read in a row.
# Waits up to 30 minutes for the cluster, so it can start with the apply.
# Ends after MINUTES, or when the teardown has started: inference-test had
# pods and then three reads in a row find none, or twenty in a row fail (the
# API server is gone). It counts pods because the role may not read
# namespaces: a refused read is not an empty namespace.
# Env: CLIENT_ID TENANT_ID SUBSCRIPTION_ID MINUTES OUT (directory)
set -uo pipefail
export PATH="$PWD/.ci-bin:$PATH"
G=rg-aks-llm-session C=aks-llm
mkdir -p "$OUT"
log() { echo "$*" | tee -a "$OUT/watch.log"; }
login() {
  local t
  # Without this, az may keep the old token from its cache and ask for a new
  # one only after the GitHub assertion of this login has expired (Z-001, F2).
  az account clear 2>/dev/null
  t=$(curl -fsS -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=api://AzureADTokenExchange" | jq -r .value)
  az login --service-principal -u "$CLIENT_ID" -t "$TENANT_ID" --federated-token "$t" --only-show-errors --output none \
    && az account set -s "$SUBSCRIPTION_ID" \
    && az aks get-credentials -g $G -n $C --overwrite-existing --only-show-errors >/dev/null \
    && kubelogin convert-kubeconfig -l azurecli
}
for t in $(seq 1 60); do
  login 2>"$OUT/login.err" && break
  [ "$t" = 60 ] && { log "$(date -u +%FT%TZ) LOGIN FAILED: $(tail -1 "$OUT/login.err")"; exit 1; }
  log "$(date -u +%FT%TZ) no cluster yet, try $t: $(tail -1 "$OUT/login.err" | cut -c1-120)"; sleep 30
done
log "$(date -u +%FT%TZ) watcher start, $MINUTES min; can-i get pods/log in inference-test: $(kubectl auth can-i get pods --subresource=log -n inference-test 2>&1)"
end=$(( $(date +%s) + MINUTES * 60 )); relog=$(( $(date +%s) + 2400 )); seen=0; gone=0; lost=0
while [ "$(date +%s)" -lt "$end" ]; do
  if [ "$(date +%s)" -ge "$relog" ] || { [ "$lost" -ge 2 ] && [ $((lost % 2)) = 0 ]; }; then login && relog=$(( $(date +%s) + 2400 )) || log "$(date -u +%FT%TZ) relogin failed"; fi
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
  if pods=$(kubectl -n inference-test get pods --no-headers 2>/dev/null); then
    lost=0
    if [ -n "$pods" ]; then seen=1; gone=0; else gone=$((gone + 1)); fi
  else lost=$((lost + 1)); fi
  if [ "$seen" = 1 ] && { [ "$gone" -ge 3 ] || [ "$lost" -ge 20 ]; }; then
    log "$(date -u +%FT%TZ) teardown started (no pods in $gone reads, $lost reads failed): watcher stops"; break
  fi
  sleep 30
done
kubectl get events -A --sort-by=.lastTimestamp -o wide > "$OUT/events-last.txt" 2>&1 || true
sort -u "$OUT/probe-raw.jsonl" > "$OUT/probe.jsonl" 2>/dev/null || true
log "$(date -u +%FT%TZ) watcher end: $(wc -l < "$OUT/probe.jsonl" 2>/dev/null || echo 0) probe lines"
