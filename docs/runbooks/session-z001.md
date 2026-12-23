# Session Z-001: the EKS A-030 upgrade test, on AKS

Written 2026-12-23, before any Azure account exists. Budget: platform-notes
BUDGET, Azure section, line Z-001: cap 5 USD, **at most 3 h 00 min from the
apply approval**, approved by the owner on 2026-12-23.

Two releases, both tagged before the session (v0.1.0 and v0.2.0 are the
first design, two pools and 8 vCPU; the free trial opened on 2026-12-23 has
4 vCPU and cannot raise them, so they are never applied):

- **v0.3.0**: Kubernetes 1.36, one node (ADR 0004). The cluster is created
  from this tag.
- **v0.4.0**: the same with `kubernetes_version = "1.37"`. Applied on the
  running cluster: that is the upgrade.

Where each command runs:

- **optim-dev** (`gh` logged in): dispatching workflows, reading the record.
- **Azure Cloud Shell** (Bash, in the portal): every `az` and `kubectl`
  command. It ends a session after 20 minutes without typing, so nothing
  long runs there: the record of the session is the workflow
  `session-watch`, on a GitHub runner.

## Design choices, written before the data

1. **Same service as A-030, on one node**: image, revision, vLLM settings, 2
   replicas, PDB minAvailable 1, probe and SLI script. Both replicas, the
   probe and the platform share one E2s_v5 (ADR 0004): the p95 is **not**
   comparable with EKS, the failed requests during the change are. Weights from `az://`, read
   through Workload ID (ADR 0003) with the label added by a policy (ADR 0002).
2. **The upgrade is one Terraform apply** (v0.4.0): control plane, then the
   pool. AKS adds a surge node on 1.37, cordons and drains the node,
   reimages it, then removes the surge node: every pod is expected to move
   twice. On EKS the model nodes were replaced by Karpenter drift, once.
3. **What keeps the service up is the PDB**: a drain evicts one replica, and
   the second only when the first is Ready on the other node. Rehearsed on
   kind (`tests/rehearsal`), where the drains are `kubectl drain`.
4. **ci/plan-guard.py refuses any delete or replace** in the v0.4.0 plan
   (EKS rule "any destroy or replace means no approval", now a check).

## Hypotheses (pre-registered)

Windows as in A-030: **S0** 10 minutes of steady state; **R1** from the
update patch to rollout complete plus 2 minutes; **U1** from the v0.4.0
apply approval to the apply job's end, split by the watcher into **U1a**
control plane and **U1b** node pool. The probe: two
pods, one 32-token completion about every 7.5 s in total.

- **H1 (G1)**: the rolling update of the model under probe loses no
  request: 0 non-200 in R1, first try 100 %.
- **H2 (G1)**: p95 in R1 at most 1.25 times p95 in S0.
- **H4 (control plane)**: 0 non-200 in U1a; probe gaps over 15 s reported
  apart, never counted as successes.
- **H5 (node pool)**: 0 non-200 in U1b, at least one Ready replica in every
  30-second line of the watcher, one node at the end, on 1.37.
- **H6 (gate)**: the plan of v0.4.0 is in place only (plan-guard passes)
  and `az aks get-upgrades` lists 1.37 before the dispatch.
- **H7 (weights)**: every model pod of the session (2 at the start, 2 in
  R1, the ones U1b moves) reads its weights from `az://` with the Hub off and is
  Ready within 10 minutes of its creation.
- **H8 (ADR 0002 in the real cluster)**: every model pod carries the
  label `azure.workload.identity/use=true` and `AZURE_FEDERATED_TOKEN_FILE`;
  the probe pods carry neither.
- **H9 (cost)**: the session's actual cost, read in Cost analysis by tag
  `session=Z-001`, is at most 1.50 USD, all of it credit: the card is charged 0.

Observations, no pass/fail: **O1** durations (create, each U1 phase, drain
per node); **O2** minutes with one Ready replica in U1b, and how many times each
  replica moved; **O3** weight load
time per pod; **O4** what AKS does that EKS did not (and the reverse).

## The clock

Printed once when the apply is approved (Cloud Shell or optim-dev):

    read -rp 'Apply approved at (UTC, HH:MM): ' T; T0=$(date -u -d "today $T" +%s); for s in "platform Healthy by:35" "model Ready by:50" "operator update by:65" "v0.4.0 dispatched by:85" "teardown start:150" "destroy dispatched:160" "LIMIT:180"; do printf '%-26s %s UTC\n' "${s%:*}" "$(date -u -d @$((T0 + ${s##*:} * 60)) +%H:%M)"; done

Rules, as A-030:

- A step that would start after its time is skipped and recorded as not
  done; the protocol is never shortened to fit.
