# Credentials: GitHub OIDC (ARM_USE_OIDC, ARM_CLIENT_ID, ARM_TENANT_ID,
# ARM_SUBSCRIPTION_ID in the workflow), a federated credential on the CI
# application of bootstrap/: no client secret exists.
provider "azurerm" {
  features {
    resource_group {
      # The session resource group belongs to bootstrap/, not to this stack;
      # the stack only fills and empties it.
      prevent_deletion_if_contains_resources = true
    }
  }
  # The CI identity is Contributor on one resource group only: it may not
  # register resource providers on the subscription. bootstrap/ registers the
  # ones this stack needs, once.
  resource_provider_registrations = "none"
  # Storage accounts have shared keys off: data-plane calls use Entra ID.
  storage_use_azuread = true
}
