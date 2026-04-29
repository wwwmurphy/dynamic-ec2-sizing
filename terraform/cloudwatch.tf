# ── SNS alert topic (optional — only created when alert_email is set) ──────────

resource "aws_sns_topic" "alerts" {
  count = var.alert_email != "" ? 1 : 0
  name  = "${local.prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  alert_actions = var.alert_email != "" ? [aws_sns_topic.alerts[0].arn] : []
}

# ── Alarm: analysis pipeline failure rate ──────────────────────────────────────

resource "aws_cloudwatch_metric_alarm" "sfn_failures" {
  alarm_name          = "${local.prefix}-sfn-execution-failures"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "ExecutionsFailed"
  namespace           = "AWS/States"
  period              = 1800  # 30 min
  statistic           = "Sum"
  threshold           = 3
  treat_missing_data  = "notBreaching"
  alarm_description   = "More than 3 analysis pipeline executions failed in 30 minutes"
  alarm_actions       = local.alert_actions

  dimensions = {
    StateMachineArn = aws_sfn_state_machine.analysis.arn
  }
}

# ── Alarm: API 5xx error rate ──────────────────────────────────────────────────

resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  alarm_name          = "${local.prefix}-api-5xx-rate"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_description   = "API 5xx error rate exceeds 1 % over 5 minutes"
  alarm_actions       = local.alert_actions

  metric_query {
    id          = "error_rate"
    expression  = "100 * (errors / total)"
    label       = "5xx Error Rate (%)"
    return_data = true
  }

  metric_query {
    id = "errors"
    metric {
      metric_name = "5XXError"
      namespace   = "AWS/ApiGateway"
      period      = 300
      stat        = "Sum"
      dimensions = {
        ApiName   = aws_api_gateway_rest_api.rightsizer.name
        Stage     = aws_api_gateway_stage.v1.stage_name
      }
    }
  }

  metric_query {
    id = "total"
    metric {
      metric_name = "Count"
      namespace   = "AWS/ApiGateway"
      period      = 300
      stat        = "Sum"
      dimensions = {
        ApiName   = aws_api_gateway_rest_api.rightsizer.name
        Stage     = aws_api_gateway_stage.v1.stage_name
      }
    }
  }
}

# ── Alarm: API latency p99 > 3 s ──────────────────────────────────────────────

resource "aws_cloudwatch_metric_alarm" "api_latency_p99" {
  alarm_name          = "${local.prefix}-api-latency-p99"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "IntegrationLatency"
  namespace           = "AWS/ApiGateway"
  period              = 300
  extended_statistic  = "p99"
  threshold           = 3000  # ms
  treat_missing_data  = "notBreaching"
  alarm_description   = "API p99 integration latency exceeds 3 seconds"
  alarm_actions       = local.alert_actions

  dimensions = {
    ApiName = aws_api_gateway_rest_api.rightsizer.name
    Stage   = aws_api_gateway_stage.v1.stage_name
  }
}

# ── Alarm: recommendation staleness ───────────────────────────────────────────
# Uses the custom metric published by the Recommendation Writer Lambda.
# If no new ACTIVE recommendations are written for 2 hours, something is wrong.

resource "aws_cloudwatch_metric_alarm" "stale_recommendations" {
  alarm_name          = "${local.prefix}-stale-recommendations"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "RecommendationsGenerated"
  namespace           = "Rightsizer"
  period              = 7200  # 2 hours
  statistic           = "Sum"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_description   = "No new recommendations generated in 2 hours — pipeline may be stalled"
  alarm_actions       = local.alert_actions
}

# ── Alarm: analysis engine Lambda errors ───────────────────────────────────────

resource "aws_cloudwatch_metric_alarm" "analysis_lambda_errors" {
  alarm_name          = "${local.prefix}-analysis-engine-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 5
  treat_missing_data  = "notBreaching"
  alarm_description   = "Analysis engine Lambda error count exceeds threshold"
  alarm_actions       = local.alert_actions

  dimensions = {
    FunctionName = aws_lambda_function.analysis_engine.function_name
  }
}

# ── Metric filter: pipeline execution duration (custom) ───────────────────────
# The Analysis Engine Lambda logs a structured JSON line:
#   {"event": "pipeline_complete", "duration_ms": 42000, "customer_id": "..."}
# This filter extracts the duration into a CloudWatch metric.

