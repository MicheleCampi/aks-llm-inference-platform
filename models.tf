# The model's identity (ADR 0003). The same shape as EKS Pod Identity in
# eks modules/eks/models.tf and GKE Workload Identity: one ServiceAccount of
# one namespace may read the weights, nothing else in the cluster can.
#
# Azure does it in three objects:
#  1. a user-assigned managed identity, the Entra principal that holds the
#     role;
#  2. a federated credential on it, trusting tokens that the cluster's OIDC
#     issuer signs for exactly system:serviceaccount:<ns>:<name>;
#  3. a role assignment, Storage Blob Data Reader on the models container
#     only (not the account): read blobs, list them, nothing more.
# In the pod, the Workload ID webhook projects the ServiceAccount token and
# sets AZURE_CLIENT_ID, AZURE_TENANT_ID and AZURE_FEDERATED_TOKEN_FILE; the
# Run:ai streamer's DefaultAzureCredential exchanges the token. The webhook
# acts only on pods labelled azure.workload.identity/use=true, a label the
# operator cannot set: gitops/platform adds it (ADR 0002).

locals {
  models_namespace       = split("/", var.models_service_account)[0]
  models_service_account = split("/", var.models_service_account)[1]
  # Container scope: a role here covers the blobs of this container only.
  models_container_scope = "${var.models_storage_account_id}/blobServices/default/containers/${var.models_container}"
}

resource "azurerm_user_assigned_identity" "model_reader" {
  name                = "id-aks-llm-model-reader"
  location            = data.azurerm_resource_group.session.location
  resource_group_name = data.azurerm_resource_group.session.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "model_reader" {
  name                      = "aks-llm-${local.models_namespace}-${local.models_service_account}"
  user_assigned_identity_id = azurerm_user_assigned_identity.model_reader.id
  issuer                    = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = "system:serviceaccount:${local.models_namespace}:${local.models_service_account}"
  audience                  = ["api://AzureADTokenExchange"]
}

# The CI identity may create this assignment only because bootstrap/ gave it
# Role Based Access Control Administrator on the models account with a
# condition: it can assign (and remove) Storage Blob Data Reader to a service
# principal, and no other role.
resource "azurerm_role_assignment" "model_reader" {
  scope                = local.models_container_scope
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.model_reader.principal_id
  principal_type       = "ServicePrincipal"
}
