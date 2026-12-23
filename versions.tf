terraform {
  required_version = ">= 1.10"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
  }

  # Partial configuration: the storage account, its resource group and the
  # tenant come from -backend-config in .github/workflows/apply.yml (repository
  # secrets), so no account-specific name is committed. State is read and
  # written with Entra ID (use_azuread_auth): the account has shared keys off
  # (bootstrap/main.tf), so there is no storage key to leak. Locking is the
  # blob lease the azurerm backend takes on the state blob.
  backend "azurerm" {
    container_name   = "tfstate"
    key              = "aks-llm-inference-platform.tfstate"
    use_azuread_auth = true
    use_oidc         = true
  }
}
