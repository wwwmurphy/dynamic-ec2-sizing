# ── Athena results bucket ──────────────────────────────────────────────────────

resource "aws_s3_bucket" "athena_results" {
  bucket = "${local.prefix}-athena-results-${local.account_id}"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "athena_results" {
  bucket = aws_s3_bucket.athena_results.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "athena_results" {
  bucket = aws_s3_bucket.athena_results.id

  rule {
    id     = "expire-query-results"
    status = "Enabled"

    expiration {
      days = 7
    }
  }
}

resource "aws_s3_bucket_public_access_block" "athena_results" {
  bucket                  = aws_s3_bucket.athena_results.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ── Lambda artifact bucket (CI/CD writes zips here) ───────────────────────────
# This bucket is referenced by name via variable; we do NOT create it here because
# CI/CD pipelines own it. We just reference it with a data source for IAM purposes.

data "aws_s3_bucket" "artifacts" {
  bucket = var.lambda_artifact_bucket
}

# ── S3 Event Notification → SQS (late data detection) ─────────────────────────
# We attach a notification to the pre-existing data lake bucket so that every new
# Parquet file written to it sends a message to the late-data SQS queue.
# The rightsizer-late-data queue policy (in sqs.tf) allows s3.amazonaws.com to
# call SendMessage from this specific bucket.

resource "aws_s3_bucket_notification" "data_lake_events" {
  bucket = var.data_lake_bucket_name

  queue {
    queue_arn     = aws_sqs_queue.late_data.arn
    events        = ["s3:ObjectCreated:*"]
    filter_prefix = var.data_lake_prefix
    filter_suffix = ".parquet"
  }

  depends_on = [aws_sqs_queue_policy.late_data_allow_s3]
}