- **Teardown starts at apply + 2 h 30 min whatever is running**, except a
  running Terraform apply, which is never cancelled: the teardown starts when
  it ends and the overrun is recorded.
- plan-guard refusing v0.4.0: G2 not done.
- The agent sets reminders in the thread at apply + 1 h 25 min, + 2 h 15 min,
  + 2 h 30 min and + 3 h 00 min.

Expected timeline:

| From apply | Step |
|---|---|
| + 12 min | cluster and pools created |
| + 30 | Argo CD, label policy and operator Healthy |
| + 45 | 2 replicas Ready (image ~1.8 GB per node, weights from Blob) |
| + 55 | S0 done, operator update patched |
| + 65 | rollout complete |
| + 75 | v0.4.0 dispatched and approved |
| + 120 | control plane and node on 1.37 |
| + 130 | SLIs read; teardown |
| + 145 | destroy done, TEARDOWN CLEAN |

## 0. Days before (cost 0, no cluster)

0a. **Account.** A new Azure free account (the 200 USD credit lasts 30 days:
open it only when the session is near). In the portal, open Cloud Shell,
Bash, "No storage account required".

0b. **Repository in Cloud Shell**:

    git clone https://github.com/MicheleCampi/aks-llm-inference-platform ~/aks && cd ~/aks

0c. **Preflight** (read-only):

    cd ~/aks && scripts/preflight.sh swedencentral

Every line PASS. On FAIL:
- *region*: another region where the preflight passes (`spaincentral`,
  `westeurope` had the size on 2026-12-23), and that region in 0d.
- *provider*: run the free command it prints, then the preflight again.
- *quota*: the session needs 4 vCPU, all that a free trial gives and
  [cannot raise](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/azure-subscription-service-limits).
  Something else is using it: find it, the session does not start.
- *aks*: record the minors offered; the session needs a pair N, N+1.

**The subscription stays a free trial.** Its spending limit stops everything
when the credit ends, so the card is never charged. Upgrading to
pay-as-you-go would remove that limit: not part of this session.

0d. **Bootstrap** (Cloud Shell, asks "yes" once; free or cents a month):

    cd ~/aks && scripts/bootstrap.sh swedencentral

No budget resource on a free trial (not supported there); the script says
so. It prints a block of `gh secret set` lines: run that block on optim-dev.

0e. **GitHub environments** (repository Settings > Environments, one click
at a time): `azure-live` with required reviewer MicheleCampi, and
`models-stage`. Required reviewers need the repository public.

0f. **Weights** (optim-dev; free):

    gh workflow run models-stage.yml -R MicheleCampi/aks-llm-inference-platform -f revision=7ae557604adf67be50417f59c2c2f167def9a775

Expected at the end of the job: 7 files, ~1.0 GB, under
`qwen--qwen2.5-0.5b-instruct/7ae5576...`.

0g. **Prices read again**: the three `price` lines of 0c, written in the
budget line before approval.

## 1. Apply v0.3.0 and start the watcher (apply + 0 to + 15 min)

optim-dev, one line:

    gh workflow run apply.yml -R MicheleCampi/aks-llm-inference-platform --ref v0.3.0 -f session=Z-001 && sleep 5 && gh workflow run session-watch.yml -R MicheleCampi/aks-llm-inference-platform --ref v0.3.0 -f session=Z-001 -f minutes=180

Approve both in the Actions page (the apply first: that minute is T0, then
print the clock). The apply job prints `sub: repo:...:environment:azure-live`;
if Entra refuses the login (AADSTS70021), the subject differs from the
federated credential's: stop, record, nothing was created.

## 2. Platform (by apply + 35 min)

Cloud Shell, after the apply job is green:

    cd ~/aks && git checkout -q v0.3.0 && scripts/bootstrap-gitops.sh v0.3.0

Expected last line: `DONE: platform Healthy at v0.3.0`.

## 3. Model and probe (by apply + 50 min)

Cloud Shell:

    cd ~/aks && tests/session/render.sh | kubectl apply -f - && until [ "$(kubectl -n inference-test get pods -l app=qwen-0-5b-cpu --no-headers 2>/dev/null | grep -c ' 1/1 ')" = 2 ]; do echo "$(date -u +%T) $(kubectl -n inference-test get pods -l app=qwen-0-5b-cpu --no-headers 2>/dev/null | awk '{print $2"/"$3}' | paste -sd' ')"; sleep 15; done && kubectl -n inference-test get pods -o wide && kubectl apply -f tests/session/probe.yaml

If a replica is not Ready after 10 minutes, one diagnostic command:

    kubectl -n inference-test logs -l app=qwen-0-5b-cpu --tail=40 --prefix | grep -iE 'runai|azure|az://|credential|token|denied|403|error' | tail -20

