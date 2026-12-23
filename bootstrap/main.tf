# One-time setup of the subscription, run by its owner from Azure Cloud Shell
# with scripts/bootstrap.sh. Everything here is free or costs cents a month;
# the cluster and its nodes are in the root stack and live only during a
# session. Same role as eks bootstrap/ci-identity.

data "azurerm_client_config" "current" {}
data "azurerm_subscription" "current" {}

locals {
  tags = { project = "aks-llm-inference-platform", session = "Z-000" }
  # Built-in role ids (Azure RBAC built-in roles reference): conditions match
  # role definitions by id, not by name.
  role_blob_data_reader = "2a2b9908-6ea1-4ae2-8e65-a410df84e7d1"
  github_issuer         = "https://token.actions.githubusercontent.com"
  github_audience       = ["api://AzureADTokenExchange"]
}

resource "azurerm_resource_group" "bootstrap" {
  name     = "rg-aks-llm-bootstrap"
  location = var.location
  tags     = local.tags
}

# Created empty here so the CI identity can be Contributor on it and nowhere
# else; the root stack fills it during a session and empties it at destroy.
resource "azurerm_resource_group" "session" {
  name     = "rg-aks-llm-session"
  location = var.location
  tags     = local.tags
}

# Both accounts: Entra ID only (no shared keys, so no key or SAS can leak),
# no public blobs, TLS 1.2, soft delete for 7 days.
resource "azurerm_storage_account" "tfstate" {
  name                            = "aksllmtf${var.suffix}"
  resource_group_name             = azurerm_resource_group.bootstrap.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  blob_properties {
    versioning_enabled = true
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }
  tags = local.tags
}

resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tfstate.id
  container_access_type = "private"
}

resource "azurerm_storage_account" "models" {
  name                            = "aksllmmd${var.suffix}"
  resource_group_name             = azurerm_resource_group.bootstrap.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  blob_properties {
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }
  tags = local.tags
}

resource "azurerm_storage_container" "models" {
  name                  = "models"
  storage_account_id    = azurerm_storage_account.models.id
  container_access_type = "private"
}

# --- CI identities: GitHub OIDC, no client secret (ADR 0003) ---------------
# Two applications, as eks has two roles: the live one builds and destroys
# the cluster, the models one only writes weights.

resource "azuread_application" "ci_live" {
  display_name = "aks-llm-ci-live"
  owners       = [data.azurerm_client_config.current.object_id]
}

resource "azuread_service_principal" "ci_live" {
  client_id = azuread_application.ci_live.client_id
  owners    = [data.azurerm_client_config.current.object_id]
}

# Only jobs that run in the GitHub environment azure-live (apply.yml,
# destroy.yml) get a token Entra accepts for this application.
resource "azuread_application_federated_identity_credential" "ci_live" {
  application_id = azuread_application.ci_live.id
  display_name   = "github-environment-azure-live"
  issuer         = local.github_issuer
  subject        = "repo:${var.github_repository}:environment:azure-live"
  audiences      = local.github_audience
}

resource "azuread_application" "ci_models" {
  display_name = "aks-llm-ci-models"
  owners       = [data.azurerm_client_config.current.object_id]
}

resource "azuread_service_principal" "ci_models" {
  client_id = azuread_application.ci_models.client_id
  owners    = [data.azurerm_client_config.current.object_id]
}

resource "azuread_application_federated_identity_credential" "ci_models" {
  application_id = azuread_application.ci_models.id
  display_name   = "github-environment-models-stage"
  issuer         = local.github_issuer
  subject        = "repo:${var.github_repository}:environment:models-stage"
  audiences      = local.github_audience
}

# --- What each identity may do ---------------------------------------------

# Live: everything inside the session group, nothing outside it. Contributor
# cannot write role assignments.
resource "azurerm_role_assignment" "ci_live_session" {
  scope                = azurerm_resource_group.session.id
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.ci_live.object_id
  principal_type       = "ServicePrincipal"
}

# Live: the cluster stack's state, read and written with Entra ID.
resource "azurerm_role_assignment" "ci_live_state" {
  scope                = azurerm_storage_container.tfstate.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azuread_service_principal.ci_live.object_id
  principal_type       = "ServicePrincipal"
}

