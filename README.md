# aks-llm-inference-platform

The same LLM inference service and the same upgrade test as
[eks-llm-inference-platform](https://github.com/MicheleCampi/eks-llm-inference-platform),
on Azure Kubernetes Service, for **one measured session**: a cluster built
with Terraform from a release tag, the platform delivered by Argo CD, the
model served with weights read from Blob Storage through Entra Workload ID,
then an **in-place upgrade from Kubernetes 1.36 to 1.37 under a probe**,
the cost read afterwards, everything destroyed.

The point is a comparison with numbers of my own, not a third platform: on
EKS the same model, operator and probe went through the same upgrade with 0
failed requests out of 350 (live A-030, 2026-12-05). This repository asks
what changes on AKS, and measures it. The comparison is partial: the session
runs in a free trial, which has 4 vCPU, so one node carries what three did on
EKS ([ADR 0004](docs/adr/0004-one-node-session-on-a-free-trial.md)).

**Status: run once, on 2026-12-24.** 203 requests during the in-place upgrade
from 1.36.6 to 1.37.2, **0 failed, 0 retried**; p95 rose from 1.40 s to 4.63 s
while the nodes changed. The cluster lived 1 h 15 min and is destroyed.
Numbers, limits and what went wrong:
[session evidence](docs/evidence/session-z001-2026-12-24.md).

How it was built: an AI agent (Claude) writes the code; I design, decide,
review, merge and run the sessions. Every claim here points to a file or a
check you can run.

## What runs

| Layer | AKS (this repo) | EKS (sister repo, same service) |
|---|---|---|
| Cluster | AKS Free tier (no control plane fee), Kubernetes 1.36 then 1.37 | EKS 1.36 then 1.37, 0.10 USD/h control plane |
| Nodes | 1 x E2s_v5 (2 vCPU, 16 GB) for everything, plus a surge node during the upgrade; a separate model pool with `model_node_count = 2` | managed system node group + Karpenter NodePools |
| Network | Azure CNI overlay, Cilium data plane and NetworkPolicy, outbound via the load balancer | VPC CNI with its network policy agent, NAT gateway |
| GitOps | Argo CD v3.6.2, the same vendored manifest and patches | same |
| Operator | vllm-coldstart-operator chart 0.28.0 (signed OCI chart) | chart 0.23.0 at A-031 |
| Model | Qwen2.5-0.5B-Instruct on vLLM CPU v0.35.0, 2 replicas on the one node, revision 7ae5576 | same image, revision and vLLM settings, one replica per zone |
| Weights | `az://` Blob container, Run:ai streamer, Hub off | `s3://` bucket, Run:ai streamer, Hub off, signature checked |
| Pod identity | Entra Workload ID: managed identity + federated credential for one ServiceAccount + Storage Blob Data Reader on one container | EKS Pod Identity: role for one ServiceAccount, read-only on one prefix |
| CI identity | GitHub OIDC into two Entra applications, Contributor on one resource group | GitHub OIDC into IAM roles |
| People | Entra ID + Azure RBAC for Kubernetes, local admin account off | IAM access entries |
| Upgrade | `kubernetes_version` moved by a release tag: control plane, then the node (surge 1, PDB minAvailable 1) | control plane and system node group by Terraform, model nodes by Karpenter drift |
| Probe and SLIs | the EKS probe and `gameday-sli.py`, with 8 tokens per request instead of 32 and a preferred anti-affinity | same |

What differs, and why, is in the [ADRs](docs/adr/) and in
[docs/compare-eks-aks.md](docs/compare-eks-aks.md).

## Layout

- `bootstrap/`: once per subscription, from Azure Cloud Shell
  (`scripts/bootstrap.sh`): state and models storage (Entra ID only, no
  shared keys), the two CI applications with GitHub federated credentials,
  the role assignments, a budget alert, the resource providers.
- `*.tf`: the session cluster, applied and destroyed by
  `.github/workflows/apply.yml` and `destroy.yml` (environment `azure-live`).
- `gitops/`: Argo CD, the root app, the operator, the workload identity
  label policy (ADR 0002).
- `tests/`: Terraform tests with mocked providers (`*.tftest.hcl`,
  `bootstrap/tests/`), the kind test of ADR 0002 (`tests/wi-label/`), the
  session's model and probe (`tests/session/`).
- `scripts/`: preflight, bootstrap, GitOps bootstrap, SLIs, staging the
  weights, teardown check.
- `docs/runbooks/session-z001.md`: the session, with its hypotheses written
  before the data, the clock and the stop rules.
- `docs/evidence/`: what the session measured.

## Checks at cost 0

| Check | What it proves | Where |
|---|---|---|
| `ci/validate.sh` | Terraform fmt, validate, 20 plan/apply tests on mocked providers (Free tier, versions on all three, identities, least privilege, no keys, budget to owners not an address), Argo CD manifest SHA-256, pins agree, plan guard, shellcheck, no subscription/tenant/client id committed | workflow `ci` |
| `tests/wi-label/run.sh` | on kind 1.36 with the real Workload ID webhook and the real operator: without the policy no token (W1), with it the token and `AZURE_*` (W2), scoped to opted-in namespaces and `*-model-reader` accounts (W3), the operator's own pod injected (W4), the session's model file accepted by the CRD (W5) | workflow `wi-label` |
| `tests/rehearsal/run.sh` | on kind, with 2 CPU workers, the real vLLM image, operator, model file and probe: two replicas fit one node (R1), a drain to a surge node and back without a failed request (R2) or a restart (R3), the operator's NetworkPolicy enforced (R4) | workflow `rehearsal` |
| `ci/plan-guard.py` | apply refuses a plan that deletes or replaces anything, so an upgrade that would recreate a pool stops before Terraform acts | apply.yml |

## Known gaps (written before the session)

- **No signature check of the weights on Azure.** The operator verifies
  OpenSSF Model Signing signatures for `s3://` only (operator ADR-0033); here
  the weights are checked against the Hub's digests when staged, and the
  SHA-256 list is stored next to them, but the pod does not verify them.
- **No Kyverno, no Karpenter, no monitoring stack.** Out of scope for one
  session; the probe is the measurement.
- **One session is not Azure experience.** It is one measured comparison.

## Cost

**The session of 2026-12-24 cost 0.31 USD** for 1 h 15 min, against a cap of
5 USD: 0.19 for the machines, 0.11 for reading the model from another region,
0.01 for the public IP ([breakdown](docs/evidence/session-z001-2026-12-24.md#cost-h9)).
It ran on a free trial's credit with the spending limit on, so the card is not
charged. AKS Free tier has no control plane fee.

## Licence

Apache-2.0.
