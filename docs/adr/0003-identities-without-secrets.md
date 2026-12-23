# ADR 0003: identities without secrets

Status: proposed (2026-12-23)

## Decision

No password, client secret, storage key or SAS token exists for this
platform:

| Who | How | Allowed to |
|---|---|---|
| GitHub Actions, apply/destroy | OIDC token of environment `azure-live`, federated credential on Entra application `aks-llm-ci-live` | Contributor on `rg-aks-llm-session` only; blob read/write on the state container; assign Storage Blob Data Reader (and only that role, to service principals) on the models account (role assignment with an ABAC condition) |
| GitHub Actions, models-stage | OIDC token of environment `models-stage`, application `aks-llm-ci-models` | write blobs in the models container |
| The model's pods | Workload ID: projected ServiceAccount token of `inference-test/qwen-model-reader`, federated credential on managed identity `id-aks-llm-model-reader` | Storage Blob Data Reader on the models container |
| The person running the session | Entra ID login in Cloud Shell, `kubelogin`, Azure RBAC for Kubernetes | RBAC Cluster Admin on the session group's clusters; the cluster's local admin account is off |

Both storage accounts have shared keys off, so the only way in is Entra ID.

## Why the conditional delegation

The cluster stack must create one role assignment (the model reader on the
container). Giving CI "User Access Administrator" would let it grant itself
anything. The built-in "Role Based Access Control Administrator" role with
a condition limits it to one role definition id and one principal type, on
one account (bootstrap/main.tf, `ci_live_assign_reader`; tested in
bootstrap/tests).

## Compared with EKS

The same three lines (CI by OIDC, pod by ServiceAccount, people by the
cloud's identity), with different objects: IAM roles and Pod Identity
associations on AWS; applications, managed identities, federated
credentials and role assignments with conditions on Azure.
