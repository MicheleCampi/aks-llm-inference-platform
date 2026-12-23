#!/usr/bin/env bash
# The one-node session (ADR 0004) rehearsed on kind, cost 0, before any Azure
# resource exists. The question: do two vLLM replicas, the probe and the
# platform fit one 2 vCPU node, and does the probe see a failure when that
# node is replaced the way AKS does it (surge node, cordon, drain, reimage,
# drain back)?
#
# Two workers, each capped at 2 CPUs like an E2s_v5: node "a" serves, node
# "b" is cordoned and stands for the surge node. A ballast pod reserves the
# CPU that AKS's own kube-system pods request.
#
#   R0 bench    the runner itself never ran out of memory: with an OOM kill
#               the other results say nothing about the node
#   R1 fit      tests/session/model.yaml: 2 replicas Ready on node a
#   R2 upgrade  uncordon b, drain a, then drain b back to a: 0 failed requests,
#               and never more than 60 s without one
#   R3 stable   no replica restarted at any point (vLLM out of memory exits 1
#               and restarts, so a restart is the sign of a node too small)
#   R4 policy   the operator's NetworkPolicy lets the labelled client in and
#               keeps two others out, before and after the drains
#               (tests/session/netpol-check.sh, here on kindnet, not Cilium)
#
# No rolling update: it needs a third replica on the node, 18Gi of 16
# (ADR 0004).
# During a drain three replicas are alive: one draining its connections, one
# serving, one loading. On Azure they sit on two nodes of 16 GB; here both
# "nodes" share one 16 GB runner, and with the session's model (4.7 GiB a
# replica) the kernel killed vLLM. So the replicas here are the same image,
# architecture and tokenizer with 6 layers of 24, dummy weights and a 128 MiB
# KV cache: 3.1 GiB. They answer nonsense, and the test only counts answers.
# What this gives up, held by the runs of 2026-12-23 instead: that two real
# replicas fit the node (3 runs), and the drains with the real weights
# (1282be5: 89 requests, 0 failed, 257 MiB from an OOM; the same setup ran out
# of memory on the next run).
# Not rehearsed: the control plane upgrade, az:// weights and Workload ID
# (here there are no weights), Azure's disks and network. The CPU is
# the runner's, so its latencies are not a forecast for Azure.
# Exit 0 only if all of them hold.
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

oom_kills() { awk '$1 == "oom_kill" {print $2}' /proc/vmstat; }
OOM0=$(oom_kills)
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

# The session's file with two changes: the same revision read from the Hub,
# and the small model explained at the top.
IMAGE=$(awk '$1 == "image:" {print $2}' tests/session/model.yaml)
REV=$(sed -n 's|.*az://models/[^/]*/\([0-9a-f]\{40\}\)$|\1|p' tests/session/model.yaml)
[ -n "$IMAGE" ] && [ -n "$REV" ] || { say "FAIL: image or revision not found in model.yaml"; exit 1; }
sed -e "s|^  model: az://.*|  model: Qwen/Qwen2.5-0.5B-Instruct|" \
  -e "s|\"--load-format\", \"runai_streamer\"|\"--revision\", \"$REV\", \"--kv-cache-memory-bytes\", \"134217728\", \"--load-format\", \"dummy\", \"--hf-overrides.num_hidden_layers\", \"6\"|" \
  -e '/name: VLLM_CPU_KVCACHE_SPACE/,+1d' \
  -e '/name: HF_HUB_OFFLINE/{n;s/"1"/"0"/;}' \
  -e 's/__MODEL_READER_CLIENT_ID__/00000000-0000-0000-0000-000000000002/' -e 's/__MODELS_STORAGE_ACCOUNT__/unused/' \
  tests/session/model.yaml > "$OUT/model.yaml"
! grep -n 'az://models\|runai_streamer' <<<"$(grep -v '^ *#' "$OUT/model.yaml")" || { say "FAIL: Azure value left in the rehearsal model"; exit 1; }
{ grep -q 'hf-overrides.num_hidden_layers' "$OUT/model.yaml" && ! grep -q VLLM_CPU_KVCACHE_SPACE "$OUT/model.yaml"; } || { say "FAIL: model not reduced"; exit 1; }

# The image once on the host, then on both workers: pulls are not measured.
docker pull -q "$IMAGE" >/dev/null
for n in "$A" "$B"; do docker exec "$n" crictl pull "$IMAGE" >/dev/null & done; wait
say "vLLM image on both workers"

ready() { kubectl -n $NS get pods -l app=qwen-0-5b-cpu --no-headers 2>/dev/null | grep -c ' 1/1 *Running' || true; }
kubectl apply -f "$OUT/model.yaml" >/dev/null
t0=$(date +%s)
while [ "$(ready)" != 2 ] && [ $(($(date +%s) - t0)) -lt 600 ]; do
  say "model: $(kubectl -n $NS get pods -l app=qwen-0-5b-cpu --no-headers 2>/dev/null | awk '{print $2"/"$3"/r"$4}' | paste -sd' ')"; sleep 15
  # Crash-looping: no reason to wait the 10 minutes out.
  [ "$(kubectl -n $NS get pods -l app=qwen-0-5b-cpu -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null || echo 0)" -lt 2 ] || break
