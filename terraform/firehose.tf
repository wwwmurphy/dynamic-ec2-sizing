# ── S3 bucket for feedback data ────────────────────────────────────────────────

resource "aws_s3_bucket" "feedback" {
  bucket = "${local.prefix}-feedback-${local.account_id}"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "feedback" {
  bucket = aws_s3_bucket.feedback.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "feedback" {
  bucket                  = aws_s3_bucket.feedback.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "feedback" {
  bucket = aws_s3_bucket.feedback.id

  rule {
    id     = "expire-feedback"
    status = "Enabled"

    expiration {
      days = 180
    }
  }
}

# ── Glue table: feedback schema ────────────────────────────────────────────────
# Firehose references this table to drive Parquet serialization.
# Partition keys (year / month / day) must NOT appear in the column list —
# Firehose injects them into the S3 prefix via timestamp expressions and the
# Glue table's partition_keys block is used only by Athena for query pruning.

resource "aws_glue_catalog_table" "feedback" {
  name          = "feedback"
  database_name = aws_glue_catalog_database.rightsizer.name
  description   = "User feedback events delivered by Kinesis Firehose as Parquet"
  table_type    = "EXTERNAL_TABLE"

  storage_descriptor {
    location      = "s3://${aws_s3_bucket.feedback.bucket}/data/"
    input_format  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
      parameters            = { "serialization.format" = "1" }
    }

    columns { name = "recommendation_id" type = "string" }
    columns { name = "customer_id"       type = "string" }
    columns { name = "instance_id"       type = "string" }
    columns { name = "action"            type = "string" }
    columns { name = "reason"            type = "string" }
    columns { name = "user_id"           type = "string" }
    columns { name = "event_timestamp"   type = "string" }
  }

  partition_keys { name = "year";  type = "string" }
  partition_keys { name = "month"; type = "string" }
  partition_keys { name = "day";   type = "string" }
}

# ── IAM role for Firehose ──────────────────────────────────────────────────────

resource "aws_iam_role" "firehose" {
  name = "${local.prefix}-firehose"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "firehose.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "sts:ExternalId" = local.account_id }
      }
    }]
  })
}

resource "aws_iam_role_policy" "firehose_permissions" {
  name = "firehose-delivery"
  role = aws_iam_role.firehose.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "S3Write"
        Effect = "Allow"
        Action = [
          "s3:AbortMultipartUpload",
          "s3:GetBucketLocation",
          "s3:GetObject",
          "s3:ListBucket",
          "s3:ListBucketMultipartUploads",
          "s3:PutObject"
        ]
        Resource = [
          aws_s3_bucket.feedback.arn,
          "${aws_s3_bucket.feedback.arn}/*"
        ]
      },
      {
        Sid    = "GlueSchema"
        Effect = "Allow"
        Action = [
          "glue:GetTable",
          "glue:GetTableVersion",
          "glue:GetTableVersions"
        ]
        Resource = [
          "arn:aws:glue:${local.region}:${local.account_id}:catalog",
          "arn:aws:glue:${local.region}:${local.account_id}:database/${aws_glue_catalog_database.rightsizer.name}",
          "arn:aws:glue:${local.region}:${local.account_id}:table/${aws_glue_catalog_database.rightsizer.name}/${aws_glue_catalog_table.feedback.name}"
        ]
      },
      {
        Sid      = "CloudWatchLogs"
        Effect   = "Allow"
        Action   = ["logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.firehose_feedback.arn}:*"
      }
    ]
  })
}

# ── CloudWatch log group for Firehose delivery errors ─────────────────────────

resource "aws_cloudwatch_log_group" "firehose_feedback" {
  name              = "/aws/kinesisfirehose/${local.prefix}-feedback"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_stream" "firehose_feedback_s3" {
  name           = "S3Delivery"
  log_group_name = aws_cloudwatch_log_group.firehose_feedback.name
}

# ── Kinesis Firehose delivery stream ──────────────────────────────────────────
# The API Lambda calls PutRecord with a JSON payload. Firehose buffers records
# for up to 60 seconds or 64 MiB (whichever comes first), converts the batch
# to Parquet using the Glue schema, and writes to S3 partitioned by date.
# The 60-second buffer latency is acceptable because feedback is an ML training
# signal, not a hot-path operational read.

resource "aws_kinesis_firehose_delivery_stream" "feedback" {
  name        = "${local.prefix}-feedback"
  destination = "extended_s3"

  extended_s3_configuration {
    role_arn           = aws_iam_role.firehose.arn
    bucket_arn         = aws_s3_bucket.feedback.arn
    buffering_size     = 64   # MiB
    buffering_interval = 60   # seconds
    compression_format = "UNCOMPRESSED"  # Parquet handles its own compression

    prefix              = "data/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/"
    error_output_prefix = "errors/!{firehose:error-output-type}/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/"

    data_format_conversion_configuration {
      enabled = true

      input_format_configuration {
        deserializer {
          open_x_json_ser_de {}
        }
      }

      output_format_configuration {
        serializer {
          parquet_ser_de {
            compression = "SNAPPY"
          }
        }
      }

      schema_configuration {
        role_arn      = aws_iam_role.firehose.arn
        database_name = aws_glue_catalog_database.rightsizer.name
        table_name    = aws_glue_catalog_table.feedback.name
        region        = local.region
        version_id    = "LATEST"
      }
    }

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = aws_cloudwatch_log_group.firehose_feedback.name
      log_stream_name = aws_cloudwatch_log_stream.firehose_feedback_s3.name
    }
  }
}
