# ── Athena workgroup ───────────────────────────────────────────────────────────

resource "aws_athena_workgroup" "rightsizer" {
  name        = local.prefix
  description = "Isolated workgroup for rightsizer analysis queries"
  state       = "ENABLED"

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = 10 * 1024 * 1024 * 1024  # 10 GiB safety cap

    result_configuration {
      output_location = "s3://${aws_s3_bucket.athena_results.bucket}/results/"

      encryption_configuration {
        encryption_option = "SSE_S3"
      }
    }

    engine_version {
      selected_engine_version = "Athena engine version 3"
    }
  }
}

# ── Athena database (maps to Glue catalog database) ───────────────────────────

resource "aws_athena_database" "rightsizer" {
  name   = aws_glue_catalog_database.rightsizer.name
  bucket = aws_s3_bucket.athena_results.bucket

  # The Glue crawler already creates the tables; this resource ensures the
  # database exists before any query runs.
  force_destroy = true
}

# ── Named query: per-instance percentile aggregation ──────────────────────────
# This is a reference query saved in the workgroup. The actual execution uses
# parameterized SQL built dynamically by the SFN Trigger Lambda (window library), but this
# named query serves as living documentation of the intended SQL pattern.

resource "aws_athena_named_query" "instance_percentiles" {
  name      = "${local.prefix}-instance-percentiles"
  workgroup = aws_athena_workgroup.rightsizer.name
  database  = aws_athena_database.rightsizer.name
  description = "Reference: per-instance CPU/memory percentile aggregation for one analysis window"

  query = <<-SQL
    SELECT
      instance_id,
      instance_family_size,
      os,
      COUNT(*)                                    AS observation_count,
      APPROX_PERCENTILE(cpu_utilization,    0.50) AS cpu_p50,
      APPROX_PERCENTILE(cpu_utilization,    0.75) AS cpu_p75,
      APPROX_PERCENTILE(cpu_utilization,    0.95) AS cpu_p95,
      APPROX_PERCENTILE(memory_utilization, 0.50) AS mem_p50,
      APPROX_PERCENTILE(memory_utilization, 0.75) AS mem_p75,
      APPROX_PERCENTILE(memory_utilization, 0.95) AS mem_p95
    FROM ec2_metrics
    WHERE customer_id   = '<CUSTOMER_ID>'
      AND timestamp    >= TIMESTAMP '<WINDOW_START>'
      AND timestamp     < TIMESTAMP '<WINDOW_END>'
    GROUP BY instance_id, instance_family_size, os
    HAVING COUNT(*) >= 72
  SQL
}
