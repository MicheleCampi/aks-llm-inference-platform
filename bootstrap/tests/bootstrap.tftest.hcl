# Tests (apply against mocked providers: nothing reaches Azure) of the bootstrap with mocked providers: what each identity
# may do, and nothing that would leak a key or an address.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "00000000-0000-0000-0000-000000000001"
      object_id = "00000000-0000-0000-0000-00000000000a"
    }
  }
  mock_data "azurerm_subscription" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000000"
    }
  }
}

mock_provider "azuread" {}

# Azure ids have a shape the provider parses: the mocks give each one.
override_resource {
  target = azuread_application.ci_live
  values = { id = "/applications/00000000-0000-0000-0000-0000000000b1", client_id = "00000000-0000-0000-0000-0000000000c1" }
}
override_resource {
  target = azuread_application.ci_models
  values = { id = "/applications/00000000-0000-0000-0000-0000000000b2", client_id = "00000000-0000-0000-0000-0000000000c2" }
}
override_resource {
  target = azuread_service_principal.ci_live
  values = { object_id = "00000000-0000-0000-0000-0000000000d1" }
}
override_resource {
  target = azuread_service_principal.ci_models
  values = { object_id = "00000000-0000-0000-0000-0000000000d2" }
}
override_resource {
  target = azurerm_role_definition.session_watcher
  values = { role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/00000000-0000-0000-0000-0000000000e1" }
}
override_resource {
  target = azurerm_resource_group.bootstrap
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap" }
}
override_resource {
  target = azurerm_resource_group.session
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-session" }
}
override_resource {
  target = azurerm_storage_account.tfstate
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap/providers/Microsoft.Storage/storageAccounts/aksllmtf0123abcd" }
}
override_resource {
  target = azurerm_storage_account.models
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap/providers/Microsoft.Storage/storageAccounts/aksllmmd0123abcd" }
}
override_resource {
  target = azurerm_storage_container.tfstate
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap/providers/Microsoft.Storage/storageAccounts/aksllmtf0123abcd/blobServices/default/containers/tfstate" }
}
override_resource {
  target = azurerm_storage_container.models
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-llm-bootstrap/providers/Microsoft.Storage/storageAccounts/aksllmmd0123abcd/blobServices/default/containers/models" }
}

variables {
  suffix       = "0123abcd"
  budget_start = "2026-12-01T00:00:00Z"
}

run "storage_is_entra_only" {
  command = apply

  assert {
    condition     = !azurerm_storage_account.tfstate.shared_access_key_enabled && !azurerm_storage_account.models.shared_access_key_enabled
    error_message = "No shared keys: no key or SAS token exists to leak."
  }
  assert {
    condition     = !azurerm_storage_account.tfstate.allow_nested_items_to_be_public && !azurerm_storage_account.models.allow_nested_items_to_be_public
    error_message = "No public blobs."
  }
  assert {
    condition     = azurerm_storage_account.tfstate.min_tls_version == "TLS1_2" && azurerm_storage_account.models.min_tls_version == "TLS1_2"
    error_message = "TLS 1.2 at least."
  }
  assert {
    condition     = azurerm_storage_account.tfstate.blob_properties[0].versioning_enabled
    error_message = "State blobs are versioned: a bad write can be rolled back."
  }
}

run "github_federation_is_per_environment" {
  command = apply

  assert {
    condition     = azuread_application_federated_identity_credential.ci_live.subject == "repo:MicheleCampi@215741962/aks-llm-inference-platform@1508710204:environment:azure-live"
    error_message = "Only jobs in environment azure-live may act as the live identity."
  }
  assert {
    condition     = azuread_application_federated_identity_credential.ci_models.subject == "repo:MicheleCampi@215741962/aks-llm-inference-platform@1508710204:environment:models-stage"
    error_message = "Only jobs in environment models-stage may write weights."
  }
  assert {
    condition     = azuread_application_federated_identity_credential.ci_live.issuer == "https://token.actions.githubusercontent.com"
    error_message = "GitHub's OIDC issuer."
  }
}

run "least_privilege" {
  command = apply

  assert {
    condition     = azurerm_role_assignment.ci_live_session.role_definition_name == "Contributor" && azurerm_role_assignment.ci_live_session.scope == azurerm_resource_group.session.id
    error_message = "Live identity: Contributor on the session group only."
  }
  assert {
    condition     = azurerm_role_assignment.ci_live_assign_reader.scope == azurerm_storage_account.models.id && strcontains(azurerm_role_assignment.ci_live_assign_reader.condition, "2a2b9908-6ea1-4ae2-8e65-a410df84e7d1")
    error_message = "Role assignment rights only on the models account, conditioned on Storage Blob Data Reader."
  }
  assert {
    condition     = length(regexall("GuidEquals \\{[0-9a-f-]+\\}", azurerm_role_assignment.ci_live_assign_reader.condition)) == 2 && length(regexall("GuidEquals \\{2a2b9908-6ea1-4ae2-8e65-a410df84e7d1\\}", azurerm_role_assignment.ci_live_assign_reader.condition)) == 2
    error_message = "The condition names one role, Storage Blob Data Reader, for both write and delete."
  }
  assert {
    condition     = azurerm_role_assignment.ci_models_write.role_definition_name == "Storage Blob Data Contributor" && azurerm_role_assignment.ci_models_write.scope == azurerm_storage_container.models.id
    error_message = "Models identity: write blobs in the models container, nothing else."
  }
}

run "watcher_reads_only" {
  command = apply

  assert {
    condition     = alltrue([for a in azurerm_role_definition.session_watcher.permissions[0].data_actions : endswith(a, "/read")])
    error_message = "The watcher's Kubernetes rights are reads only (no write, no exec)."
  }
  assert {
    condition     = length([for a in azurerm_role_definition.session_watcher.permissions[0].data_actions : a if strcontains(a, "secrets")]) == 0
    error_message = "The watcher cannot read Secrets."
  }
  assert {
    condition     = azurerm_role_definition.session_watcher.assignable_scopes == tolist([azurerm_resource_group.session.id])
    error_message = "The custom role exists for the session group only."
  }
}

run "budget_mails_owners_not_an_address" {
  command = apply

  assert {
    condition     = alltrue([for n in azurerm_consumption_budget_resource_group.session[0].notification : n.contact_roles == tolist(["Owner"]) && length(coalesce(n.contact_emails, [])) == 0])
    error_message = "Budget alerts go to the group's owners; no address in a public repo."
  }
  assert {
    condition     = azurerm_consumption_budget_resource_group.session[0].amount == 5
    error_message = "The cap proposed for the session."
  }
}

run "budget_can_be_off" {
  command = apply
  variables {
    enable_budget = false
  }

  assert {
    condition     = length(azurerm_consumption_budget_resource_group.session) == 0
    error_message = "An offer without Cost Management budgets must not block the bootstrap."
  }
}

run "refuses_bad_suffix" {
  command = plan
  variables {
    suffix = "ABC"
  }
  expect_failures = [var.suffix]
}
