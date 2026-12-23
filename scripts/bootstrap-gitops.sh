#!/usr/bin/env bash
# From an applied, empty cluster to the platform Healthy, in one command (the
# path of eks scripts/bootstrap-gitops.sh, without Kyverno, Karpenter and
# the monitoring stack, which this session does not use). Run from Azure
# Cloud Shell after apply.yml, at the release tag the cluster was applied
# from.
#
#   kubeconfig  az aks get-credentials (Entra ID, no local admin) and
#               kubelogin with the Cloud Shell login
#   argocd      Argo CD from gitops/argocd (vendored, SHA-256 checked in CI)
#   platform    projects, the root app at REV, then platform-policies
#               (workload identity label) and the operator Synced/Healthy
#   check       the label policy is registered: MutatingAdmissionPolicy is
#               served by this API server
#
# Usage: scripts/bootstrap-gitops.sh REV   (a release tag, e.g. v0.1.0)
set -euo pipefail
cd "$(dirname "$0")/.."
REV=${1:?usage: $0 REV}
[[ "$REV" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "FAIL: the root app follows a release tag, not '$REV'" >&2; exit 2; }
k() { kubectl --request-timeout=60s "$@"; }
say() { echo "$(date -u +%T) $*"; }
app_ok() { [ "$(k -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null)" = Synced/Healthy ]; }

az aks get-credentials -g rg-aks-llm-session -n aks-llm --overwrite-existing >/dev/null
kubelogin convert-kubeconfig -l azurecli
say "cluster $(k version -o json | jq -r .serverVersion.gitVersion), nodes: $(k get nodes --no-headers | awk '{print $1"="$2"/"$5}' | paste -sd' ')"
grep -qx mutatingadmissionpolicies.admissionregistration.k8s.io <<<"$(k api-resources --api-group=admissionregistration.k8s.io -o name)" \
  || { say "FAIL: this API server does not serve MutatingAdmissionPolicy (ADR 0002 fallback: runbook stop rules)"; exit 1; }
say "MutatingAdmissionPolicy served"

k create ns argocd --dry-run=client -o yaml | k apply -f - >/dev/null
k apply -k gitops/argocd --server-side >/dev/null
for i in $(seq 1 60); do
  k wait --for=condition=Established crd/applications.argoproj.io crd/appprojects.argoproj.io --timeout=5s >/dev/null 2>&1 && break
  sleep 2
done
k -n argocd rollout status deploy/argocd-repo-server --timeout=600s
k -n argocd rollout status statefulset/argocd-application-controller --timeout=600s
say "phase argocd done"

k apply -f gitops/apps/projects.yaml >/dev/null
sed "s|^    targetRevision: .*|    targetRevision: $REV|" gitops/root-app.yaml | k apply -f - >/dev/null
for i in $(seq 1 120); do
  app_ok platform-policies && app_ok vllm-coldstart-operator \
    && k -n vllm-operator-system wait --for=condition=Available deploy --all --timeout=5s >/dev/null 2>&1 && break
  [ $((i % 4)) = 0 ] && say "platform: $(k -n argocd get applications --no-headers 2>/dev/null | awk '{print $1"="$2"/"$3}' | paste -sd' ')"
  sleep 10
done
app_ok vllm-coldstart-operator || { say "FAIL: platform not Healthy in 20 min"; exit 1; }
k get mutatingadmissionpolicy workload-identity-label >/dev/null || { say "FAIL: label policy missing"; exit 1; }
say "DONE: platform Healthy at $REV: $(k -n argocd get applications --no-headers | awk '{print $1"="$2"/"$3}' | paste -sd' ')"
