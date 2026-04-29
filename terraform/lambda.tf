# Lambda functions reference ZIP packages stored in S3 by the CI/CD pipeline.
# Runtime: python3.12  Handler convention: handler.lambda_handler
# All functions have X-Ray active tracing, structured JSON logging, and
# a 512 MB baseline memory (tunable per function).

locals {
  lambda_defaults = {
    runtime       = "python3.12"
    handler       = "handler.lambda_handler"
    architectures = ["arm64"]
    layers        = []
  }
}

# ── Analysis Engine ────────────────────────────────────────────────────────────
# Reads Athena CSV results, scores instances using percentile rules, and returns
# a list of recommendation objects. No writes — pure computation.

resource "aws_lambda_function" "analysis_engine" {
  function_name = "${local.prefix}-analysis-engine"
  role          = aws_iam_role.lambda_analysis.arn
  handler       = local.lambda_defaults.handler
  runtime       = local.lambda_defaults.runtime
  architectures = local.lambda_defaults.architectures
  timeout       = 300
  memory_size   = 1024

  s3_bucket = var.lambda_artifact_bucket
  s3_key    = local.lambda_keys.analysis_engine

  environment {
    variables = local.common_lambda_env
  }

  tracing_config {
    mode = "Active"
  }
}

resource "aws_cloudwatch_log_group" "analysis_engine" {
  name              = "/aws/lambda/${aws_lambda_function.analysis_engine.function_name}"
  retention_in_days = var.log_retention_days
}

# ── Recommendation Writer ──────────────────────────────────────────────────────
# Performs idempotent BatchWriteItem to DynamoDB. Uses ConditionExpression to
# avoid overwriting an unchanged recommendation.

resource "aws_lambda_function" "recommendation_writer" {
  function_name = "${local.prefix}-recommendation-writer"
  role          = aws_iam_role.lambda_writer.arn
  handler       = local.lambda_defaults.handler
  runtime       = local.lambda_defaults.runtime
  architectures = local.lambda_defaults.architectures
  timeout       = 60
  memory_size   = 512

  s3_bucket = var.lambda_artifact_bucket
  s3_key    = local.lambda_keys.recommendation_writer

  environment {
    variables = local.common_lambda_env
  }

  tracing_config {
    mode = "Active"
  }
}

resource "aws_cloudwatch_log_group" "recommendation_writer" {
  name              = "/aws/lambda/${aws_lambda_function.recommendation_writer.function_name}"
  retention_in_days = var.log_retention_days
}

# ── Late Data Handler ──────────────────────────────────────────────────────────
# Triggered by SQS (late-data queue). Parses the S3 object key, compares nominal
# hour to the customer watermark, and enqueues a reprocessing job if warranted.

resource "aws_lambda_function" "late_data_handler" {
  function_name = "${local.prefix}-late-data-handler"
  role          = aws_iam_role.lambda_late.arn
  handler       = local.lambda_defaults.handler
  runtime       = local.lambda_defaults.runtime
  architectures = local.lambda_defaults.architectures
  timeout       = 60
  memory_size   = 256

  s3_bucket = var.lambda_artifact_bucket
  s3_key    = local.lambda_keys.late_data_handler

  environment {
    variables = local.common_lambda_env
  }

  tracing_config {
    mode = "Active"
  }
}

resource "aws_lambda_event_source_mapping" "late_data_sqs" {
  event_source_arn = aws_sqs_queue.late_data.arn
  function_name    = aws_lambda_function.late_data_handler.arn
  batch_size       = 10
  enabled          = true

  function_response_types = ["ReportBatchItemFailures"]
}

resource "aws_cloudwatch_log_group" "late_data_handler" {
  name              = "/aws/lambda/${aws_lambda_function.late_data_handler.function_name}"
  retention_in_days = var.log_retention_days
}

# ── SFN Trigger ────────────────────────────────────────────────────────────────
# Consumes analysis_jobs SQS messages and starts Step Functions executions.
# Uses the window library (bundled in the deployment package) to read the
# watermark from DynamoDB, compute the analysis window, and build the Athena
# SQL string — all before starting the execution. The window is passed as
# $.window in the execution input so the state machine needs no separate
# compute step. Sets the execution name to the idempotency key so SFN rejects duplicates.

resource "aws_lambda_function" "sfn_trigger" {
  function_name = "${local.prefix}-sfn-trigger"
  role          = aws_iam_role.lambda_sfn_trigger.arn
  handler       = local.lambda_defaults.handler
  runtime       = local.lambda_defaults.runtime
  architectures = local.lambda_defaults.architectures
  timeout       = 60
  memory_size   = 256

  s3_bucket = var.lambda_artifact_bucket
  s3_key    = local.lambda_keys.sfn_trigger

  environment {
    variables = merge(local.common_lambda_env, {
      STATE_MACHINE_ARN    = aws_sfn_state_machine.analysis.arn
      ANALYSIS_WINDOW_DAYS = "7"
    })
  }

  tracing_config {
    mode = "Active"
  }
}

resource "aws_lambda_event_source_mapping" "sfn_trigger_sqs" {
  event_source_arn = aws_sqs_queue.analysis_jobs.arn
  function_name    = aws_lambda_function.sfn_trigger.arn
  batch_size       = 1   # one execution per message — no batching for isolation
  enabled          = true

  function_response_types = ["ReportBatchItemFailures"]
}

resource "aws_cloudwatch_log_group" "sfn_trigger" {
  name              = "/aws/lambda/${aws_lambda_function.sfn_trigger.function_name}"
  retention_in_days = var.log_retention_days
}

# ── API Handler ────────────────────────────────────────────────────────────────
# Single Lambda that handles all REST API routes using internal routing.
# Reads from DynamoDB, writes feedback, enqueues analysis triggers.

resource "aws_lambda_function" "api_handler" {
  function_name = "${local.prefix}-api-handler"
  role          = aws_iam_role.lambda_api.arn
  handler       = local.lambda_defaults.handler
  runtime       = local.lambda_defaults.runtime
  architectures = local.lambda_defaults.architectures
  timeout       = 29  # API GW max integration timeout is 29s
  memory_size   = 512

  s3_bucket = var.lambda_artifact_bucket
  s3_key    = local.lambda_keys.api_handler

  environment {
    variables = merge(local.common_lambda_env, {
      STATE_MACHINE_ARN = aws_sfn_state_machine.analysis.arn
    })
  }

  tracing_config {
    mode = "Active"
  }
}

resource "aws_cloudwatch_log_group" "api_handler" {
  name              = "/aws/lambda/${aws_lambda_function.api_handler.function_name}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_permission" "api_gw_invoke" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.rightsizer.execution_arn}/*/*"
}
