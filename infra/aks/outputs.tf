output "cluster_name" {
  value = azurerm_kubernetes_cluster.aks.name
}

output "resource_group" {
  value = azurerm_resource_group.aks.name
}

output "dagster_identity_client_id" {
  description = "Goes into the Helm values as ServiceAccount annotation azure.workload.identity/client-id"
  value       = azurerm_user_assigned_identity.dagster.client_id
}

output "get_credentials" {
  value = "az aks get-credentials -g ${azurerm_resource_group.aks.name} -n ${azurerm_kubernetes_cluster.aks.name}"
}
