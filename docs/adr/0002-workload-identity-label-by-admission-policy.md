# ADR 0002: the Workload ID label added by a MutatingAdmissionPolicy

Status: proposed (2026-12-23), proof on kind in tests/wi-label

## Context

The model reads its weights from Blob Storage as a user-assigned managed
identity (ADR 0003). On AKS the token exchange is wired by the Workload ID
webhook, which mutates only pods labelled `azure.workload.identity/use:
"true"` (its `objectSelector`): it projects the ServiceAccount token and sets
`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`.

The model's pods are built by vllm-coldstart-operator from the VllmService.
The operator sets its own pod labels and has no field for more (operator
`src/main.rs`, `build_deployment`). On EKS the same problem does not exist:
EKS Pod Identity needs no pod label, only the ServiceAccount.

Options:

1. A `podLabels` field in the operator: a feature and a release of another
   repository, for one cloud.
2. Kyverno mutate policy: a second webhook server, ordering between two
   webhooks, and Kyverno itself on the one system node.
3. Node identity (kubelet identity with the blob role): no label needed, but
   every pod on the node could read the weights. A step back from EKS, where
   only the model's ServiceAccount can.
4. A native **MutatingAdmissionPolicy** (`admissionregistration.k8s.io/v1`,
   stable and on by default since Kubernetes 1.36): CEL in the API server,
   nothing to run.

## Decision

Option 4: `gitops/platform/workload-identity-label.yaml`. It adds the label
at pod creation, only for accounts named `*-model-reader`, only in
namespaces labelled `platform.michelecampi.dev/workload-identity: enabled`.
Synced by Argo CD in the wave before the operator.

The open question is order: the webhook's `objectSelector` is evaluated on
the object it receives, so the policy's label must be there before the
webhook is called (or the webhook must be reinvoked after it). The policy's
documentation does not settle it for this case, so it is measured:
`tests/wi-label/run.sh` on kind 1.36 with the webhook's release manifest
and the operator chart, with a control without the policy (W1-W5).

Result, 23/12/2026, workflow `wi-label` run 51353609121 on commit 3d94654:
W1-W5 all pass. Without the policy the pod gets no label and no token;
with it the same pod gets the label, `AZURE_FEDERATED_TOKEN_FILE`,
`AZURE_CLIENT_ID` and a projected token for `api://AzureADTokenExchange`,
and the pod the operator creates gets the label and the token file. On kind with webhook v1.6.3 the
order works. It is not yet seen on AKS, where AKS runs its own managed copy of the webhook:
the session checks it again (runbook, H8).

## Consequences

- No operator change, no extra controller; the rule is 30 lines of YAML.
- Needs 1.36 or later; `scripts/bootstrap-gitops.sh` stops if the API
  server does not serve the API.
- If the kind proof fails, the fallback is option 3 for the session only,
  written as a regression against EKS, or option 1.
