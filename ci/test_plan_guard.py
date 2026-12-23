"""Self-test of ci/plan-guard.py: an in-place update passes, a replace and a
delete are refused, and --allow-destroy lets a delete through."""
import json, subprocess, sys, tempfile

def run(changes, *flags):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump({"resource_changes": [{"address": a, "change": {"actions": acts}} for a, acts in changes]}, f)
    return subprocess.run([sys.executable, "ci/plan-guard.py", f.name, *flags], capture_output=True).returncode

assert run([("azurerm_kubernetes_cluster.this", ["update"])]) == 0
assert run([("azurerm_kubernetes_cluster_node_pool.model", ["delete", "create"])]) == 1
assert run([("azurerm_kubernetes_cluster_node_pool.model", ["create", "delete"])]) == 1
assert run([("azurerm_role_assignment.model_reader", ["delete"])]) == 1
assert run([("azurerm_kubernetes_cluster.this", ["delete"])], "--allow-destroy") == 0
print("plan guard ok")
