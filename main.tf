data "azurerm_client_config" "current" {}

# Created empty by bootstrap/ (with its budget); this stack only fills it.
data "azurerm_resource_group" "session" {
  name = var.resource_group_name
}

locals {
  tags = {
    project = "aks-llm-inference-platform"
    session = var.session
  }
}

resource "azurerm_kubernetes_cluster" "this" {
  name = "aks-llm"
  # Not the resource group's region: that one (Sweden Central) refused new
  # clusters on 2026-12-24, and a group may hold resources of other regions.
  location            = var.location
  resource_group_name = data.azurerm_resource_group.session.name
  dns_prefix          = "aks-llm"
  # Free tier: no control plane charge and no uptime SLA, the honest choice for
  # a session of hours (EKS charges 0.10 USD/h for its control plane, GKE has
  # one zonal cluster free per billing account).
  sku_tier           = "Free"
  kubernetes_version = var.kubernetes_version

  # Upgrades happen when a release tag says so, never on Azure's schedule: no
  # automatic channel, and no node image updates during a session.
  automatic_upgrade_channel = null
  node_os_upgrade_channel   = "None"

  # Identities without secrets (ADR 0003): pods exchange a projected
  # ServiceAccount token for an Entra token (Workload ID, through the
  # cluster's OIDC issuer), people log in with Entra ID and Azure RBAC, and
  # the cluster's local admin account is off.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true
  local_account_disabled    = true
  azure_active_directory_role_based_access_control {
    azure_rbac_enabled = true
    tenant_id          = data.azurerm_client_config.current.tenant_id
  }

  # Nothing the session does not use: every add-on is pods on the one system
  # node, and some (Azure Policy, Defender, monitoring) also bill.
  azure_policy_enabled             = false
  http_application_routing_enabled = false
  image_cleaner_enabled            = false
  run_command_enabled              = false
  storage_profile {
    blob_driver_enabled         = false
    disk_driver_enabled         = false
    file_driver_enabled         = false
    snapshot_controller_enabled = false
  }

  identity {
    type = "SystemAssigned"
  }

  # Node auto-provisioning off: AKS's managed Karpenter would be the closest
  # match of the EKS stack, but here the nodes are two fixed pools, so the
  # upgrade under test is AKS's own node pool upgrade (surge, cordon, drain),
  # the part of AKS a team without Karpenter runs.
  node_provisioning_profile {
    mode = "Manual"
  }

  # Azure CNI overlay with the Cilium data plane: pods get addresses from a
  # private overlay range, not from the VNet, and Cilium enforces the
  # NetworkPolicy the operator writes for each model (ingress only from the
  # client label). The VNet is the one AKS manages in its node resource
  # group: the CI identity needs no Network Contributor role on a subnet.
  # Outbound through the cluster's Standard Load Balancer (no NAT gateway:
  # it would bill by the hour, like the NAT of the EKS stack).
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.0.0.0/16"
    dns_service_ip      = "10.0.0.10"
  }

  # The system pool. Without a model pool (model_node_count = 0, the default:
  # ADR 0004) it is one untainted node that runs everything. With one, platform
  # controllers only: only_critical_addons_enabled
  # taints it CriticalAddonsOnly=true:NoSchedule, the same taint key as the
  # EKS system node group, so the same tolerations work on both
  # (gitops/argocd, the operator, the probe). The label is the EKS one too.
  default_node_pool {
    name                         = "system"
    vm_size                      = var.system_vm_size
    node_count                   = 1
    orchestrator_version         = var.kubernetes_version
    only_critical_addons_enabled = var.model_node_count > 0
    zones                        = var.system_zone == "none" ? null : [var.system_zone]
    max_pods                     = 50
    os_disk_size_gb              = 64
    os_disk_type                 = "Managed"
    temporary_name_for_rotation  = "systemtmp"
    node_labels = {
      "platform.michelecampi.dev/pool" = "system"
    }
    # A system pool cannot use maxUnavailable (AKS refuses it): its upgrade
    # always surges one node, so the session needs quota for it.
    upgrade_settings {
      max_surge                     = "1"
      drain_timeout_in_minutes      = 30
      node_soak_duration_in_minutes = 0
    }
    tags = local.tags
  }

  tags = local.tags

  # Region, zone and size count at creation only. Without this, an upgrade
  # dispatched with other values would plan a replacement.
  lifecycle {
    ignore_changes = [location, default_node_pool[0].zones, default_node_pool[0].vm_size]
  }
}

# The model pool: one vLLM CPU replica per node, one node per zone. Absent by
# default: it needs 8 vCPU of quota, a free trial has 4 (ADR 0004).
resource "azurerm_kubernetes_cluster_node_pool" "model" {
  count                 = var.model_node_count > 0 ? 1 : 0
  name                  = "model"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.this.id
  mode                  = "User"
  vm_size               = var.model_vm_size
  node_count            = var.model_node_count
  orchestrator_version  = var.kubernetes_version
  zones                 = var.zones
  # AKS reserves for the kubelet the lesser of 20 MB per pod slot + 50 MB
  # and 25 % of memory. At the default of 250 pod slots that is 2 GB of an
  # 8 GB node, and a 6 Gi replica does not fit. 30 slots reserve 650 MB:
  # about 7.25 GB allocatable (AKS docs, node resource reservations).
  max_pods        = 30
  os_disk_size_gb = 64
  os_disk_type    = "Managed"
  node_labels = {
    "platform.michelecampi.dev/pool" = "model"
  }
  upgrade_settings {
    # The provider takes one of the two (they conflict): surge by default,
    # maxUnavailable only in the no-quota fallback.
    max_surge                     = var.model_pool_max_unavailable == "0" ? var.model_pool_max_surge : null
    max_unavailable               = var.model_pool_max_unavailable == "0" ? null : var.model_pool_max_unavailable
    drain_timeout_in_minutes      = 30
    node_soak_duration_in_minutes = 0
  }
  tags = local.tags

  lifecycle {
    precondition {
      condition     = (var.model_pool_max_surge == "0") != (var.model_pool_max_unavailable == "0")
      error_message = "Exactly one of model_pool_max_surge and model_pool_max_unavailable is not \"0\": AKS needs one of them to make progress, and both would change the protocol of the session."
    }
  }
}
