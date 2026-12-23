# ADR 0001: one AKS session that repeats the EKS upgrade test

Status: accepted (2026-12-23), node layout and the
rolling update G1 replaced by ADR 0004

## Context

Azure is asked in about a third of Italian DevOps postings (37 % of 1,811
on 11/12/2026, almost as often as AWS). The platform already runs the same
LLM service on EKS and GKE. A third, separate project on Azure would add a
logo, not knowledge: what an interviewer probes is what differs between
clouds and why.

## Decision

- One session, not a platform: build, serve, upgrade under probe, read the
  cost, destroy. No permanent resource but the bootstrap's storage (cents a
  month).
- **The service under test is the EKS one, byte for byte where it can be**:
  image, model revision, vLLM settings, replicas, zone spread, PDB, probe,
  SLI script, Argo CD manifest and patches, node pool label and taint key.
  What has to change is written where it changes (ADRs 0002 and 0003, file
  comments).
- **The test is EKS live A-030**: G1 a rolling update of the model under
  probe, G2 the in-place upgrade 1.36 -> 1.37 under probe, with the same
  windows (S0, R1, U1, D1) and hypotheses written before the data
  (docs/runbooks/session-z001.md).
- Two fixed node pools, no node auto-provisioning: the upgrade measured is
  AKS's own pool upgrade (surge, cordon, drain), the path of a team without
  Karpenter, and the one that differs most from EKS + Karpenter drift.
- Free tier: no control plane fee and no uptime SLA, fine for hours.

## Consequences

- The result is a comparison with numbers (failed requests, p95 against
  steady state, time per phase, cost), or a finding if AKS behaves
  differently.
- It is one session. It is written as such in the CV ("one AKS session"),
  never as Azure experience.