# Live: the one role assignment the cluster stack makes (the model reader
# identity on the models container). Delegated with a condition: it may
# create and delete assignments of Storage Blob Data Reader to service
# principals, on this account, and nothing else. Without the condition this
# role could grant itself Owner of the account.
resource "azurerm_role_assignment" "ci_live_assign_reader" {
  scope                = azurerm_storage_account.models.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azuread_service_principal.ci_live.object_id
  principal_type       = "ServicePrincipal"
  condition_version    = "2.0"
  condition            = <<-EOT
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
     )
     OR
     (
      @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.role_blob_data_reader}}
      AND
      @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}
     )
    )
    AND
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
     )
     OR
     (
      @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.role_blob_data_reader}}
      AND
      @Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}
     )
    )
  EOT
}

# Models: write the weights, in the models container only.
resource "azurerm_role_assignment" "ci_models_write" {
  scope                = azurerm_storage_container.models.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azuread_service_principal.ci_models.object_id
  principal_type       = "ServicePrincipal"
}

# The person running the session: Kubernetes admin through Entra ID and
# Azure RBAC on the clusters of the session group (the cluster has no local
# admin account). Owner of the subscription alone does not give it: Owner
# has no Kubernetes data actions.
resource "azurerm_role_assignment" "operator_k8s_admin" {
  scope                = azurerm_resource_group.session.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}

# The same person reads and writes the bootstrap's own state (it lives in the
# tfstate container after scripts/bootstrap.sh migrates it there): Owner has
# no blob data actions, and the account takes Entra ID only.
resource "azurerm_role_assignment" "operator_state" {
  scope                = azurerm_storage_container.tfstate.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Live: read what the session watcher records (scripts/session-watch.sh,
# workflow session-watch): the cluster and its pools through ARM, nodes, pods,
# their logs and events through Kubernetes (Azure RBAC data actions). No
# write, no secrets, no exec. A custom role because the built-in RBAC Reader
# has no nodes and the next one up (RBAC Writer) writes.
resource "azurerm_role_definition" "session_watcher" {
  name        = "aks-llm-session-watcher"
  scope       = azurerm_resource_group.session.id
  description = "Read-only view of the session cluster for the CI watcher: nodes, pods and their logs, events, deployments."
  permissions {
    actions = [
      "Microsoft.ContainerService/managedClusters/read",
      "Microsoft.ContainerService/managedClusters/agentPools/read",
      "Microsoft.ContainerService/managedClusters/listClusterUserCredential/action",
    ]
    data_actions = [
      "Microsoft.ContainerService/managedClusters/nodes/read",
      "Microsoft.ContainerService/managedClusters/pods/read",
      "Microsoft.ContainerService/managedClusters/events/read",
      "Microsoft.ContainerService/managedClusters/apps/deployments/read",
      "Microsoft.ContainerService/managedClusters/apps/replicasets/read",
      "Microsoft.ContainerService/managedClusters/policy/poddisruptionbudgets/read",
    ]
  }
  assignable_scopes = [azurerm_resource_group.session.id]
}

resource "azurerm_role_assignment" "ci_live_watcher" {
  scope              = azurerm_resource_group.session.id
  role_definition_id = azurerm_role_definition.session_watcher.role_definition_resource_id
  principal_id       = azuread_service_principal.ci_live.object_id
  principal_type     = "ServicePrincipal"
}

# --- Cost alert -------------------------------------------------------------

resource "azurerm_consumption_budget_resource_group" "session" {
  count             = var.enable_budget ? 1 : 0
  name              = "aks-llm-session"
  resource_group_id = azurerm_resource_group.session.id
  amount            = var.budget_amount
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start
  }

  # contact_roles, not an address: the owners of the group get the mail, and
  # no address is written in a public repository.
  notification {
    enabled        = true
    threshold      = 50
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Actual"
    contact_roles  = ["Owner"]
  }
  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Actual"
    contact_roles  = ["Owner"]
  }
  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Forecasted"
    contact_roles  = ["Owner"]
  }

  lifecycle {
    # A later run in another month must not move the start (Azure refuses
    # to change it to an earlier month, and nothing gains from moving it).
    ignore_changes = [time_period]
  }
}
