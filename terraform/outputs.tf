output "api_gateway_invoke_url" {
  description = "Base URL for all API endpoints (append /v1/...)"
  value       = "${aws_api_gateway_stage.v1.invoke_url}"
}

output "api_gateway_id" {
  description = "API Gateway REST API ID"
  value       = aws_api_gateway_rest_api.rightsizer.id
}

output "recommendations_table_name" {
  description = "DynamoDB table name for recommendations"
  value       = aws_dynamodb_table.recommendations.name
}

output "analysis_jobs_queue_url" {
  description = "SQS URL for enqueuing analysis jobs (used by CLI trigger command)"
  value       = aws_sqs_queue.analysis_jobs.url
}

output "state_machine_arn" {
  description = "ARN of the Step Functions Express Workflow"
  value       = aws_sfn_state_machine.analysis.arn
}

output "athena_workgroup_name" {
  description = "Athena workgroup used for all rightsizer queries"
  value       = aws_athena_workgroup.rightsizer.name
}

output "athena_results_bucket" {
  description = "S3 bucket where Athena query results are written"
  value       = aws_s3_bucket.athena_results.bucket
}

output "cloudwatch_dashboard_url" {
  description = "Direct link to the CloudWatch dashboard"
  value       = "https://console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards:name=${aws_cloudwatch_dashboard.rightsizer.dashboard_name}"
}

output "dlq_url" {
  description = "SQS URL of the dead letter queue — monitor this for processing failures"
  value       = aws_sqs_queue.dlq.url
}
