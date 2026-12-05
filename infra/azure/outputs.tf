output "storage_account_name" {
  value = azurerm_storage_account.lake.name
}

output "container_name" {
  value = azurerm_storage_data_lake_gen2_filesystem.lakehouse.name
}

output "lake_url" {
  value = "abfss://${azurerm_storage_data_lake_gen2_filesystem.lakehouse.name}@${azurerm_storage_account.lake.name}.dfs.core.windows.net/"
}
