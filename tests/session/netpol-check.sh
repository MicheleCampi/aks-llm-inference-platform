#!/usr/bin/env bash
# H10 of the session, and R4 of the rehearsal: the NetworkPolicy the operator
# writes for the model is enforced by this cluster's data plane (Cilium on
# AKS, kindnet on kind). Three clients ask the model for /health:
#
#   client    this namespace, with the client label     must get 200
#   stranger  this namespace, without the label         must time out
#   outsider  another namespace, with the label         must time out
#
# The two refused clients must also reach the API server, or a timeout would
# only prove that they have no network. Creates and deletes three pods and one
# namespace. Usage: tests/session/netpol-check.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
NS=inference-test OUTSIDE=netpol-outsider SVC=qwen-0-5b-cpu
IMAGE=$(awk '$1 == "image:" {print $2}' tests/session/probe.yaml)
fails=0
clean() {
  kubectl -n $NS delete pod np-client np-stranger --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl delete ns $OUTSIDE --ignore-not-found --wait=false >/dev/null 2>&1 || true
}
trap clean EXIT
kubectl -n $NS get networkpolicy -o name | grep -c . >/dev/null || { echo "FAIL: no NetworkPolicy in $NS, nothing to enforce"; exit 1; }
kubectl create ns $OUTSIDE --dry-run=client -o yaml | kubectl apply -f - >/dev/null

# curl prints 000 when no HTTP answer came; exit 28 is a timeout, 6 a DNS
# failure, 7 a refused connection. Both codes are read, so a DNS problem is
# not taken for a refusal by policy.
ask() { # name namespace labels
  kubectl -n "$2" delete pod "$1" --ignore-not-found >/dev/null 2>&1
  kubectl -n "$2" run "$1" --image="$IMAGE" --restart=Never --labels="$3" --command -- sh -c "
    a=\$(curl -sk -o /dev/null -m 10 -w '%{http_code}' https://kubernetes.default.svc/version); ae=\$?
    m=\$(curl -s -o /dev/null -m 10 -w '%{http_code}' http://$SVC.$NS.svc:8000/health); me=\$?
    echo \"model=\$m/\$me api=\$ae\"" >/dev/null
}
ask np-client $NS "app=np-client,inference.michelecampi.dev/client=$SVC"
ask np-stranger $NS "app=np-stranger"
ask np-outsider $OUTSIDE "app=np-outsider,inference.michelecampi.dev/client=$SVC"
check() { # name namespace want
  local got
  kubectl -n "$2" wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$1" --timeout=90s >/dev/null 2>&1 || true
  got=$(kubectl -n "$2" logs "$1" 2>/dev/null || echo "no answer")
  if [ "$got" = "$3" ]; then echo "$(date -u +%T) PASS $1: $got"; else echo "$(date -u +%T) FAIL $1: got '$got', want '$3'"; fails=$((fails + 1)); fi
}
check np-client $NS "model=200/0 api=0"
check np-stranger $NS "model=000/28 api=0"
check np-outsider $OUTSIDE "model=000/28 api=0"
if [ "$fails" = 0 ]; then echo "NETWORK POLICY ENFORCED"; else echo "$fails FAILED"; exit 1; fi
