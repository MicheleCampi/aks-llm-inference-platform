# ADR 0004: a one-node session that fits a free trial

Status: accepted (2026-12-23). Replaces the node layout of ADR 0001.

## Context

The preflight on the real subscription (2026-12-23) read 4 vCPU in all, in
every region tried. The layout of ADR 0001 needs 8 at the peak of the
upgrade: a system node, two model nodes and a surge node of 2 vCPU each.
Microsoft does not raise the quota of a free trial. Pay-as-you-go would, but
it removes the spending limit, and the owner's rule for this session is to
pay nothing.

## Options

1. Pay-as-you-go and a quota request: the full comparison, no automatic stop
   if something is left running.
2. **One node, plus its surge node: 2 + 2 = 4 vCPU.**
3. No session, only the proofs on kind.

## Decision

Option 2. One system pool of one Standard_E2s_v5 (2 vCPU, 16 GB), without the
`CriticalAddonsOnly` taint, runs the platform, the probe and the model. A
separate model pool does not fit: a system pool cannot use maxUnavailable, so
its upgrade always needs a surge node, and system 2 + model 2 + surge 2 = 6.

- 16 GB, not 8: two replicas of 6Gi. The model needs it: at 4Gi vLLM exits
  while loading (rehearsal of 2026-12-23), as in the EKS repository's
  evidence of 2026-12-02.
- The replicas request 200m CPU. The operator sets no CPU limit, so they
  still use what the node has.
- **No rolling update of the model (G1 of A-030)**: the operator starts the
  new replica first, and a third 6Gi replica does not fit 16 GB. The
  upgrade (G2) does not need it: AKS brings a second node.
- `model_node_count = 2` brings back the layout of ADR 0001.
- Region, zone and size (any x86 E2, 2 vCPU and 16 GB) are inputs of the
  apply. Italy North does not offer the v5
  sizes to this subscription; Sweden Central does, but refused new clusters
  on 2026-12-24 (AKSCapacityHeavyUsage, which limits non-enterprise
  subscriptions first). The weights stay in Sweden Central: about 1 GB read
  across regions for each model pod.

## Consequences

- **Still measured**: failed requests in the in-place upgrade
  1.36 -> 1.37, time per phase, weights through Workload ID, cost.
- **No longer comparable with EKS**: p95 (two replicas share 2 vCPU),
  behaviour across zones, isolation of the probe from the node it measures.
  When the node is drained the probe moves too, and leaves a gap.
- The probe asks for 8 tokens, not 32: with 32 the node missed the latency
  objective before any upgrade (6 of 10 requests over 8 s, rehearsal of
  2026-12-23). Requests also failed during the drains of two rehearsals (8 of
  56, then 11 of 107): in the second the CI runner, which holds both nodes in
  16 GB, ran out of memory with three replicas alive. On Azure each node has
  its own 16 GB; the rehearsal now drains a 6-layer copy of the model with
  dummy weights, and fails if the runner runs out of memory.
- AKS documentation recommends more for a system pool (one page asks for two
  nodes and 4 vCPU, the restricted-sizes page for 2 vCPU). If AKS refuses the
  size at creation, the session stops there and that is the result.
- Rehearsed first on kind with the real image and operator
  (`tests/rehearsal/run.sh`): what fits and what fails is known before
  anything is created.
