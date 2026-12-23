#!/usr/bin/env bash
# Read-only checks of the subscription before any spend (runbook section 0),
# from Azure Cloud Shell (Bash). Changes nothing. One line per check.
#   offer    free trial or pay-as-you-go, and the spending limit (printed, not judged)
#   provider the resource providers the reads below need are registered (a
#            new subscription has none: without them the quota list is empty)
#   region   the VM size can be deployed in the region (new subscriptions
#            are sometimes kept out of some regions)
#   quota    free vCPUs for the session's peak: 1 node + 1 surge node = 4
#            (ADR 0004; the two-pool layout needs 8)
#   aks      both minors of the session are offered, 1.36 upgrades to 1.37
#   prices   the hourly prices the budget line uses, read again today
#   tools    kubectl, kubelogin, terraform, jq in this shell
# Usage: scripts/preflight.sh [REGION]   (default swedencentral)
set -uo pipefail
LOC=${1:-swedencentral}
SIZE=Standard_E2s_v5
FAMILY=standardESv5Family
NEED_VCPU=4
pass=0 fail=0
res() { if [ "$1" = ok ]; then echo "PASS $2"; pass=$((pass + 1)); else echo "FAIL $2"; fail=$((fail + 1)); fi; }

echo "subscription: $(az account show --query '{name:name,state:state}' -o tsv 2>/dev/null | tr '\t' ' ')"

az rest --method get --url "/subscriptions/$(az account show --query id -o tsv)?api-version=2022-12-01" \
  --query '{offer:subscriptionPolicies.quotaId,spendingLimit:subscriptionPolicies.spendingLimit}' -o tsv 2>/dev/null \
  | awk -F'\t' '{print "offer: " $1 ", spending limit: " $2}'

for p in Microsoft.Compute Microsoft.ContainerService; do
  s=$(az provider show -n "$p" --query registrationState -o tsv 2>/dev/null)
  if [ "$s" = Registered ]; then res ok "provider: $p"
  else res no "provider: $p is ${s:-unknown} (free: az provider register -n $p --wait)"; fi
done

r=$(az vm list-skus -l "$LOC" --size "$SIZE" --resource-type virtualMachines --query "[?name=='$SIZE'].restrictions | [0]" -o json 2>/dev/null)
if [ "$r" = "[]" ]; then res ok "region: $SIZE deployable in $LOC"; else res no "region: $SIZE in $LOC restricted or absent: $r (other regions: spaincentral, westeurope)"; fi

quota_lines=0
while IFS=$'\t' read -r name used limit; do
  quota_lines=$((quota_lines + 1))
  free=$((limit - used))
  if [ "$free" -ge "$NEED_VCPU" ]; then res ok "quota: $name $used/$limit, $free free (need $NEED_VCPU)"
  else res no "quota: $name $used/$limit, $free free, need $NEED_VCPU (runbook 0)"; fi
done < <(az vm list-usage -l "$LOC" --query "[?name.value=='cores' || name.value=='$FAMILY'].[name.value,currentValue,limit]" -o tsv 2>/dev/null)
[ "$quota_lines" = 2 ] || res no "quota: $quota_lines of 2 lines read (Total Regional and ESv5 family): the quota is unknown, not free"

v=$(az aks get-versions -l "$LOC" -o json 2>/dev/null)
for m in 1.36 1.37; do
  if jq -e --arg m "$m" '.values[] | select(.version == $m)' >/dev/null <<<"$v"; then
    res ok "aks: $m offered in $LOC ($(jq -r --arg m "$m" '.values[] | select(.version == $m) | [.patchVersions | keys[]] | join(" ")' <<<"$v"))"
  else res no "aks: $m not offered in $LOC"; fi
done
up=$(jq -r '[.values[] | select(.version == "1.36") | .patchVersions[] | .upgrades[]?] | map(select(startswith("1.37"))) | length' <<<"$v" 2>/dev/null)
if [ "${up:-0}" -gt 0 ]; then res ok "aks: 1.36 upgrades to 1.37"; else res no "aks: no 1.36 -> 1.37 upgrade listed"; fi

# Retail prices API (public, no login), USD.
price() {
  curl -fsS "https://prices.azure.com/api/retail/prices?\$filter=$(jq -rn --arg f "$1" '$f|@uri')" \
    | jq -r '.Items[] | select(.type == "Consumption") | "\(.meterName) \(.retailPrice) \(.currencyCode)/\(.unitOfMeasure)"' | sort -u | head -3
}
echo "price VM:   $(price "armRegionName eq '$LOC' and armSkuName eq '$SIZE' and priceType eq 'Consumption' and serviceName eq 'Virtual Machines' and contains(productName, 'Windows') eq false" | grep -v -i 'spot\|low priority' | paste -sd';')"
echo "price disk: $(price "armRegionName eq '$LOC' and serviceName eq 'Storage' and skuName eq 'P6 LRS' and meterName eq 'P6 LRS Disk'" | paste -sd';')"
echo "price IP:   $(price "armRegionName eq '$LOC' and serviceName eq 'Virtual Network' and productName eq 'IP Addresses' and skuName eq 'Standard'" | paste -sd';')"

for t in kubectl kubelogin terraform jq; do
  if command -v "$t" >/dev/null; then res ok "tools: $t"; else res no "tools: $t missing (az aks install-cli for kubectl and kubelogin)"; fi
done

echo "preflight: $pass passed, $fail failed"
[ "$fail" = 0 ]
