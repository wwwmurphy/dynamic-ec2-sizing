variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Deployment environment (dev | staging | prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod"
  }
}

variable "data_lake_bucket_name" {
  description = "Name of the existing S3 bucket containing Parquet metric files (not created here)"
  type        = string
}

variable "data_lake_prefix" {
  description = "S3 key prefix under which metric files are stored (e.g. 'ec2-metrics/')"
  type        = string
  default     = "ec2-metrics/"
}

variable "lambda_artifact_bucket" {
  description = "S3 bucket where Lambda deployment ZIP packages are stored by CI/CD"
  type        = string
}

variable "lambda_artifact_version" {
  description = "Version tag / prefix for Lambda ZIP files (e.g. 'v1.2.3' or 'latest')"
  type        = string
  default     = "latest"
}

variable "analysis_schedule_expression" {
  description = "EventBridge cron/rate expression for the scheduled analysis trigger"
  type        = string
  default     = "rate(1 hour)"
}

variable "late_data_horizon_hours" {
  description = "Number of hours after nominal file time within which late data triggers reprocessing"
  type        = number
  default     = 48
}

variable "recommendation_ttl_days" {
  description = "Days before recommendation records expire via DynamoDB TTL"
  type        = number
  default     = 90
}

variable "dismissal_suppression_threshold" {
  description = "Number of dismissals before a recommendation is suppressed for 30 days"
  type        = number
  default     = 3
}

variable "athena_query_timeout_minutes" {
  description = "Maximum minutes an Athena query is allowed to run before being cancelled"
  type        = number
  default     = 5
}

variable "alert_email" {
  description = "Email address for CloudWatch alarm notifications"
  type        = string
  default     = ""
}

variable "api_throttle_burst_limit" {
  description = "API Gateway burst limit (requests)"
  type        = number
  default     = 200
}

variable "api_throttle_rate_limit" {
  description = "API Gateway steady-state rate limit (requests per second)"
  type        = number
  default     = 100
}

variable "log_retention_days" {
  description = "CloudWatch log group retention in days"
  type        = number
  default     = 30
}
