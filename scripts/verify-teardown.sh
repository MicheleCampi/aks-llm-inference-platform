#!/usr/bin/env bash
# After destroy.yml, from Azure Cloud Shell as the subscription owner: nothing
# of the session still bills. The CI identity cannot see the node resource
# group AKS creates (MC_...), so this check is the owner's.
#   - the session group is empty (it stays: it belongs to bootstrap/)
#   - no node resource group (MC_*) is left
#   - no resource anywhere carries the session tag
#   - no managed disk or public IP in the subscription (what bills by the
#     hour when a node group is left behind)
# Prints TEARDOWN CLEAN or what is left. Usage: scripts/verify-teardown.sh SESSION
set -uo pipefail
S=${1:?usage: $0 SESSION (e.g. Z-001)}
left=0
# n QUERY az-args...: the count, or ERR if az failed (an error is never "0").
n() { local q=$1 c; shift; c=$(az "$@" --query "$q" -o tsv 2>/dev/null); echo "${c:-ERR}"; }
c=$(n 'length(@)' resource list -g rg-aks-llm-session); echo "session group resources: $c"; [ "$c" = 0 ] || left=1
c=$(n "length([?starts_with(name, 'MC_')])" group list); echo "MC_ groups: $c"; [ "$c" = 0 ] || left=1
c=$(n 'length(@)' resource list --tag "session=$S"); echo "resources tagged session=$S: $c"; [ "$c" = 0 ] || left=1
# Not `az disk list`: the CLI of Cloud Shell wants a resource group there (Z-001).
c=$(n 'length(@)' resource list --resource-type Microsoft.Compute/disks); echo "managed disks: $c"; [ "$c" = 0 ] || left=1
c=$(n 'length(@)' network public-ip list); echo "public IPs: $c"; [ "$c" = 0 ] || left=1
if [ "$left" = 0 ]; then echo "TEARDOWN CLEAN"; else echo "LEFT OVER: read the lines above before anything else"; exit 1; fi
