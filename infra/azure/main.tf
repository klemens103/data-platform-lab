resource "azurerm_resource_group" "lakehouse" {
  name     = "rg-dplab-lakehouse"
  location = var.location
}
