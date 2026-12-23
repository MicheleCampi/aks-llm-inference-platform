#!/usr/bin/env bash
# Everything CI checks without an Azure account (ci.yml). Run locally after
# ci/install-tools.sh. One line per check; exits non-zero on the first failure.
set -euo pipefail
cd "$(dirname "$0")/.."
. ci/versions.env
export PATH="$PWD/.ci-bin:$PATH" CHECKPOINT_DISABLE=1
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*"; exit 1; }
# Every check is "command || fail": set -e does not stop on the left side of && or ||.

terraform fmt -recursive -check -diff || fail "terraform fmt"; ok "terraform fmt"
for d in . bootstrap; do
  (cd "$d" && terraform init -backend=false -input=false -no-color >/dev/null && terraform validate -no-color >/dev/null && terraform test -no-color > /tmp/tftest.log 2>&1) \
    || { cat /tmp/tftest.log; echo "FAIL terraform validate/test in $d"; exit 1; }
  ok "terraform validate + test in $d ($(grep -o '[0-9]* passed' /tmp/tftest.log))"
done

echo "$ARGOCD_INSTALL_SHA256  gitops/argocd/upstream/install-v3.6.2.yaml" | sha256sum -c - >/dev/null || fail "Argo CD vendored manifest SHA-256"; ok "Argo CD vendored manifest SHA-256"
kubectl kustomize gitops/argocd > /tmp/argocd.yaml || fail "gitops/argocd does not render"
! grep -q 'name: argocd-dex-server$' /tmp/argocd.yaml || fail "Dex still in gitops/argocd"
ok "gitops/argocd renders, Dex removed"

python3 - <<'PY'
import glob, sys, yaml
n = 0
for f in sorted(glob.glob("gitops/**/*.yaml", recursive=True) + glob.glob("tests/**/*.yaml", recursive=True) + glob.glob(".github/workflows/*.yml")):
    list(yaml.safe_load_all(open(f))); n += 1
print(f"ok   YAML parses ({n} files)")
PY

# Pins agree: every Application on this repo follows the same revision as the
# root app, and the operator chart is the one ci/versions.env names.
revs=$(grep -h 'targetRevision:' gitops/root-app.yaml gitops/apps/platform-policies.yaml | awk '{print $2}' | sort -u)
[ "$(echo "$revs" | wc -l)" = 1 ] || fail "root and platform-policies on different revisions: $revs"
grep -q "targetRevision: ${OPERATOR_CHART_VERSION}$" gitops/apps/vllm-coldstart-operator.yaml || fail "operator chart pin differs from ci/versions.env"
ok "pins agree (repo revision $revs, operator chart $OPERATOR_CHART_VERSION)"
# On a release tag the repo revision is that tag (eks ci/check-release-pin.py).
if [[ "${GITHUB_REF:-}" =~ ^refs/tags/(v[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  [ "$revs" = "${BASH_REMATCH[1]}" ] || fail "tag ${BASH_REMATCH[1]} but gitops follows $revs"
  ok "release tag ${BASH_REMATCH[1]} matches gitops"
fi

python3 -m py_compile scripts/*.py ci/*.py || fail "python compile"; ok "python compiles"
python3 ci/test_plan_guard.py >/dev/null || fail "plan guard self-test"; ok "plan guard refuses delete and replace"
for f in scripts/*.sh tests/*/*.sh ci/*.sh; do bash -n "$f" || fail "shell syntax $f"; done; ok "shell syntax"
if command -v shellcheck >/dev/null; then shellcheck -S warning scripts/*.sh tests/*/*.sh ci/*.sh || fail "shellcheck"; ok "shellcheck"; fi

# No account-specific value in the repository: subscription and tenant ids,
# storage keys and SAS tokens never belong in Git (bootstrap/ outputs go to
# repository secrets). The all-zero ids of the tests are allowed.
if git grep -nIE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' -- . ':!*.tftest.hcl' ':!gitops/argocd/upstream' \
    | grep -vE '0{8}-0{4}-0{4}-0{4}-0{11}[0-9a-f]' \
    | grep -vE '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1|ba92f5b4-2d11-453d-a403-e96b0029c9fe'; then
  echo "FAIL a GUID that is not a built-in role id or a test id is committed (above)"; exit 1
fi
if git grep -nIiE 'AccountKey=|sig=[A-Za-z0-9%]{20,}|DefaultEndpointsProtocol=' -- . ':!ci/validate.sh'; then
  echo "FAIL a storage key or SAS token is committed (above)"; exit 1
fi
ok "no subscription, tenant or client id, key or SAS committed"
echo "ALL OK"
