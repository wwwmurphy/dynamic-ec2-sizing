# EC2 Instance Rightsizing — System Design

A system design for an EC2 instance rightsizing recommendation engine. The system
sits between pre-existing hourly Parquet metric storage and an application API,
analyzing CPU and memory utilization to surface actionable resize recommendations
and capture user feedback as a training signal for future ML personalization.

---

## Contents

| File | Description |
|---|---|
| [`rightsizing.md`](rightsizing.md) | Full written architecture: components, data flow, idempotency, windowing, observability, tradeoffs |
| [`cli-design.md`](cli-design.md) | Design of the `rightsizer` CLI — end-to-end test harness and developer tool |
| [`diagrams/`](diagrams/) | Graphviz source files for all diagrams plus rendered SVG for each |
| [`terraform/`](terraform/) | AWS infrastructure as Terraform HCL |

---

## Diagrams

All diagrams are in [Graphviz](https://graphviz.org) `.dot` format. Render with:

```bash
dot -Tsvg diagrams/architecture.dot -o diagrams/architecture.svg
dot -Tsvg diagrams/data-flow.dot   -o diagrams/data-flow.svg
dot -Tsvg diagrams/cli.dot         -o diagrams/cli.svg
```

| File | Contents |
|---|---|
| `diagrams/architecture.dot` | Full system component diagram — clusters for data layer, processing pipeline, queue layer, storage, feedback store, and observability |
| `diagrams/data-flow.dot` | Numbered step-by-step flow for the three paths: scheduled analysis, late-arriving data, and user feedback |
| `diagrams/cli.dot` | CLI internal architecture — command groups, scenario engine, formatters, and API endpoint mapping |

---

## Terraform

Infrastructure is modeled for AWS and organized by service area. It is not
intended for direct `terraform apply` without first supplying real values for
the required variables.

### Required variables

| Variable | Description |
|---|---|
| `data_lake_bucket_name` | Name of the existing S3 bucket containing the Parquet metric files |
| `lambda_artifact_bucket` | S3 bucket where CI/CD stores Lambda deployment ZIP packages |

### Usage

```bash
cd terraform

terraform init

terraform plan \
  -var="data_lake_bucket_name=my-metrics-bucket" \
  -var="lambda_artifact_bucket=my-artifacts-bucket" \
  -var="environment=dev" \
  -var="alert_email=ops@example.com"
```

### File map

| File | Resources |
|---|---|
| `providers.tf` | AWS provider, version constraints, S3 backend |
| `variables.tf` | All input variables with descriptions and defaults |
| `locals.tf` | Computed names, shared Lambda environment variables |
| `outputs.tf` | API URL, queue URLs, dashboard link |
| `s3.tf` | Athena results bucket, S3 event notification for late data |
| `glue.tf` | Glue catalog database, nightly crawler |
| `athena.tf` | Athena workgroup, named reference query |
| `dynamodb.tf` | Recommendations, processing state, and idempotency tables |
| `firehose.tf` | Feedback S3 bucket, Glue schema table, Firehose delivery stream |
| `sqs.tf` | Analysis jobs queue, late-data queue, dead-letter queue |
| `iam.tf` | Least-privilege IAM roles and policies for every component |
| `lambda.tf` | Analysis engine, recommendation writer, late-data handler, SFN trigger, API handler |
| `step_functions.tf` | Express Workflow state machine (idempotency lock → Athena → score → write) |
| `eventbridge.tf` | Hourly EventBridge Scheduler with jitter |
| `api_gateway.tf` | REST API, routes, authorizer placeholder, usage plan |
| `cloudwatch.tf` | Metric filters, alarms, SNS alert topic, dashboard |
| `modules/apigw_lambda_route/` | Reusable module: API Gateway method + Lambda proxy integration |

---

## System Summary

Hourly EC2 utilization metrics (CPU, memory) are stored as Parquet in S3 and
queryable via Athena. An EventBridge Scheduler triggers a Step Functions Express
Workflow every hour. The workflow locks against an idempotency key, submits a
percentile aggregation query to Athena (`.sync` integration), passes the results
to an Analysis Engine Lambda that applies rule-based scoring, and writes
recommendations to DynamoDB with conditional expressions that make every write
safe to retry.

Late-arriving Parquet files are handled via S3 Event Notifications → SQS → a
Late Data Handler Lambda that checks a per-customer watermark and requeues
reprocessing jobs within a 48-hour horizon.

User feedback (accept / dismiss / ignore) is written to Kinesis Firehose, which
delivers Parquet files to S3 within 60 seconds. This store is queryable directly
by Athena alongside the metric data, providing a ready training corpus for future
ML personalization of recommendation thresholds.

See [`rightsizing.md`](rightsizing.md) for the full design rationale.
