locals {
  prefix     = "rightsizer-${var.environment}"
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.name

  # Lambda artifact S3 keys
  lambda_keys = {
    analysis_engine       = "${var.lambda_artifact_version}/analysis-engine.zip"
    recommendation_writer = "${var.lambda_artifact_version}/recommendation-writer.zip"
    late_data_handler     = "${var.lambda_artifact_version}/late-data-handler.zip"
    api_handler          = "${var.lambda_artifact_version}/api-handler.zip"
    sfn_trigger          = "${var.lambda_artifact_version}/sfn-trigger.zip"
  }

  # Common Lambda environment variables shared by processing functions
  common_lambda_env = {
    ENVIRONMENT                     = var.environment
    AWS_REGION_NAME                 = var.aws_region
    RECOMMENDATIONS_TABLE           = aws_dynamodb_table.recommendations.name
    FEEDBACK_FIREHOSE_STREAM_NAME   = aws_kinesis_firehose_delivery_stream.feedback.name
    PROCESSING_STATE_TABLE          = aws_dynamodb_table.processing_state.name
    IDEMPOTENCY_TABLE               = aws_dynamodb_table.idempotency.name
    ATHENA_WORKGROUP                = aws_athena_workgroup.rightsizer.name
    ATHENA_DATABASE                 = aws_athena_database.rightsizer.name
    ATHENA_RESULTS_BUCKET           = aws_s3_bucket.athena_results.bucket
    DATA_LAKE_BUCKET                = var.data_lake_bucket_name
    DATA_LAKE_PREFIX                = var.data_lake_prefix
    ANALYSIS_JOBS_QUEUE_URL         = aws_sqs_queue.analysis_jobs.url
    LATE_DATA_HORIZON_HOURS         = tostring(var.late_data_horizon_hours)
    DISMISSAL_SUPPRESSION_THRESHOLD = tostring(var.dismissal_suppression_threshold)
    RECOMMENDATION_TTL_DAYS         = tostring(var.recommendation_ttl_days)
    POWERTOOLS_SERVICE_NAME         = "rightsizer"
    LOG_LEVEL                       = var.environment == "prod" ? "WARNING" : "DEBUG"
  }

  # Tags applied to every resource (supplement provider default_tags)
  extra_tags = {
    Component = "rightsizer"
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
