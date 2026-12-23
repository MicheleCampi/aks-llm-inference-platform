output "cluster_name" {
  value = azurerm_kubernetes_cluster.this.name
}

output "kubernetes_version" {
  description = "Control plane version AKS runs (the patch it chose for the minor alias)."
  value       = azurerm_kubernetes_cluster.this.current_kubernetes_version
}

output "oidc_issuer_url" {
  value = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "model_reader_client_id" {
  description = "Client id for the azure.workload.identity/client-id annotation of the model's ServiceAccount (tests/session/render.sh reads it with az)."
  value       = azurerm_user_assigned_identity.model_reader.client_id
}
