# ── CloudWatch log group for Step Functions ────────────────────────────────────

resource "aws_cloudwatch_log_group" "sfn" {
  name              = "/aws/states/${local.prefix}-analysis"
  retention_in_days = var.log_retention_days
}

# ── Express Workflow ───────────────────────────────────────────────────────────
# Express Workflows are used (vs Standard) because:
#   - Executions are short (< 5 min), high-throughput, and cost-sensitive
#   - We manage idempotency ourselves via DynamoDB, so we don't need SFN's
#     exactly-once execution guarantee (which Standard provides at higher cost)
#   - The .sync Athena integration is supported on both workflow types

resource "aws_sfn_state_machine" "analysis" {
  name     = "${local.prefix}-analysis"
  role_arn = aws_iam_role.sfn_execution.arn
  type     = "EXPRESS"

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.sfn.arn}:*"
    include_execution_data = true
    level                  = "ERROR"
  }

  tracing_configuration {
    enabled = true
  }

  definition = jsonencode({
    Comment = "Rightsizer analysis pipeline: query Athena, score instances, write recommendations"
    StartAt = "CheckIdempotency"

    States = {

      # ── 1. Idempotency check ─────────────────────────────────────────────────
      CheckIdempotency = {
        Type     = "Task"
        Resource = "arn:aws:states:::dynamodb:getItem"
        Parameters = {
          TableName = aws_dynamodb_table.idempotency.name
          Key = {
            idempotency_key = { "S.$" = "$.execution_id" }
          }
        }
        ResultPath = "$.idempotency_check"
        Next       = "IsAlreadyProcessed"
        Retry = [{
          ErrorEquals  = ["States.TaskFailed"]
          IntervalSeconds = 2
          MaxAttempts  = 3
          BackoffRate  = 2
        }]
      }

      IsAlreadyProcessed = {
        Type = "Choice"
        Choices = [{
          Variable  = "$.idempotency_check.Item"
          IsPresent = true
          Next      = "AlreadyProcessed"
        }]
        Default = "LockExecution"
      }

      AlreadyProcessed = {
        Type = "Succeed"
      }

      # ── 2. Lock execution (conditional put — first writer wins) ───────────────
      LockExecution = {
        Type     = "Task"
        Resource = "arn:aws:states:::dynamodb:putItem"
        Parameters = {
          TableName            = aws_dynamodb_table.idempotency.name
          ConditionExpression  = "attribute_not_exists(idempotency_key)"
          Item = {
            idempotency_key = { "S.$" = "$.execution_id" }
            status          = { S = "RUNNING" }
            started_at      = { "S.$" = "$$.Execution.StartTime" }
            ttl             = { "N.$" = "States.JsonToString(States.MathAdd(States.StringToJson($$.Execution.StartTime), 86400))" }
          }
        }
        ResultPath = null
        Next       = "SubmitAthenaQuery"
        Catch = [{
          ErrorEquals = ["DynamoDB.ConditionalCheckFailedException"]
          Next        = "AlreadyProcessed"
        }]
      }

      # ── 3. Run Athena query (.sync — SFN polls internally) ────────────────────
      # $.window (query_string, output_location, window_start, window_end) is
      # pre-computed by the SFN Trigger Lambda using the window library.
      SubmitAthenaQuery = {
        Type     = "Task"
        Resource = "arn:aws:states:::athena:startQueryExecution.sync"
        Parameters = {
          "QueryString.$"  = "$.window.query_string"
          WorkGroup        = aws_athena_workgroup.rightsizer.name
          ResultConfiguration = {
            "OutputLocation.$" = "$.window.output_location"
          }
        }
        ResultSelector = { "QueryExecutionId.$" = "$.QueryExecution.QueryExecutionId" }
        ResultPath     = "$.athena"
        Next           = "ProcessResults"
        Retry = [{
          ErrorEquals     = ["Athena.AthenaException", "States.TaskFailed"]
          IntervalSeconds = 30
          MaxAttempts     = 3
          BackoffRate     = 2
        }]
        Catch = [{
          ErrorEquals = ["States.ALL"]
          ResultPath  = "$.error"
          Next        = "RecordFailure"
        }]
      }

      # ── 4. Score instances ────────────────────────────────────────────────────
      ProcessResults = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.analysis_engine.arn
          Payload = {
            "customer_id.$"         = "$.customer_id"
            "query_execution_id.$"  = "$.athena.QueryExecutionId"
            "window.$"              = "$.window"
          }
        }
        ResultSelector = { "recommendations.$" = "$.Payload.recommendations" }
        ResultPath     = "$.processed"
        Next           = "WriteRecommendations"
        Retry = [{
          ErrorEquals     = ["Lambda.TooManyRequestsException"]
          IntervalSeconds = 5
          MaxAttempts     = 3
          BackoffRate     = 1.5
        }]
        Catch = [{
          ErrorEquals = ["States.ALL"]
          ResultPath  = "$.error"
          Next        = "RecordFailure"
        }]
      }

      # ── 5. Write recommendations (idempotent) ─────────────────────────────────
      WriteRecommendations = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.recommendation_writer.arn
          Payload = {
            "customer_id.$"       = "$.customer_id"
            "recommendations.$"   = "$.processed.recommendations"
            "window.$"            = "$.window"
          }
        }
        ResultPath = null
        Next       = "UpdateWatermark"
        Retry = [{
          ErrorEquals     = ["Lambda.TooManyRequestsException", "DynamoDB.ProvisionedThroughputExceededException"]
          IntervalSeconds = 5
          MaxAttempts     = 5
          BackoffRate     = 2
        }]
        Catch = [{
          ErrorEquals = ["States.ALL"]
          ResultPath  = "$.error"
          Next        = "RecordFailure"
        }]
      }

      # ── 6. Advance watermark ──────────────────────────────────────────────────
      UpdateWatermark = {
        Type     = "Task"
        Resource = "arn:aws:states:::dynamodb:updateItem"
        Parameters = {
          TableName = aws_dynamodb_table.processing_state.name
          Key = {
            customer_id = { "S.$" = "$.customer_id" }
            sk          = { S = "WATERMARK" }
          }
          UpdateExpression              = "SET last_window_end = :w, last_processed_at = :t, #st = :s"
          ExpressionAttributeNames      = { "#st" = "status" }
          ExpressionAttributeValues = {
            ":w" = { "S.$" = "$.window.window_end" }
            ":t" = { "S.$" = "$$.Execution.StartTime" }
            ":s" = { S = "COMPLETE" }
          }
        }
        ResultPath = null
        Next       = "MarkComplete"
        Retry = [{
          ErrorEquals     = ["States.TaskFailed"]
          IntervalSeconds = 2
          MaxAttempts     = 3
          BackoffRate     = 2
        }]
      }

      # ── 9. Mark idempotency key COMPLETE ──────────────────────────────────────
      MarkComplete = {
        Type     = "Task"
        Resource = "arn:aws:states:::dynamodb:updateItem"
        Parameters = {
          TableName = aws_dynamodb_table.idempotency.name
          Key = {
            idempotency_key = { "S.$" = "$.execution_id" }
          }
          UpdateExpression         = "SET #st = :s"
          ExpressionAttributeNames = { "#st" = "status" }
          ExpressionAttributeValues = {
            ":s" = { S = "COMPLETE" }
          }
        }
        ResultPath = null
        End        = true
      }

      # ── Error handler ─────────────────────────────────────────────────────────
      RecordFailure = {
        Type = "Task"
        Resource = "arn:aws:states:::dynamodb:updateItem"
        Parameters = {
          TableName = aws_dynamodb_table.processing_state.name
          Key = {
            customer_id = { "S.$" = "$.customer_id" }
            sk          = { S = "WATERMARK" }
          }
          UpdateExpression         = "SET #st = :s"
          ExpressionAttributeNames = { "#st" = "status" }
          ExpressionAttributeValues = {
            ":s" = { S = "FAILED" }
          }
        }
        ResultPath = null
        Next       = "ExecutionFailed"
      }

      ExecutionFailed = {
        Type  = "Fail"
        Error = "PipelineExecutionFailed"
        "Cause.$" = "States.JsonToString($.error)"
      }
    }
  })
}
