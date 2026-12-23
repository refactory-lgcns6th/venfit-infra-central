# 개인 계정이라 비용이 그대로 청구된다. 가장 먼저 만든다.
resource "aws_budgets_budget" "monthly" {
  name         = "${local.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # 실제 금액 50·80·100%(budget_alert_thresholds) + 예측 100%. 예산 하나에 알림은 5개까지
  dynamic "notification" {
    for_each = nonsensitive(length(var.budget_emails)) > 0 ? concat(
      [for t in var.budget_alert_thresholds : { type = "ACTUAL", threshold = t }],
      [{ type = "FORECASTED", threshold = 100 }],
    ) : []
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.type
      subscriber_email_addresses = var.budget_emails
    }
  }
}
