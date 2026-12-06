resource "azurerm_resource_group" "lakehouse" {
  name     = "rg-dplab-lakehouse"
  location = var.location
}

# Storage account names must be globally unique across all of Azure,
# so we append a random 6-character suffix.
resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "azurerm_storage_account" "lake" {
  name                     = "stdplablake${random_string.suffix.result}"
  resource_group_name      = azurerm_resource_group.lakehouse.name
  location                 = azurerm_resource_group.lakehouse.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS"
  is_hns_enabled           = true # hierarchical namespace = ADLS Gen2 (real folders, abfss://)

  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false

  # The lake holds all data. `terraform destroy` here must fail instead of deleting it.
  lifecycle {
    prevent_destroy = true
  }
}

# In ADLS Gen2 a container is called a "filesystem".
resource "azurerm_storage_data_lake_gen2_filesystem" "lakehouse" {
  name               = "lakehouse"
  storage_account_id = azurerm_storage_account.lake.id

  lifecycle {
    prevent_destroy = true
  }
}

# Who is running Terraform right now? (your az login user)
data "azurerm_client_config" "current" {}

# Owner can manage the storage account (control plane), but reading/writing
# files inside it (data plane) needs its own role.
resource "azurerm_role_assignment" "me_lake_contributor" {
  scope                = azurerm_storage_account.lake.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}
