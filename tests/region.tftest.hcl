# Region, zone and size are chosen when the cluster is created (AKS refuses new
# clusters in a busy region) and never change it afterwards: an upgrade
# dispatched with other values must not plan a replacement. Mocked provider, no cost.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { tenant_id = "00000000-0000-0000-0000-000000000001" }
  }
  mock_data "azurerm_resource_group" {
    defaults = {
      name     = "rg-aks-llm-session"
      location = "swedencentral"
    }
  }
  mock_resource "azurerm_kubernetes_cluster" {
    defaults = {
      id              = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-session/providers/Microsoft.ContainerService/managedClusters/aks-llm"
      oidc_issuer_url = "https://oidc.invalid/issuer/"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-session/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-aks-llm-model-reader"
      principal_id = "00000000-0000-0000-0000-000000000003"
    }
  }
}

variables {
  session                   = "Z-000"
  models_storage_account_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap/providers/Microsoft.Storage/storageAccounts/aksllmmd0123abcd"
}

run "created_in_the_chosen_region" {
  variables {
    location       = "spaincentral"
    system_zone    = "2"
    system_vm_size = "Standard_E2as_v5"
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.location == "spaincentral" && azurerm_user_assigned_identity.model_reader.location == "swedencentral"
    error_message = "The cluster is in the dispatched region, whatever the resource group's is."
  }
}

run "an_upgrade_does_not_move_it" {
  command = plan
  variables {
    location = "westeurope"
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.location == "spaincentral" && azurerm_kubernetes_cluster.this.default_node_pool[0].zones == toset(["2"]) && azurerm_kubernetes_cluster.this.default_node_pool[0].vm_size == "Standard_E2as_v5"
    error_message = "Other values on an existing cluster are ignored, not a replacement."
  }
}

run "european_regions_only" {
  command = plan
  variables {
    location = "eastus"
  }
  expect_failures = [var.location]
}

run "no_arm_no_other_shape" {
  command = plan
  variables {
    system_vm_size = "Standard_E2ps_v5"
    system_zone    = "4"
  }
  expect_failures = [var.system_vm_size, var.system_zone]
}