resource "aws_cloudwatch_log_metric_filter" "pipeline_duration" {
  name           = "${local.prefix}-pipeline-duration"
  log_group_name = aws_cloudwatch_log_group.analysis_engine.name
  pattern        = "{ $.event = \"pipeline_complete\" }"

  metric_transformation {
    name          = "PipelineExecutionDurationMs"
    namespace     = "Rightsizer"
    value         = "$.duration_ms"
    default_value = 0
    unit          = "Milliseconds"
  }
}

# ── Metric filter: recommendations generated ──────────────────────────────────

resource "aws_cloudwatch_log_metric_filter" "recommendations_generated" {
  name           = "${local.prefix}-recs-generated"
  log_group_name = aws_cloudwatch_log_group.recommendation_writer.name
  pattern        = "{ $.event = \"recommendations_written\" }"

  metric_transformation {
    name          = "RecommendationsGenerated"
    namespace     = "Rightsizer"
    value         = "$.count"
    default_value = 0
    unit          = "Count"
  }
}

# ── Metric filter: late data events ───────────────────────────────────────────

resource "aws_cloudwatch_log_metric_filter" "late_data_dropped" {
  name           = "${local.prefix}-late-data-dropped"
  log_group_name = aws_cloudwatch_log_group.late_data_handler.name
  pattern        = "{ $.event = \"late_data_dropped\" }"

  metric_transformation {
    name          = "LateDataDropped"
    namespace     = "Rightsizer"
    value         = "1"
    default_value = 0
    unit          = "Count"
  }
}

# ── CloudWatch Dashboard ───────────────────────────────────────────────────────

resource "aws_cloudwatch_dashboard" "rightsizer" {
  dashboard_name = local.prefix

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x = 0; y = 0; width = 12; height = 6
        properties = {
          title  = "Recommendations Generated (per hour)"
          period = 3600
          stat   = "Sum"
          metrics = [["Rightsizer", "RecommendationsGenerated"]]
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x = 12; y = 0; width = 12; height = 6
        properties = {
          title  = "Pipeline Execution Duration p50/p95 (ms)"
          period = 3600
          metrics = [
            ["Rightsizer", "PipelineExecutionDurationMs", { stat = "p50", label = "p50" }],
            ["Rightsizer", "PipelineExecutionDurationMs", { stat = "p95", label = "p95" }]
          ]
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x = 0; y = 6; width = 8; height = 6
        properties = {
          title  = "Step Functions — Executions"
          period = 300
          metrics = [
            ["AWS/States", "ExecutionsStarted",   { stat = "Sum", label = "Started" }],
            ["AWS/States", "ExecutionsSucceeded", { stat = "Sum", label = "Succeeded" }],
            ["AWS/States", "ExecutionsFailed",    { stat = "Sum", label = "Failed" }]
          ]
          dimensions = [{ StateMachineArn = aws_sfn_state_machine.analysis.arn }]
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x = 8; y = 6; width = 8; height = 6
        properties = {
          title  = "API Gateway — Request Count and 5xx Errors"
          period = 300
          metrics = [
            ["AWS/ApiGateway", "Count",    { stat = "Sum",  label = "Requests" }],
            ["AWS/ApiGateway", "5XXError", { stat = "Sum",  label = "5xx Errors" }]
          ]
          dimensions = [{ ApiName = local.prefix, Stage = "v1" }]
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x = 16; y = 6; width = 8; height = 6
        properties = {
          title  = "SQS — DLQ Depth"
          period = 300
          metrics = [
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible",
             { stat = "Maximum", label = "DLQ Messages" }]
          ]
          dimensions = [{ QueueName = aws_sqs_queue.dlq.name }]
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x = 0; y = 12; width = 12; height = 6
        properties = {
          title  = "API Gateway — Integration Latency (p50/p99)"
          period = 300
          metrics = [
            ["AWS/ApiGateway", "IntegrationLatency", { stat = "p50", label = "p50" }],
            ["AWS/ApiGateway", "IntegrationLatency", { stat = "p99", label = "p99" }]
          ]
          dimensions = [{ ApiName = local.prefix, Stage = "v1" }]
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x = 12; y = 12; width = 12; height = 6
        properties = {
          title  = "Late Data Events"
          period = 3600
          metrics = [
            ["Rightsizer", "LateDataDropped", { stat = "Sum", label = "Dropped (> 48h)" }]
          ]
          view   = "timeSeries"
        }
      }
    ]
  })
}
