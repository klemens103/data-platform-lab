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
}

# In ADLS Gen2 a container is called a "filesystem".
resource "azurerm_storage_data_lake_gen2_filesystem" "lakehouse" {
  name               = "lakehouse"
  storage_account_id = azurerm_storage_account.lake.id
}
