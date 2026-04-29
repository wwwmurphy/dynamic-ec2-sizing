# ── Shared policy documents ────────────────────────────────────────────────────

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "sfn_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "events_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
  }
}

# ── DynamoDB access policy (shared by processing Lambdas) ─────────────────────

resource "aws_iam_policy" "dynamodb_rw" {
  name        = "${local.prefix}-dynamodb-rw"
  description = "Read/write access to all Rightsizer DynamoDB tables"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem",
          "dynamodb:DeleteItem", "dynamodb:BatchWriteItem", "dynamodb:BatchGetItem",
          "dynamodb:Query", "dynamodb:TransactWriteItems"
        ]
        Resource = [
          aws_dynamodb_table.recommendations.arn,
          "${aws_dynamodb_table.recommendations.arn}/index/*",
          aws_dynamodb_table.processing_state.arn,
          aws_dynamodb_table.idempotency.arn,
        ]
      }
    ]
  })
}

# ── Analysis Engine Lambda role ────────────────────────────────────────────────

resource "aws_iam_role" "lambda_analysis" {
  name               = "${local.prefix}-lambda-analysis"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "lambda_analysis_basic" {
  role       = aws_iam_role.lambda_analysis.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "lambda_analysis_xray" {
  role       = aws_iam_role.lambda_analysis.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

resource "aws_iam_role_policy" "lambda_analysis_s3" {
  name = "s3-results-read"
  role = aws_iam_role.lambda_analysis.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject", "s3:ListBucket"]
      Resource = [
        aws_s3_bucket.athena_results.arn,
        "${aws_s3_bucket.athena_results.arn}/*"
      ]
    }]
  })
}

# ── Recommendation Writer Lambda role ─────────────────────────────────────────

resource "aws_iam_role" "lambda_writer" {
  name               = "${local.prefix}-lambda-writer"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "lambda_writer_basic" {
  role       = aws_iam_role.lambda_writer.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "lambda_writer_xray" {
  role       = aws_iam_role.lambda_writer.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

resource "aws_iam_role_policy_attachment" "lambda_writer_ddb" {
  role       = aws_iam_role.lambda_writer.name
  policy_arn = aws_iam_policy.dynamodb_rw.arn
}

# ── Late Data Handler Lambda role ──────────────────────────────────────────────

resource "aws_iam_role" "lambda_late" {
  name               = "${local.prefix}-lambda-late-data"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "lambda_late_basic" {
  role       = aws_iam_role.lambda_late.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda_late_sqs" {
  name = "sqs-rw"
  role = aws_iam_role.lambda_late.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.late_data.arn
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:SendMessage"]
        Resource = aws_sqs_queue.analysis_jobs.arn
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_late_ddb" {
  role       = aws_iam_role.lambda_late.name
  policy_arn = aws_iam_policy.dynamodb_rw.arn
}

# ── SFN Trigger Lambda role ────────────────────────────────────────────────────

resource "aws_iam_role" "lambda_sfn_trigger" {
  name               = "${local.prefix}-lambda-sfn-trigger"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "lambda_sfn_trigger_basic" {
  role       = aws_iam_role.lambda_sfn_trigger.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda_sfn_trigger_permissions" {
  name = "sfn-start-sqs-ddb"
  role = aws_iam_role.lambda_sfn_trigger.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["states:StartExecution"]
        Resource = aws_sfn_state_machine.analysis.arn
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.analysis_jobs.arn
      },
      {
        # Reads the watermark to compute the analysis window before starting execution
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem"]
        Resource = aws_dynamodb_table.processing_state.arn
      }
    ]
  })
}

# ── API Handler Lambda role ────────────────────────────────────────────────────

resource "aws_iam_role" "lambda_api" {
  name               = "${local.prefix}-lambda-api"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "lambda_api_basic" {
  role       = aws_iam_role.lambda_api.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "lambda_api_xray" {
  role       = aws_iam_role.lambda_api.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

resource "aws_iam_role_policy_attachment" "lambda_api_ddb" {
  role       = aws_iam_role.lambda_api.name
  policy_arn = aws_iam_policy.dynamodb_rw.arn
}

resource "aws_iam_role_policy" "lambda_api_sqs" {
  name = "sqs-send-analysis-jobs"
  role = aws_iam_role.lambda_api.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage"]
      Resource = aws_sqs_queue.analysis_jobs.arn
    }]
  })
}

resource "aws_iam_role_policy" "lambda_api_firehose" {
  name = "firehose-put-feedback"
  role = aws_iam_role.lambda_api.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["firehose:PutRecord"]
      Resource = aws_kinesis_firehose_delivery_stream.feedback.arn
    }]
  })
}

resource "aws_iam_role_policy" "lambda_api_sfn_read" {
  name = "sfn-describe"
  role = aws_iam_role.lambda_api.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["states:DescribeExecution"]
      Resource = "arn:aws:states:${local.region}:${local.account_id}:execution:${aws_sfn_state_machine.analysis.name}:*"
    }]
  })
}

# ── Step Functions execution role ──────────────────────────────────────────────

resource "aws_iam_role" "sfn_execution" {
  name               = "${local.prefix}-sfn-execution"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume.json
}

resource "aws_iam_role_policy" "sfn_permissions" {
  name = "sfn-execution-policy"
  role = aws_iam_role.sfn_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "InvokeLambdas"
        Effect = "Allow"
        Action = ["lambda:InvokeFunction"]
        Resource = [
          aws_lambda_function.analysis_engine.arn,
          aws_lambda_function.recommendation_writer.arn,
        ]
      },
      {
        Sid    = "AthenaQuery"
        Effect = "Allow"
        Action = [
          "athena:StartQueryExecution",
          "athena:StopQueryExecution",
          "athena:GetQueryExecution",
          "athena:GetQueryResults"
        ]
        Resource = aws_athena_workgroup.rightsizer.arn
      },
      {
        Sid    = "AthenaS3Results"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:PutObject", "s3:ListBucket", "s3:GetBucketLocation"]
        Resource = [
          aws_s3_bucket.athena_results.arn,
          "${aws_s3_bucket.athena_results.arn}/*"
        ]
      },
      {
        Sid    = "GlueReadCatalog"
        Effect = "Allow"
        Action = ["glue:GetDatabase", "glue:GetTable", "glue:GetPartitions"]
        Resource = ["*"]
      },
      {
        Sid    = "DynamoDB"
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem",
          "dynamodb:BatchWriteItem"
        ]
        Resource = [
          aws_dynamodb_table.idempotency.arn,
          aws_dynamodb_table.processing_state.arn,
        ]
      },
      {
        Sid    = "CloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogDelivery", "logs:GetLogDelivery", "logs:UpdateLogDelivery",
          "logs:DeleteLogDelivery", "logs:ListLogDeliveries",
          "logs:PutResourcePolicy", "logs:DescribeResourcePolicies",
          "logs:DescribeLogGroups"
        ]
        Resource = ["*"]
      },
      {
        Sid    = "XRay"
        Effect = "Allow"
        Action = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules",
                  "xray:GetSamplingTargets"]
        Resource = ["*"]
      }
    ]
  })
}

# ── EventBridge Scheduler role ─────────────────────────────────────────────────

resource "aws_iam_role" "scheduler" {
  name               = "${local.prefix}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.events_assume.json
}

resource "aws_iam_role_policy" "scheduler_sqs" {
  name = "sqs-send-analysis-jobs"
  role = aws_iam_role.scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage"]
      Resource = aws_sqs_queue.analysis_jobs.arn
    }]
  })
}