done
check "R1 two replicas Ready on node a ($(($(date +%s) - t0)) s)" \
  "$(ready) $(kubectl -n $NS get pods -l app=qwen-0-5b-cpu -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\n' | sort -u | paste -sd,)" "2 $A"
[ "$fails" = 0 ] || { kubectl -n $NS describe pods | tail -60; exit 1; }

kubectl apply -f tests/session/probe.yaml >/dev/null
kubectl -n $NS rollout status deploy/probe --timeout=180s >/dev/null
# The probe pods are evicted too: their lines are collected while they live.
# Pod by pod, and never fatal: under set -e one pod still being created ended
# this loop, and the drains went unmeasured while the test said PASS (run of
# 2026-12-23, 6 requests in 13 minutes). Hence the coverage check of R2.
collect() {
  local p
  for p in $(kubectl -n $NS get pods -l app=probe -o name 2>/dev/null); do
    kubectl -n $NS logs "$p" --since=60s --tail=-1 >> "$OUT/raw.jsonl" 2>/dev/null || true
  done; true
}
( while true; do collect; echo "$(awk '$1 == "MemAvailable:" {print int($2/1024)}' /proc/meminfo) $(date -u +%T)" >> "$OUT/mem.txt"; sleep 5; done ) & COLLECT=$!
trap 'kill $COLLECT 2>/dev/null || true' EXIT
restarts=0
seen() { # highest restart count seen in any live replica
  local v
  for v in $(kubectl -n $NS get pods -l app=qwen-0-5b-cpu -o jsonpath='{.items[*].status.containerStatuses[*].restartCount}'); do
    [ "$v" -gt "$restarts" ] && restarts=$v
  done; true
}
tests/session/netpol-check.sh || fails=$((fails + 1))
S0=$(now); sleep 90; S1=$(now); seen
say "steady state done"

U0=$(now)
kubectl uncordon "$B" >/dev/null
drain() {
  say "drain $1"
  kubectl drain "$1" --ignore-daemonsets --delete-emptydir-data --timeout=900s >"$OUT/drain-$1.log" 2>&1 || { say "drain $1 failed"; tail -5 "$OUT/drain-$1.log"; fails=$((fails + 1)); }
  kubectl -n $NS rollout status deploy/qwen-0-5b-cpu --timeout=600s | tail -1
  seen
}
drain "$A"; kubectl uncordon "$A" >/dev/null; drain "$B"
sleep 45; U1=$(now); seen
kill $COLLECT 2>/dev/null || true
collect
sort -u "$OUT/raw.jsonl" > "$OUT/probe.jsonl"

count() { jq -rs --arg a "$1" --arg b "$2" '[.[] | select(.code != null and .t >= $a and .t <= $b)] | "\(length) requests, \(map(select(.code != 200)) | length) failed"' "$OUT/probe.jsonl"; }
for w in "S0 $S0 $S1" "U1 $U0 $U1"; do
  read -r name from to <<<"$w"
  echo "== $name $from $to"; python3 scripts/gameday-sli.py "$OUT/probe.jsonl" --from "$from" --to "$to" || true
done
echo "== requests not answered with 200 (t, code, seconds, pod)"
jq -r 'select(.code != null and .code != 200) | "\(.t) \(.code) \(.s) \(.p)"' "$OUT/probe.jsonl"
u=$(count "$U0" "$U1"); check "R2 drain to the surge node and back: $u" "${u#*, }" "0 failed"
# The longest time without a request sent, window edges included: a drain
# nobody measured is not a drain without failures.
gap=$(jq -rs --arg a "$U0" --arg b "$U1" '[$a, (.[] | select(.code != null and .t >= $a and .t <= $b) | .t), $b] | map(fromdate) | sort | [range(1; length) as $i | .[$i] - .[$i - 1]] | max' "$OUT/probe.jsonl")
check "R2 coverage: longest gap between requests $gap s, at most 60" "$([ "$gap" -le 60 ] && echo yes || echo no)" "yes"
check "R0 out-of-memory kills on the runner (lowest available: $(sort -n "$OUT/mem.txt" | head -1 | sed "s/ / MiB at /"))" "$(($(oom_kills) - OOM0))" "0"
check "R3 restarts of a replica" "$restarts" "0"
tests/session/netpol-check.sh || fails=$((fails + 1))
kubectl -n $NS get pods -o wide
if [ "$fails" = 0 ]; then say "ALL PASS (R0-R4)"; else say "$fails FAILED"; exit 1; fi
