# ── Dead letter queue (shared) ─────────────────────────────────────────────────

resource "aws_sqs_queue" "dlq" {
  name                      = "${local.prefix}-dlq"
  message_retention_seconds = 14 * 24 * 60 * 60  # 14 days

  server_side_encryption_managed_sse_enabled = true
}

# ── Analysis jobs queue ────────────────────────────────────────────────────────
# Visibility timeout must exceed the maximum Step Functions execution time (5 min)
# to prevent duplicate executions if the trigger Lambda is retried.

resource "aws_sqs_queue" "analysis_jobs" {
  name                       = "${local.prefix}-analysis-jobs"
  visibility_timeout_seconds = 360  # 6 minutes
  message_retention_seconds  = 4 * 60 * 60  # 4 hours
  receive_wait_time_seconds  = 20   # long polling

  server_side_encryption_managed_sse_enabled = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 3
  })
}

# ── Late data signals queue ────────────────────────────────────────────────────

resource "aws_sqs_queue" "late_data" {
  name                       = "${local.prefix}-late-data"
  visibility_timeout_seconds = 60
  message_retention_seconds  = 2 * 24 * 60 * 60  # 2 days

  # SQS-managed deduplication: S3 events for the same object key within 5 min
  # are de-duplicated. We also set dedup at the application level using S3 ETag.
  server_side_encryption_managed_sse_enabled = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 5
  })
}

# ── Policy: allow S3 to publish to the late-data queue ────────────────────────

resource "aws_sqs_queue_policy" "late_data_allow_s3" {
  queue_url = aws_sqs_queue.late_data.url

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowS3SendMessage"
      Effect    = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.late_data.arn
      Condition = {
        ArnLike = {
          "aws:SourceArn" = "arn:aws:s3:::${var.data_lake_bucket_name}"
        }
      }
    }]
  })
}

# ── CloudWatch alarm: DLQ depth > 0 ───────────────────────────────────────────
# Defined here to keep the DLQ alarm co-located with the queue definition.
# Broader alarms are in cloudwatch.tf.

resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  alarm_name          = "${local.prefix}-dlq-not-empty"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Messages in the Rightsizer DLQ — investigate processing failures"
  alarm_actions       = var.alert_email != "" ? [aws_sns_topic.alerts[0].arn] : []

  dimensions = {
    QueueName = aws_sqs_queue.dlq.name
  }
}
