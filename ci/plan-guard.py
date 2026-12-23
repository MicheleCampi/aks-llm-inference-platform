#!/usr/bin/env python3
"""Reads `terraform show -json` of a saved plan and refuses one that deletes
or replaces anything, unless --allow-destroy (destroy.yml). The rule of the
EKS sessions ("any destroy or replace in the plan summary means no
approval") written as a check, so an in-place upgrade that would recreate
the cluster or a node pool stops before Terraform touches it.
Prints one line per changed resource and the counts.
"""
import json, sys

allow = "--allow-destroy" in sys.argv
plan = json.load(open([a for a in sys.argv[1:] if not a.startswith("--")][0]))
counts = {"create": 0, "update": 0, "delete": 0, "replace": 0}
bad = []
for rc in plan.get("resource_changes", []):
    acts = rc["change"]["actions"]
    if acts == ["no-op"] or acts == ["read"]:
        continue
    kind = "replace" if "delete" in acts and "create" in acts else acts[0]
    counts[kind] = counts.get(kind, 0) + 1
    print(f"{kind:8} {rc['address']}")
    if kind in ("delete", "replace") and not allow:
        bad.append(rc["address"])
print("plan: {create} to create, {update} to update in place, {replace} to replace, {delete} to delete".format(**counts))
if bad:
    print("REFUSED: the plan deletes or replaces " + ", ".join(bad), file=sys.stderr)
    sys.exit(1)
