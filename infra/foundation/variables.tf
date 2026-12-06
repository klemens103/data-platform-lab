variable "subscription_id" {
  type = string
}

variable "location" {
  type    = string
  default = "germanywestcentral"
}

variable "budget_amount" {
  type        = number
  default     = 30
  description = "Monthly budget for the subscription (billing currency)"
}

variable "alert_email" {
  type        = string
  description = "Where budget alerts are sent. Set in terraform.tfvars (gitignored)."
}
