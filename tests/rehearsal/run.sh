#!/usr/bin/env bash
# The one-node session (ADR 0004) rehearsed on kind, cost 0, before any Azure
# resource exists. The question: do two real vLLM replicas, the probe and the
# platform fit one 2 vCPU node, and does the probe see a failure when that
# node is replaced the way AKS does it (surge node, cordon, drain, reimage,
# drain back)?
#
# Two workers, each capped at 2 CPUs like an E2s_v5: node "a" serves, node
# "b" is cordoned and stands for the surge node. A ballast pod reserves the
# CPU that AKS's own kube-system pods request.
#
#   R1 fit      tests/session/model.yaml: 2 replicas Ready on node a
#   R2 rollout  the rolling update of runbook section 4: 0 failed requests
#   R3 upgrade  uncordon b, drain a, then drain b back to a: 0 failed requests
#   R4 memory   peak memory of a replica under its 4Gi limit, with 10 % spare
#
# Not rehearsed: the control plane upgrade, az:// weights and Workload ID
# (here the weights come from the Hub), Azure's disks and network. The CPU is
# the runner's, so its latencies are not a forecast for Azure.
# Exit 0 only if all four hold.
set -euo pipefail
cd "$(dirname "$0")/../.."
. ci/versions.env
export PATH="$PWD/.ci-bin:$PATH"
CL=rehearsal NS=inference-test OUT=${OUT:-/tmp/rehearsal}
BALLAST_CPU=1000m
mkdir -p "$OUT"
fails=0
say() { echo "$(date -u +%T) $*"; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
check() { if [ "$2" = "$3" ]; then say "PASS $1 ($2)"; else say "FAIL $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }

cpus=$(nproc)
[ "$cpus" -ge 4 ] || { say "FAIL: this test needs 4 CPUs, found $cpus"; exit 1; }
cat > "$OUT/kind.yaml" <<YAML
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
  - &worker
    role: worker
    labels: {platform.michelecampi.dev/pool: system}
    kubeadmConfigPatches:
      - |
        kind: JoinConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            - {name: system-reserved, value: "cpu=$((cpus * 1000 - 1900))m"}
  - *worker
YAML
kind create cluster --name "$CL" --image "$KIND_NODE_IMAGE" --config "$OUT/kind.yaml" --wait 120s
A=$CL-worker B=$CL-worker2
docker update --cpus 2 "$A" "$B" >/dev/null
kubectl wait --for=condition=Ready node --all --timeout=120s >/dev/null
say "allocatable CPU per worker: $(kubectl get node "$A" "$B" -o jsonpath='{.items[*].status.allocatable.cpu}')"
kubectl cordon "$B" >/dev/null

# The ballast is a DaemonSet: AKS's system pods exist on the surge node too.
cat <<YAML | kubectl apply -f - >/dev/null
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: ballast, namespace: kube-system}
spec:
  selector: {matchLabels: {app: ballast}}
  template:
    metadata: {labels: {app: ballast}}
    spec:
      nodeSelector: {platform.michelecampi.dev/pool: system}
      containers:
        - name: pause
          image: registry.k8s.io/pause:3.10
          resources: {requests: {cpu: $BALLAST_CPU, memory: 1Gi}}
YAML
helm upgrade --install vcso oci://ghcr.io/michelecampi/charts/vllm-coldstart-operator --version "$OPERATOR_CHART_VERSION" \
  -n vllm-operator-system --create-namespace --set example.enabled=false --wait --timeout 5m >/dev/null
say "operator ready"

# The session's file with one change: the same revision read from the Hub.
IMAGE=$(awk '$1 == "image:" {print $2}' tests/session/model.yaml)
REV=$(sed -n 's|.*az://models/[^/]*/\([0-9a-f]\{40\}\)$|\1|p' tests/session/model.yaml)
[ -n "$IMAGE" ] && [ -n "$REV" ] || { say "FAIL: image or revision not found in model.yaml"; exit 1; }
sed -e "s|^  model: az://.*|  model: Qwen/Qwen2.5-0.5B-Instruct|" \
  -e "s|\"--load-format\", \"runai_streamer\"|\"--revision\", \"$REV\"|" \
  -e '/name: HF_HUB_OFFLINE/{n;s/"1"/"0"/;}' \
  -e 's/__MODEL_READER_CLIENT_ID__/00000000-0000-0000-0000-000000000002/' -e 's/__MODELS_STORAGE_ACCOUNT__/unused/' \
  tests/session/model.yaml > "$OUT/model.yaml"
! grep -n 'az://models\|runai_streamer' <<<"$(grep -v '^ *#' "$OUT/model.yaml")" || { say "FAIL: Azure value left in the rehearsal model"; exit 1; }

# The image once on the host, then on both workers: pulls are not measured.
docker pull -q "$IMAGE" >/dev/null
for n in "$A" "$B"; do docker exec "$n" crictl pull "$IMAGE" >/dev/null & done; wait
say "vLLM image on both workers"

ready() { kubectl -n $NS get pods -l app=qwen-0-5b-cpu --no-headers 2>/dev/null | grep -c ' 1/1 *Running' || true; }
kubectl apply -f "$OUT/model.yaml" >/dev/null
t0=$(date +%s)
while [ "$(ready)" != 2 ] && [ $(($(date +%s) - t0)) -lt 600 ]; do
  say "model: $(kubectl -n $NS get pods -l app=qwen-0-5b-cpu --no-headers 2>/dev/null | awk '{print $2"/"$3"/r"$4}' | paste -sd' ')"; sleep 15
done
check "R1 two replicas Ready on node a ($(($(date +%s) - t0)) s)" \
  "$(ready) $(kubectl -n $NS get pods -l app=qwen-0-5b-cpu -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\n' | sort -u | paste -sd,)" "2 $A"
[ "$fails" = 0 ] || { kubectl -n $NS describe pods | tail -60; exit 1; }

kubectl apply -f tests/session/probe.yaml >/dev/null
kubectl -n $NS rollout status deploy/probe --timeout=180s >/dev/null
# The probe pods are evicted too: their lines are collected while they live.
( while true; do kubectl -n $NS logs -l app=probe --since=60s --tail=-1 >> "$OUT/raw.jsonl" 2>/dev/null; sleep 5; done ) & COLLECT=$!
trap 'kill $COLLECT 2>/dev/null || true' EXIT
peak=0
mem() { # highest memory.peak seen in any live replica, bytes
  local v
  for p in $(kubectl -n $NS get pods -l app=qwen-0-5b-cpu --field-selector=status.phase=Running -o name); do
    v=$(kubectl -n $NS exec "$p" -- cat /sys/fs/cgroup/memory.peak 2>/dev/null || echo 0)
    [ "${v:-0}" -gt "$peak" ] && peak=$v
  done; true
}
S0=$(now); sleep 90; S1=$(now); mem
say "steady state done"

kubectl -n $NS patch vllmservice qwen-0-5b-cpu --type json -p '[{"op":"add","path":"/spec/env/-","value":{"name":"Z001_ROLLOUT","value":"1"}}]' >/dev/null
for _ in $(seq 1 30); do grep -q Z001_ROLLOUT <<<"$(kubectl -n $NS get deploy qwen-0-5b-cpu -o yaml)" && break; sleep 1; done
kubectl -n $NS rollout status deploy/qwen-0-5b-cpu --timeout=600s | tail -1 || fails=$((fails + 1))
sleep 45; mem; R1=$(now)

U0=$R1
kubectl uncordon "$B" >/dev/null
drain() {
  say "drain $1"
  kubectl drain "$1" --ignore-daemonsets --delete-emptydir-data --timeout=900s >"$OUT/drain-$1.log" 2>&1 || { say "drain $1 failed"; tail -5 "$OUT/drain-$1.log"; fails=$((fails + 1)); }
  kubectl -n $NS rollout status deploy/qwen-0-5b-cpu --timeout=600s | tail -1
  mem
}
drain "$A"; kubectl uncordon "$A" >/dev/null; drain "$B"
sleep 45; U1=$(now)
kill $COLLECT 2>/dev/null || true
kubectl -n $NS logs -l app=probe --since=60s --tail=-1 >> "$OUT/raw.jsonl" || true
sort -u "$OUT/raw.jsonl" > "$OUT/probe.jsonl"

count() { jq -rs --arg a "$1" --arg b "$2" '[.[] | select(.code != null and .t >= $a and .t <= $b)] | "\(length) requests, \(map(select(.code != 200)) | length) failed"' "$OUT/probe.jsonl"; }
for w in "S0 $S0 $S1" "R1 $S1 $R1" "U1 $U0 $U1"; do
  read -r name from to <<<"$w"
  echo "== $name $from $to"; python3 scripts/gameday-sli.py "$OUT/probe.jsonl" --from "$from" --to "$to" || true
done
r=$(count "$S1" "$R1"); check "R2 rolling update: $r" "${r#*, }" "0 failed"
u=$(count "$U0" "$U1"); check "R3 drain to the surge node and back: $u" "${u#*, }" "0 failed"
[ "${r%% *}" -gt 0 ] && [ "${u%% *}" -gt 0 ] || { say "FAIL: a window without requests proves nothing"; fails=$((fails + 1)); }
check "R4 peak memory of a replica: $((peak / 1048576)) MiB, at most 3686" "$([ "$peak" -gt 0 ] && [ "$peak" -le 3865470566 ] && echo yes || echo no)" "yes"
kubectl -n $NS get pods -o wide
if [ "$fails" = 0 ]; then say "ALL PASS (R1-R4)"; else say "$fails FAILED"; exit 1; fi
