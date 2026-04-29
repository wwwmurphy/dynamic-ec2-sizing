# ── REST API ───────────────────────────────────────────────────────────────────

resource "aws_api_gateway_rest_api" "rightsizer" {
  name        = local.prefix
  description = "Rightsizer recommendation API"

  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

# ── CloudWatch log role for API Gateway account-level setting ─────────────────

resource "aws_iam_role" "apigw_cloudwatch" {
  name = "${local.prefix}-apigw-cw"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "apigateway.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "apigw_cw_logs" {
  role       = aws_iam_role.apigw_cloudwatch.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonAPIGatewayPushToCloudWatchLogs"
}

resource "aws_api_gateway_account" "this" {
  cloudwatch_role_arn = aws_iam_role.apigw_cloudwatch.arn
}

# ── /v1 resource ───────────────────────────────────────────────────────────────

resource "aws_api_gateway_resource" "v1" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_rest_api.rightsizer.root_resource_id
  path_part   = "v1"
}

# ── /v1/health ─────────────────────────────────────────────────────────────────

resource "aws_api_gateway_resource" "health" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.v1.id
  path_part   = "health"
}

module "health_get" {
  source          = "./modules/apigw_lambda_route"
  rest_api_id     = aws_api_gateway_rest_api.rightsizer.id
  resource_id     = aws_api_gateway_resource.health.id
  http_method     = "GET"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization   = "NONE"
}

# ── /v1/recommendations ────────────────────────────────────────────────────────

resource "aws_api_gateway_resource" "recommendations" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.v1.id
  path_part   = "recommendations"
}

module "recommendations_get" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.recommendations.id
  http_method       = "GET"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

# /v1/recommendations/{recommendation_id}

resource "aws_api_gateway_resource" "recommendation_id" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.recommendations.id
  path_part   = "{recommendation_id}"
}

module "recommendation_get" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.recommendation_id.id
  http_method       = "GET"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

# /v1/recommendations/{recommendation_id}/feedback

resource "aws_api_gateway_resource" "feedback" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.recommendation_id.id
  path_part   = "feedback"
}

module "feedback_post" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.feedback.id
  http_method       = "POST"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

# /v1/recommendations/{recommendation_id}/approve

resource "aws_api_gateway_resource" "approve" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.recommendation_id.id
  path_part   = "approve"
}

module "approve_post" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.approve.id
  http_method       = "POST"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

# ── /v1/customers/{customer_id}/summary ───────────────────────────────────────

resource "aws_api_gateway_resource" "customers" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.v1.id
  path_part   = "customers"
}

resource "aws_api_gateway_resource" "customer_id" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.customers.id
  path_part   = "{customer_id}"
}

resource "aws_api_gateway_resource" "summary" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.customer_id.id
  path_part   = "summary"
}

module "summary_get" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.summary.id
  http_method       = "GET"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

# ── /v1/analysis ───────────────────────────────────────────────────────────────

resource "aws_api_gateway_resource" "analysis" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.v1.id
  path_part   = "analysis"
}

resource "aws_api_gateway_resource" "analysis_trigger" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.analysis.id
  path_part   = "trigger"
}

module "analysis_trigger_post" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.analysis_trigger.id
  http_method       = "POST"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

resource "aws_api_gateway_resource" "analysis_jobs" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.analysis.id
  path_part   = "jobs"
}

resource "aws_api_gateway_resource" "analysis_job_id" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  parent_id   = aws_api_gateway_resource.analysis_jobs.id
  path_part   = "{execution_arn}"
}

module "analysis_job_get" {
  source            = "./modules/apigw_lambda_route"
  rest_api_id       = aws_api_gateway_rest_api.rightsizer.id
  resource_id       = aws_api_gateway_resource.analysis_job_id.id
  http_method       = "GET"
  lambda_invoke_arn = aws_lambda_function.api_handler.invoke_arn
  authorization     = "CUSTOM"
  authorizer_id     = aws_api_gateway_authorizer.platform.id
}

# ── Authorizer (placeholder — wire to your platform auth Lambda or Cognito) ────

resource "aws_api_gateway_authorizer" "platform" {
  name                   = "${local.prefix}-platform-auth"
  rest_api_id            = aws_api_gateway_rest_api.rightsizer.id
  type                   = "REQUEST"
  authorizer_uri         = "arn:aws:apigateway:${local.region}:lambda:path/2015-03-31/functions/REPLACE_WITH_AUTH_LAMBDA_ARN/invocations"
  identity_source        = "method.request.header.Authorization"
  authorizer_result_ttl_in_seconds = 300
}

# ── Deployment and stage ───────────────────────────────────────────────────────

resource "aws_api_gateway_deployment" "v1" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id

  # Force a redeployment whenever any method or integration changes.
  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.recommendations.id,
      aws_api_gateway_resource.recommendation_id.id,
      aws_api_gateway_resource.feedback.id,
      aws_api_gateway_resource.approve.id,
      aws_api_gateway_resource.summary.id,
      aws_api_gateway_resource.analysis_trigger.id,
      aws_api_gateway_resource.analysis_job_id.id,
      aws_api_gateway_resource.health.id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_cloudwatch_log_group" "api_gateway" {
  name              = "/aws/apigateway/${local.prefix}"
  retention_in_days = var.log_retention_days
}

resource "aws_api_gateway_stage" "v1" {
  rest_api_id   = aws_api_gateway_rest_api.rightsizer.id
  deployment_id = aws_api_gateway_deployment.v1.id
  stage_name    = "v1"
  description   = "Production v1 stage"

  xray_tracing_enabled = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_gateway.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      resourcePath   = "$context.resourcePath"
      status         = "$context.status"
      responseLength = "$context.responseLength"
      errorMessage   = "$context.error.message"
    })
  }
}

resource "aws_api_gateway_method_settings" "all" {
  rest_api_id = aws_api_gateway_rest_api.rightsizer.id
  stage_name  = aws_api_gateway_stage.v1.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    logging_level          = "ERROR"
    data_trace_enabled     = false
    throttling_burst_limit = var.api_throttle_burst_limit
    throttling_rate_limit  = var.api_throttle_rate_limit
  }
}

# ── Usage plan and API key (for CLI / service-to-service callers) ──────────────

resource "aws_api_gateway_usage_plan" "default" {
  name        = "${local.prefix}-default"
  description = "Default usage plan for Rightsizer API consumers"

  api_stages {
    api_id = aws_api_gateway_rest_api.rightsizer.id
    stage  = aws_api_gateway_stage.v1.stage_name
  }

  throttle_settings {
    burst_limit = var.api_throttle_burst_limit
    rate_limit  = var.api_throttle_rate_limit
  }
}

resource "aws_api_gateway_api_key" "cli" {
  name        = "${local.prefix}-cli-key"
  description = "API key for the rightsizer CLI tool"
  enabled     = true
}

resource "aws_api_gateway_usage_plan_key" "cli" {
  key_id        = aws_api_gateway_api_key.cli.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.default.id
}

# ── Reusable route module ──────────────────────────────────────────────────────
# Kept inline as a local module to avoid a separate module directory.
# Each route = aws_api_gateway_method + aws_api_gateway_integration.
