terraform {
  required_version = ">= 1.10"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.10"
    }
  }
  # No backend block: the first apply has nowhere to put its state yet.
  # scripts/bootstrap.sh then writes backend_override.tf (git-ignored) for the
  # storage account this stack created and migrates the state into it, so a
  # later run (from any Cloud Shell) reads the same state.
}

provider "azurerm" {
  features {}
  # Run once by the subscription owner: it registers, for the whole
  # subscription, the resource providers the cluster stack needs, which the CI
  # identity (Contributor on one resource group) may not do.
  resource_provider_registrations = "core"
  resource_providers_to_register = [
    "Microsoft.ContainerService",
    "Microsoft.Consumption",
  ]
  storage_use_azuread = true
}

provider "azuread" {}
