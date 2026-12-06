# Monthly cost budget for the whole subscription with e-mail alerts.
# NOTE: a budget only WARNS - it never stops or deletes anything.

resource "azurerm_consumption_budget_subscription" "lab" {
  name            = "budget-dplab-monthly"
  subscription_id = "/subscriptions/${var.subscription_id}"

  amount     = var.budget_amount # in the billing currency of the subscription
  time_grain = "Monthly"

  time_period {
    start_date = "2026-12-01T00:00:00Z" # must be the first day of a month
  }

  # Alerts on costs that have actually been incurred
  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      enabled        = true
      threshold      = notification.value
      operator       = "GreaterThanOrEqualTo"
      threshold_type = "Actual"
      contact_emails = [var.alert_email]
    }
  }

  # Early warning: Azure forecasts the month will end above budget
  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Forecasted"
    contact_emails = [var.alert_email]
  }
}
