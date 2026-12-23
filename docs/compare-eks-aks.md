# EKS and AKS, the same service: what changes

Written before the session from the code of both repositories; the numbers
column fills in from the evidence of Z-001. Each row names the file where it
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

## Numbers (after Z-001)

| | EKS A-030 (2026-12-05) | AKS Z-001 |
|---|---|---|
| Failed requests | 0 of 350 (rolling update + upgrade) | (upgrade only, ADR 0004) |
| Control plane 1.36 -> 1.37 | ~7 min (17:55 -> 18:01:54 ACTIVE) | |
| Model nodes on 1.37 | ~13 min (drift, D1) | |
| Weight load per pod | 4.3-5.2 s from S3 | |
| Billable time, cost | ~1 h 39 min, 1.48 USD gross | |
