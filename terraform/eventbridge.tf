# ── EventBridge Scheduler: hourly analysis trigger ─────────────────────────────
# The scheduler sends a generic "trigger" message to the analysis_jobs SQS queue
# every hour. A real implementation would have one schedule per customer group or
# use a fan-out Lambda; this single schedule demonstrates the wiring.

resource "aws_scheduler_schedule" "hourly_analysis" {
  name        = "${local.prefix}-hourly-analysis"
  description = "Trigger rightsizer analysis pipeline every hour"
  group_name  = "default"

  schedule_expression          = var.analysis_schedule_expression
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    # Allow up to 10-minute jitter to avoid thundering-herd on S3/Athena
    mode                      = "FLEXIBLE"
    maximum_window_in_minutes = 10
  }

  target {
    arn      = aws_sqs_queue.analysis_jobs.arn
    role_arn = aws_iam_role.scheduler.arn

    # The SFN trigger Lambda will read this message body and start an execution
    # for each customer_id in the payload. In production, replace "all" with a
    # list of active customer IDs retrieved from a configuration store.
    input = jsonencode({
      triggered_by = "scheduler"
      customer_ids = "all"
    })

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 3
    }

    dead_letter_config {
      arn = aws_sqs_queue.dlq.arn
    }
  }
}
