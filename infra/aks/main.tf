# Compute stack: can be destroyed at any time. Lake + budget live in ../foundation.

resource "azurerm_resource_group" "aks" {
  name     = "rg-dplab-aks"
  location = var.location
  tags     = { project = "data-platform-lab" }
}

resource "azurerm_kubernetes_cluster" "aks" {
  name                = "aks-dplab"
  location            = azurerm_resource_group.aks.location
  resource_group_name = azurerm_resource_group.aks.name
  dns_prefix          = "dplab"
  sku_tier            = "Free" # control plane free (no SLA) - fine for a lab

  # Workload Identity: pods get Azure tokens via their Kubernetes ServiceAccount, no secrets
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  default_node_pool {
    name                        = "system"
    vm_size                     = var.node_vm_size
    node_count                  = 1
    os_disk_size_gb             = 30 # default would be 128 GB
    temporary_name_for_rotation = "systemtmp"
  }

  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    load_balancer_sku   = "standard"
  }

  # No oms_agent block = no Container Insights / Log Analytics (saves money)

  tags = azurerm_resource_group.aks.tags
}

# --- Azure identity for Dagster pods --------------------------------------------------------

resource "azurerm_user_assigned_identity" "dagster" {
  name                = "id-dplab-dagster"
  location            = azurerm_resource_group.aks.location
  resource_group_name = azurerm_resource_group.aks.name
  tags                = azurerm_resource_group.aks.tags
}

# "Pods running as ServiceAccount dagster/dagster-user in THIS cluster may act as id-dplab-dagster"
resource "azurerm_federated_identity_credential" "dagster" {
  name                      = "fic-dagster-user"
  user_assigned_identity_id = azurerm_user_assigned_identity.dagster.id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.k8s_namespace}:${var.k8s_service_account}"
}

# --- Data access on the lake (lake itself is managed in ../foundation) ------------------------

data "azurerm_storage_account" "lake" {
  name                = var.lake_storage_account
  resource_group_name = var.lake_resource_group
}

resource "azurerm_role_assignment" "dagster_lake" {
  scope                = data.azurerm_storage_account.lake.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.dagster.principal_id
}
