# ── Glue catalog database ──────────────────────────────────────────────────────

resource "aws_glue_catalog_database" "rightsizer" {
  name        = replace("${local.prefix}_metrics", "-", "_")
  description = "EC2 utilization metrics for rightsizing analysis"
}

# ── Glue crawler — registers new Parquet partitions nightly ───────────────────

resource "aws_iam_role" "glue_crawler" {
  name = "${local.prefix}-glue-crawler"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "glue.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "glue_service" {
  role       = aws_iam_role.glue_crawler.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole"
}

resource "aws_iam_role_policy" "glue_s3_read" {
  name = "s3-data-lake-read"
  role = aws_iam_role.glue_crawler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["s3:GetObject", "s3:ListBucket"]
      Resource = [
        "arn:aws:s3:::${var.data_lake_bucket_name}",
        "arn:aws:s3:::${var.data_lake_bucket_name}/${var.data_lake_prefix}*"
      ]
    }]
  })
}

resource "aws_glue_crawler" "ec2_metrics" {
  name          = "${local.prefix}-ec2-metrics"
  role          = aws_iam_role.glue_crawler.arn
  database_name = aws_glue_catalog_database.rightsizer.name
  description   = "Crawls EC2 hourly metric Parquet files and registers new partitions"
  schedule      = "cron(0 2 * * ? *)"  # 02:00 UTC daily

  s3_target {
    path       = "s3://${var.data_lake_bucket_name}/${var.data_lake_prefix}"
    exclusions = ["**/_metadata", "**/_SUCCESS"]
  }

  schema_change_policy {
    delete_behavior = "LOG"
    update_behavior = "UPDATE_IN_DATABASE"
  }

  recrawl_policy {
    recrawl_behavior = "CRAWL_NEW_FOLDERS_ONLY"
  }

  configuration = jsonencode({
    Version = 1.0
    CrawlerOutput = {
      Partitions = { AddOrUpdateBehavior = "InheritFromTable" }
    }
    Grouping = {
      TableGroupingPolicy = "CombineCompatibleSchemas"
    }
  })
}
