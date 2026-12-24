# Plan-time tests of the cluster stack with a mocked provider: no Azure
# account, no cost. They pin the choices the session and the ADRs rely on,
# so a later edit that breaks one fails in CI instead of in a session.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "00000000-0000-0000-0000-000000000001"
      client_id = "00000000-0000-0000-0000-000000000002"
    }
  }
  mock_data "azurerm_resource_group" {
    defaults = {
      name     = "rg-aks-llm-session"
      location = "swedencentral"
      id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-session"
    }
  }
}

variables {
  session                   = "Z-000"
  models_storage_account_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap/providers/Microsoft.Storage/storageAccounts/aksllmmd0123abcd"
}

run "cluster_defaults" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.sku_tier == "Free"
    error_message = "Free tier: no control plane charge for a session of hours."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.kubernetes_version == "1.36" && azurerm_kubernetes_cluster.this.default_node_pool[0].orchestrator_version == "1.36"
    error_message = "Control plane and node pool are on this release's minor: 1.36, moved to 1.37 by v0.4.1."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.automatic_upgrade_channel == null && azurerm_kubernetes_cluster.this.node_os_upgrade_channel == "None"
    error_message = "No upgrade on Azure's schedule during a session."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.oidc_issuer_enabled && azurerm_kubernetes_cluster.this.workload_identity_enabled
    error_message = "Workload ID needs the OIDC issuer and the webhook (ADR 0003)."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.local_account_disabled && azurerm_kubernetes_cluster.this.azure_active_directory_role_based_access_control[0].azure_rbac_enabled
    error_message = "People log in with Entra ID and Azure RBAC; no local admin kubeconfig (ADR 0003)."
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster.this.network_profile[0].network_plugin == "azure" &&
      azurerm_kubernetes_cluster.this.network_profile[0].network_plugin_mode == "overlay" &&
      azurerm_kubernetes_cluster.this.network_profile[0].network_policy == "cilium" &&
      azurerm_kubernetes_cluster.this.network_profile[0].outbound_type == "loadBalancer"
    )
    error_message = "Azure CNI overlay with Cilium enforcing NetworkPolicy, outbound through the load balancer (no NAT gateway billed by the hour)."
  }
  assert {
    condition     = !azurerm_kubernetes_cluster.this.azure_policy_enabled && length(azurerm_kubernetes_cluster.this.oms_agent) == 0 && length(azurerm_kubernetes_cluster.this.microsoft_defender) == 0
    error_message = "No add-on that bills or that the session does not read."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.node_provisioning_profile[0].mode == "Manual"
    error_message = "Fixed node pools: the upgrade under test is AKS's node pool upgrade."
  }
}

run "one_node_session" {
  command = plan

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.model) == 0 && azurerm_kubernetes_cluster.this.default_node_pool[0].node_count == 1
    error_message = "Default: one node, so node plus surge node stay in a free trial's 4 vCPU (ADR 0004)."
  }
  assert {
    condition     = !azurerm_kubernetes_cluster.this.default_node_pool[0].only_critical_addons_enabled
    error_message = "The one node runs the model too: no CriticalAddonsOnly taint."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].vm_size == "Standard_E2s_v5"
    error_message = "2 vCPU for the quota, 16 GB for three replicas at the peak of a rolling update."
  }
}

run "system_pool" {
  command = plan
  variables {
    model_node_count = 2
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].only_critical_addons_enabled
    error_message = "The system pool is tainted CriticalAddonsOnly, the taint key of the EKS system node group."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].node_labels["platform.michelecampi.dev/pool"] == "system"
    error_message = "The EKS pool label: the same nodeSelector works on both clusters."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].upgrade_settings[0].max_surge == "1"
    error_message = "A system pool cannot use maxUnavailable: it surges one node."
  }
}

run "model_pool" {
  command = plan
  variables {
    model_node_count = 2
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.model[0].max_pods == 30
    error_message = "30 pod slots reserve 650 MB for the kubelet; at the default 250 a 6 Gi replica does not fit on 8 GB."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.model[0].node_count == 2 && toset(azurerm_kubernetes_cluster_node_pool.model[0].zones) == toset(["1", "2"])
    error_message = "Two nodes in two zones, one replica each (zoneSpread Required)."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.model[0].mode == "User" && azurerm_kubernetes_cluster_node_pool.model[0].node_labels["platform.michelecampi.dev/pool"] == "model"
    error_message = "User pool labelled model."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.model[0].upgrade_settings[0].max_surge == "1" && azurerm_kubernetes_cluster_node_pool.model[0].upgrade_settings[0].max_unavailable == null
    error_message = "Default upgrade of the model pool: one surge node, nothing cordoned without a replacement."
  }
}

run "model_reader_identity" {
  command = plan

  assert {
    condition     = azurerm_federated_identity_credential.model_reader.subject == "system:serviceaccount:inference-test:qwen-model-reader"
    error_message = "Only the model's ServiceAccount may exchange its token."
  }
  assert {
    condition     = azurerm_federated_identity_credential.model_reader.audience == tolist(["api://AzureADTokenExchange"])
    error_message = "The audience Workload ID tokens carry."
  }
  assert {
    condition     = azurerm_role_assignment.model_reader.role_definition_name == "Storage Blob Data Reader"
    error_message = "Read only: the pod never writes weights."
  }
  assert {
    condition     = endswith(azurerm_role_assignment.model_reader.scope, "/storageAccounts/aksllmmd0123abcd/blobServices/default/containers/models")
    error_message = "Scope is the models container, not the account or the group."
  }
}

run "version_moves_all_three" {
  command = plan
  variables {
    kubernetes_version = "1.37"
    model_node_count   = 2
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.kubernetes_version == "1.37" && azurerm_kubernetes_cluster.this.default_node_pool[0].orchestrator_version == "1.37" && azurerm_kubernetes_cluster_node_pool.model[0].orchestrator_version == "1.37"
    error_message = "One variable moves control plane and pools: the release tag is the upgrade."
  }
}

run "surge_free_fallback" {
  command = plan
  variables {
    model_node_count           = 2
    model_pool_max_surge       = "0"
    model_pool_max_unavailable = "1"
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.model[0].upgrade_settings[0].max_surge == null && azurerm_kubernetes_cluster_node_pool.model[0].upgrade_settings[0].max_unavailable == "1"
    error_message = "The fallback for a subscription without quota for a surge node."
  }
}

run "refuses_no_progress_upgrade" {
  command = plan
  variables {
    model_node_count           = 2
    model_pool_max_surge       = "0"
    model_pool_max_unavailable = "0"
  }
  expect_failures = [azurerm_kubernetes_cluster_node_pool.model[0]]
}

run "refuses_surge_and_unavailable_together" {
  command = plan
  variables {
    model_node_count           = 2
    model_pool_max_surge       = "1"
    model_pool_max_unavailable = "1"
  }
  expect_failures = [azurerm_kubernetes_cluster_node_pool.model[0]]
}

run "refuses_default_service_account" {
  command = plan
  variables {
    models_service_account = "inference-test/default"
  }
  expect_failures = [var.models_service_account]
}

run "refuses_bad_session" {
  command = plan
  variables {
    session = "A-030"
  }
  expect_failures = [var.session]
}

run "refuses_patch_version" {
  command = plan
  variables {
    kubernetes_version = "1.36.4"
  }
  expect_failures = [var.kubernetes_version]
}

run "refuses_one_model_node" {
  command = plan
  variables {
    model_node_count = 1
  }
  expect_failures = [var.model_node_count]
}
