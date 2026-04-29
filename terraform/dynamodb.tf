# ── Recommendations table ──────────────────────────────────────────────────────

resource "aws_dynamodb_table" "recommendations" {
  name         = "${local.prefix}-recommendations"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "customer_id"
  range_key    = "sk"  # INST#{instance_id}#WIN#{window_start_epoch}

  attribute {
    name = "customer_id"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  attribute {
    name = "recommendation_id"
    type = "S"
  }

  attribute {
    name = "instance_id"
    type = "S"
  }

  attribute {
    name = "status_created"  # composite: "{status}#{created_at}" for range filtering
    type = "S"
  }

  # Direct lookup by recommendation_id (used by feedback and approve endpoints)
  global_secondary_index {
    name            = "recommendation_id-index"
    hash_key        = "recommendation_id"
    projection_type = "ALL"
  }

  # Per-instance recommendation history (used by analysis engine to read feedback signals)
  global_secondary_index {
    name            = "instance-index"
    hash_key        = "instance_id"
    range_key       = "status_created"
    projection_type = "INCLUDE"
    non_key_attributes = [
      "customer_id", "recommendation_id", "current_type",
      "recommended_type", "confidence"
    ]
  }

  # Customer-level list view filtered by status (primary UI read pattern)
  global_secondary_index {
    name            = "customer-status-index"
    hash_key        = "customer_id"
    range_key       = "status_created"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }
}

# ── Processing state table (watermarks) ────────────────────────────────────────

resource "aws_dynamodb_table" "processing_state" {
  name         = "${local.prefix}-processing-state"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "customer_id"
  range_key    = "sk"  # "WATERMARK" or "WIN#{epoch}"

  attribute {
    name = "customer_id"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }
}

# ── Idempotency table ──────────────────────────────────────────────────────────

resource "aws_dynamodb_table" "idempotency" {
  name         = "${local.prefix}-idempotency"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "idempotency_key"

  attribute {
    name = "idempotency_key"
    type = "S"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  server_side_encryption {
    enabled = true
  }
}
