# EKS and AKS, the same service: what changes

Written before the session from the code of both repositories; the numbers
at the end were added after it. Each row names the file where it
is decided, so it can be checked and explained.

| Topic | EKS (eks-llm-inference-platform) | AKS (this repo) | Why it matters |
|---|---|---|---|
| Control plane cost | 0.10 USD/h | Free tier 0 (no SLA); Standard tier for an SLA | a session of hours vs production |
| Who upgrades the nodes | Terraform for the system node group, Karpenter drift for the model nodes (new node first) | AKS pool upgrade: surge node, cordon, drain, reimage, per pool (`main.tf` upgrade_settings) | where the PDB and zone spread bite |
| Upgrade without spare quota | Karpenter needs a new node anyway | a user pool can use maxUnavailable (no surge); a system pool cannot, so 4 vCPU fit one 2 vCPU node and its surge (ADR 0004) | quota of a new subscription |
| Memory for pods on an 8 GB node | VPC CNI max pods from ENIs; kubelet reserve by instance type | reserve = min(20 MB x max pods + 50 MB, 25 %): max_pods 30 or the 6 Gi replica does not fit (`main.tf`) | a sizing trap that only shows on Azure |
| Pod network | VPC CNI: pods get VPC addresses; network policy agent | Azure CNI overlay: pods on a private overlay, Cilium enforces NetworkPolicy (`main.tf`) | IP planning, policy engine (H10 of the session checks it) |
| Egress | NAT gateway (billed per hour and per GB) | the cluster load balancer's outbound rules | cost line |
| Pod identity | Pod Identity association: role + namespace/ServiceAccount, no pod change | managed identity + federated credential + role assignment, and the pod must carry a label (`models.tf`, ADR 0002) | the operator could not set the label: solved in the API server |
| Weights | `s3://`, signature checked in the pod | `az://`, digest checked at staging only | a gap written down |
| CI identity | IAM roles trusted by GitHub OIDC | Entra applications with federated credentials, Contributor on one group, conditional delegation for one role (ADR 0003) | least privilege, explained |
| People | IAM access entries | Entra ID + Azure RBAC for Kubernetes, local admin off | no shared kubeconfig |
| Plan safety | read by a person before approval | `ci/plan-guard.py` refuses delete/replace | rule turned into a check |

## Numbers

From [live A-030](https://github.com/MicheleCampi/eks-llm-inference-platform/blob/main/docs/evidence/live-a030-2026-12-05.md)
and [session Z-001](evidence/session-z001-2026-12-24.md). One run each, on
clusters of different size: only the failed requests compare directly.

| | EKS A-030 (2026-12-05) | AKS Z-001 (2026-12-24) |
|---|---|---|
| Failed requests | 0 of 350 (rolling update + upgrade) | 0 of 203 (upgrade only, ADR 0004) |
| Control plane 1.36 -> 1.37 | 6 min 45 s from the approval | ~3 min 40 s from the approval |
| Nodes on 1.37 | ~12 min (drift, each model pod moves once) | ~15 min 26 s (surge and reimage, each pod moves twice) |
| Weights per pod | 4.3-5.2 s from S3, same region | 9-10 s from Blob, another region |
| Billable time, cost | ~1 h 39 min, 1.48 USD gross | 1 h 15 min, 0.31 USD gross (smaller cluster; a third is weights read across regions) |
