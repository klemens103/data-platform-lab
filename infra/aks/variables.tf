variable "subscription_id" {
  type = string
}

variable "location" {
  type    = string
  default = "germanywestcentral"
}

variable "node_vm_size" {
  type        = string
  default     = "Standard_D2as_v4" # 2 vCPU (AMD), 8 GB RAM, ~76 USD/month 24/7. B2ms: SKU not allowed here; B*_v2: vCPU quota 0
  description = "VM size of the single node"
}

# --- From the foundation stack (read via data sources, not via its state) ---

variable "lake_storage_account" {
  type    = string
  default = "stdplablake68qugw"
}

variable "lake_resource_group" {
  type    = string
  default = "rg-dplab-lakehouse"
}

# --- Must match the Helm values (deploy/helm/data-platform-lab/values.yaml) ---

variable "k8s_namespace" {
  type    = string
  default = "dagster"
}

variable "k8s_service_account" {
  type        = string
  default     = "dagster-user"
  description = "ServiceAccount of the Dagster user code + run pods"
}
