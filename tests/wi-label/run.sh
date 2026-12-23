#!/usr/bin/env bash
# ADR 0002 on kind, Kubernetes 1.36 (the minor AKS starts on), cost 0.
# The question: does the Workload ID webhook act on a model pod the operator
# builds, when the label it needs comes from a MutatingAdmissionPolicy and
# not from the pod template? The webhook selects pods by that label
# (objectSelector), so it depends on the order of the two mutations in the
# API server; the documentation of the policy does not state it. Measured
# here with the real webhook (release manifest) and the real operator chart.
#
#   W1 control  no policy: a pod of a *-model-reader account in an opted-in
#               namespace gets no label and no token (the gap ADR 0002 fills)
#   W2 policy   the same pod with the policy: label, projected token volume,
#               AZURE_FEDERATED_TOKEN_FILE and AZURE_CLIENT_ID set
#   W3 scope    with the policy: another account in that namespace, and the
#               same account in a namespace that did not opt in, get nothing
#   W4 operator a VllmService of the operator (placeholder pod, no vLLM) with
#               serviceAccountName qwen-model-reader: its pod is injected
#   W5 model    tests/session/model.yaml (rendered with fake ids) passes the
#               operator's CRD validation, server-side dry run
# Exit 0 only if all five hold. One line per check, PASS or FAIL.
set -euo pipefail
cd "$(dirname "$0")/../.."
. ci/versions.env
export PATH="$PWD/.ci-bin:$PATH"
CL=wi-label
FAKE_TENANT=00000000-0000-0000-0000-000000000001
FAKE_CLIENT=00000000-0000-0000-0000-000000000002
fails=0
say() { echo "$(date -u +%T) $*"; }
check() { if [ "$2" = "$3" ]; then say "PASS $1 ($2)"; else say "FAIL $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }

grep -qx "$CL" <<<"$(kind get clusters 2>/dev/null)" || kind create cluster --name "$CL" --image "$KIND_NODE_IMAGE" --wait 120s
kubectl version -o json | jq -r '"server " + .serverVersion.gitVersion'
grep -qx mutatingadmissionpolicies.admissionregistration.k8s.io <<<"$(kubectl api-resources --api-group=admissionregistration.k8s.io -o name)" \
  || { say "FAIL: no MutatingAdmissionPolicy API on this server"; exit 1; }

# The webhook, with a fake tenant (no token is ever exchanged here).
curl -fsSL -o /tmp/wi.yaml "https://github.com/Azure/azure-workload-identity/releases/download/${WI_WEBHOOK_VERSION}/azure-wi-webhook.yaml"
echo "$WI_WEBHOOK_SHA256  /tmp/wi.yaml" | sha256sum -c - >/dev/null
# The manifest's two placeholders. Not envsubst: it leaves the shell default
# form ${AZURE_ENVIRONMENT:-AzurePublicCloud} as it is, and the webhook then
# crashes on an unknown cloud name (first CI run of this test).
sed -e 's/\${AZURE_ENVIRONMENT:-AzurePublicCloud}/AzurePublicCloud/' -e "s/\${AZURE_TENANT_ID}/$FAKE_TENANT/" /tmp/wi.yaml > /tmp/wi-filled.yaml
! grep -n '\${' /tmp/wi-filled.yaml || { say "FAIL: placeholder left in the webhook manifest"; exit 1; }
kubectl apply -f /tmp/wi-filled.yaml >/dev/null
kubectl -n azure-workload-identity-system rollout status deploy/azure-wi-webhook-controller-manager --timeout=300s
# The webhook's certificate is made by its own controller: wait until the
# API server can call it (a labelled probe pod is mutated).
for i in $(seq 1 60); do
  kubectl create ns wi-ready --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n wi-ready create sa probe-model-reader --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  if kubectl -n wi-ready run ready --image=registry.k8s.io/pause:3.10 --labels=azure.workload.identity/use=true \
      --overrides='{"spec":{"serviceAccountName":"probe-model-reader"}}' --dry-run=server -o json 2>/dev/null \
      | jq -e '.spec.containers[0].env[]? | select(.name=="AZURE_FEDERATED_TOKEN_FILE")' >/dev/null; then break; fi
  [ $((i % 5)) = 0 ] && say "waiting for the webhook ($i)"
  sleep 3
done

ns_setup() {
  kubectl create ns "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  [ "$2" = opt-in ] && kubectl label ns "$1" platform.michelecampi.dev/workload-identity=enabled --overwrite >/dev/null
  kubectl -n "$1" create sa qwen-model-reader --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$1" annotate sa qwen-model-reader azure.workload.identity/client-id=$FAKE_CLIENT --overwrite >/dev/null
  kubectl -n "$1" create sa other --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$1" annotate sa other azure.workload.identity/client-id=$FAKE_CLIENT --overwrite >/dev/null
}
# A Deployment, as the operator makes one, so the pod is created by the
# ReplicaSet controller through admission, not by kubectl.
deploy() { # ns name account
  kubectl -n "$1" create deploy "$2" --image=registry.k8s.io/pause:3.10 --dry-run=client -o json \
    | jq --arg sa "$3" '.spec.template.spec.serviceAccountName = $sa' | kubectl apply -f - >/dev/null
  for i in $(seq 1 30); do
    [ -n "$(kubectl -n "$1" get pods -l app="$2" -o name 2>/dev/null)" ] && break; sleep 1
  done
}
label_of() { kubectl -n "$1" get pods -l "$2" -o jsonpath='{.items[0].metadata.labels.azure\.workload\.identity/use}'; }
env_of() { kubectl -n "$1" get pods -l "$2" -o json | jq -r --arg n "$3" '[.items[0].spec.containers[0].env[]? | select(.name==$n)] | length'; }
# The webhook names the volume azure-identity-token-<hash of pod name> (v1.6.x),
# so match it by what it is: a projected token for the Entra exchange audience.
vol_of() { kubectl -n "$1" get pods -l "$2" -o json | jq -r '[.items[0].spec.volumes[]? | select(.name|startswith("azure-identity-token")) | select([.projected.sources[]?.serviceAccountToken.audience] | index("api://AzureADTokenExchange"))] | length'; }

ns_setup wi-test opt-in
ns_setup wi-other no-opt-in

# W1 control
kubectl delete -f gitops/platform/workload-identity-label.yaml --ignore-not-found >/dev/null
deploy wi-test w1 qwen-model-reader
check "W1 control: label" "$(label_of wi-test app=w1)" ""
check "W1 control: token file env" "$(env_of wi-test app=w1 AZURE_FEDERATED_TOKEN_FILE)" "0"

# W2 policy
kubectl apply --server-side -f gitops/platform/workload-identity-label.yaml >/dev/null
sleep 5  # the policy's type check and registration in the API server
deploy wi-test w2 qwen-model-reader
check "W2 policy: label" "$(label_of wi-test app=w2)" "true"
check "W2 policy: token file env" "$(env_of wi-test app=w2 AZURE_FEDERATED_TOKEN_FILE)" "1"
check "W2 policy: client id env" "$(env_of wi-test app=w2 AZURE_CLIENT_ID)" "1"
check "W2 policy: projected token volume" "$(vol_of wi-test app=w2)" "1"

# W3 scope
deploy wi-test w3a other
deploy wi-other w3b qwen-model-reader
check "W3 scope: other account, label" "$(label_of wi-test app=w3a)" ""
check "W3 scope: namespace not opted in, label" "$(label_of wi-other app=w3b)" ""
check "W3 scope: namespace not opted in, token" "$(env_of wi-other app=w3b AZURE_FEDERATED_TOKEN_FILE)" "0"

# W4 the real operator
helm upgrade --install vcso oci://ghcr.io/michelecampi/charts/vllm-coldstart-operator --version "$OPERATOR_CHART_VERSION" \
  -n vllm-operator-system --create-namespace --set example.enabled=false --wait --timeout 5m >/dev/null
cat <<YAML | kubectl apply -f - >/dev/null
apiVersion: inference.michelecampi.dev/v1alpha1
kind: VllmService
metadata: {name: w4, namespace: wi-test}
spec:
  model: placeholder
  replicas: 1
  image: registry.k8s.io/pause:3.10
  gpu: 0
  healthPath: ""
  serviceAccountName: qwen-model-reader
YAML
for i in $(seq 1 60); do [ -n "$(kubectl -n wi-test get pods -l app=w4 -o name 2>/dev/null)" ] && break; sleep 2; done
check "W4 operator pod: label" "$(label_of wi-test app=w4)" "true"
check "W4 operator pod: token file env" "$(env_of wi-test app=w4 AZURE_FEDERATED_TOKEN_FILE)" "1"
check "W4 operator pod: account" "$(kubectl -n wi-test get pods -l app=w4 -o jsonpath='{.items[0].spec.serviceAccountName}')" "qwen-model-reader"

# W5 the session's model file against the operator's CRD (no pod: dry run;
# the namespace must exist for a dry run of the objects inside it)
kubectl create ns inference-test --dry-run=client -o yaml | kubectl apply -f - >/dev/null
w5=$(sed -e "s/__MODEL_READER_CLIENT_ID__/$FAKE_CLIENT/" -e "s/__MODELS_STORAGE_ACCOUNT__/aksllmmd0123abcd/" tests/session/model.yaml \
  | kubectl apply --dry-run=server -f - 2>&1 | grep -cE '(created|configured|unchanged) \(server dry run\)' || true)
check "W5 session model.yaml accepted (server dry run, 4 objects)" "$w5" "4"

if [ "$fails" = 0 ]; then say "ALL PASS (W1-W5)"; else say "$fails FAILED"; exit 1; fi
