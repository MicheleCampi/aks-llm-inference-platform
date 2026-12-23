#!/usr/bin/env bash
# Installs the pinned CI tools of ci/versions.env into .ci-bin/, each checked
# against its SHA-256 before it is made executable.
set -euo pipefail
cd "$(dirname "$0")/.."
. ci/versions.env
mkdir -p .ci-bin
tmp=$(mktemp -d)
fetch() { curl -fsSL --retry 3 -o "$2" "$1"; echo "$3  $2" | sha256sum -c - >/dev/null || { echo "SHA-256 mismatch: $1" >&2; exit 1; }; }
fetch "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" "$tmp/tf.zip" "$TERRAFORM_SHA256"
unzip -oq "$tmp/tf.zip" terraform -d .ci-bin
fetch "https://github.com/kubernetes-sigs/kind/releases/download/${KIND_VERSION}/kind-linux-amd64" .ci-bin/kind "$KIND_SHA256"
fetch "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" .ci-bin/kubectl "$KUBECTL_SHA256"
fetch "https://github.com/Azure/kubelogin/releases/download/${KUBELOGIN_VERSION}/kubelogin-linux-amd64.zip" "$tmp/kl.zip" "$KUBELOGIN_SHA256"
unzip -ojq "$tmp/kl.zip" bin/linux_amd64/kubelogin -d .ci-bin
chmod +x .ci-bin/*
rm -rf "$tmp"
echo "tools: $(.ci-bin/terraform version | head -1), kind $(.ci-bin/kind version | cut -d' ' -f2), kubectl $KUBECTL_VERSION"