H8, one command (model pods labelled and with the token file, probes not):

    for p in $(kubectl -n inference-test get pods -o name); do echo "$p label=$(kubectl -n inference-test get $p -o jsonpath='{.metadata.labels.azure\.workload\.identity/use}') tokenfile=$(kubectl -n inference-test get $p -o jsonpath='{.spec.containers[0].env[?(@.name=="AZURE_FEDERATED_TOKEN_FILE")].value}')"; done

Then 10 minutes of S0. Meanwhile, H6:

    az aks get-upgrades -g rg-aks-llm-session -n aks-llm --query 'controlPlaneProfile.upgrades[].kubernetesVersion' -o tsv

## 4. G1: rolling update of the model (by apply + 65 min)

Cloud Shell. A merge patch replaces the whole `env` list, so it carries
every variable of model.yaml plus the new one; the account name is read
again from the running spec:

    A=$(kubectl -n inference-test get vllmservice qwen-0-5b-cpu -o jsonpath='{.spec.env[?(@.name=="AZURE_STORAGE_ACCOUNT_NAME")].value}') && kubectl -n inference-test patch vllmservice qwen-0-5b-cpu --type merge -p "{\"spec\":{\"env\":[{\"name\":\"VLLM_CPU_KVCACHE_SPACE\",\"value\":\"1\"},{\"name\":\"HF_HUB_OFFLINE\",\"value\":\"1\"},{\"name\":\"AZURE_STORAGE_ACCOUNT_NAME\",\"value\":\"$A\"},{\"name\":\"Z001_ROLLOUT\",\"value\":\"1\"}]}}" && echo "R1 from $(date -u +%FT%TZ)" && kubectl -n inference-test rollout status deploy/qwen-0-5b-cpu --timeout=30m && echo "rollout complete $(date -u +%FT%TZ)"

R1 ends 2 minutes after `rollout complete`.

## 5. G2: v0.4.0 in place (dispatch by apply + 85 min)

optim-dev:

    gh workflow run apply.yml -R MicheleCampi/aks-llm-inference-platform --ref v0.4.0 -f session=Z-001

U1 starts at the approval. The job's plan step must print only `update`
lines and pass the guard. The watcher records the phases; nothing to type
until the job ends (about 40-50 minutes).

## 6. SLIs, then teardown (from apply + 2 h 30 min at the latest)

Cloud Shell, the model and probe first, so the destroy finds only what
Terraform made:

    kubectl delete ns inference-test --wait=true && echo "namespace gone $(date -u +%FT%TZ)"

optim-dev, the destroy (from v0.4.0 if section 5 ran, else v0.3.0):

    gh workflow run destroy.yml -R MicheleCampi/aks-llm-inference-platform --ref v0.4.0 -f session=Z-001

After the destroy job, Cloud Shell:

    cd ~/aks && scripts/verify-teardown.sh Z-001

Must print `TEARDOWN CLEAN`. The bootstrap stays (storage, cents a month).

The record (optim-dev; the watcher stops 3 minutes after the namespace is
gone): download it, then the SLIs per window with the times read from
`watch.log` and the job logs:

    cd ~/aks-z001 2>/dev/null || { gh repo clone MicheleCampi/aks-llm-inference-platform ~/aks-z001 && cd ~/aks-z001; } && gh run download -R MicheleCampi/aks-llm-inference-platform -n session-Z-001-watch -D ~/z001 && wc -l ~/z001/probe.jsonl ~/z001/watch.log

    read -rp 'S0 from: ' A; read -rp 'S0 to: ' B; read -rp 'R1 to: ' C; read -rp 'U1 from: ' D; read -rp 'U1a to: ' E; read -rp 'U1 to: ' G; for w in "S0 $A $B" "R1 $B $C" "U1a $D $E" "U1b $E $G" "U1 $D $G"; do set -- $w; echo "== $1"; python3 scripts/gameday-sli.py ~/z001/probe.jsonl --from "$2" --to "$3"; done

The next day: Cost analysis in the portal, filter tag `session = Z-001`,
daily view (H9). Evidence in `docs/evidence/session-z001-<date>.md`.

## Stop conditions

- **Apply + 2 h 30 min**: teardown, whatever is running, except a running
  Terraform apply.
- The apply of v0.3.0 fails: read the error, destroy from v0.3.0, record.
- Platform not Healthy 20 minutes after bootstrap-gitops starts and the
  cause not found in 15: record, teardown.
- 2 replicas not Ready 20 minutes after the model apply: record (H7
  refuted, with the diagnostic), teardown.
- Rollout not complete 30 minutes after the patch: record, `kubectl -n
  inference-test rollout undo deploy/qwen-0-5b-cpu`, G2 only if the clock
  allows.
- plan-guard refuses v0.4.0, or H6 lists no 1.37: G2 not done.
