# Consumed by scripts/bootstrap.sh, which prints them as gh secret set
# commands. They are ids, not credentials: with OIDC there is no secret to
# hand over. They are stored as secrets so GitHub masks them in every log
# (the subscription id is in most of them), as eks masks its account id.

output "tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "subscription_id" {
  value = data.azurerm_subscription.current.subscription_id
}

output "ci_live_client_id" {
  value = azuread_application.ci_live.client_id
}

output "ci_models_client_id" {
  value = azuread_application.ci_models.client_id
}

output "tfstate_resource_group" {
  value = azurerm_resource_group.bootstrap.name
}

output "tfstate_storage_account" {
  value = azurerm_storage_account.tfstate.name
}

output "models_storage_account" {
  value = azurerm_storage_account.models.name
}

output "models_storage_account_id" {
  value = azurerm_storage_account.models.id
}
