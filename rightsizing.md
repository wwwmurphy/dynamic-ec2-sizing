# EC2 Instance Rightsizing — System Architecture

## 1. Overview

This system sits between pre-existing Parquet metric storage and the application API that surfaces recommendations to end users. Its responsibility is to:

1. Periodically query historical EC2 utilization data via Athena
2. Compute per-instance rightsizing recommendations using configurable utilization rules
3. Store those recommendations durably and serve them through a REST API
4. Capture user feedback (accept / dismiss / ignore) and record it as a training signal for ML-driven personalization
5. Lay the groundwork for automated resize execution and ML-driven personalization

The design follows three core principles:

- **Idempotency everywhere** — every write can be retried without producing duplicates.
- **Late data is a first-class concern** — watermarking and a reprocessing queue ensure that Parquet files arriving hours after
  their nominal hour do not silently produce stale recommendations.
- **Metrics and alarms are part of the feature** — recommendation staleness, pipeline
  failures, and API error rates are observable and alertable from day one.

---

## 2. Architecture Diagram

See `diagrams/architecture.svg`

---

## 3. Key Components

### 3.1 Data Query Layer

| Component | Role |
|---|---|
| **S3 Data Lake** | Existing Parquet files partitioned by `customer_id / year / month / day / hour`. Not owned by this system. |
| **Glue Data Catalog** | Schema registry. A Glue Crawler runs nightly to register new partitions. |
| **Athena Workgroup** | Isolated query context with per-query cost controls and results routed to a dedicated results bucket. |
| **S3 Results Bucket** | Athena writes CSV result sets here. The analysis Lambda reads them directly. |

The Athena query computes `APPROX_PERCENTILE` aggregates (p50 / p75 / p95) for CPU and memory over a rolling 7-day window per instance.
A `HAVING COUNT(*) >= 72` clause requires at least 72 hourly samples (3 days) before a recommendation is issued, preventing noise from
newly launched instances.

```sql
SELECT
  instance_id,
  instance_family_size,
  os,
  COUNT(*)                                    AS observation_count,
  APPROX_PERCENTILE(cpu_utilization,  0.50)   AS cpu_p50,
  APPROX_PERCENTILE(cpu_utilization,  0.75)   AS cpu_p75,
  APPROX_PERCENTILE(cpu_utilization,  0.95)   AS cpu_p95,
  APPROX_PERCENTILE(memory_utilization, 0.50) AS mem_p50,
  APPROX_PERCENTILE(memory_utilization, 0.75) AS mem_p75,
  APPROX_PERCENTILE(memory_utilization, 0.95) AS mem_p95
FROM ec2_metrics
WHERE customer_id = ?
  AND timestamp >= ?
  AND timestamp <  ?
GROUP BY instance_id, instance_family_size, os
HAVING COUNT(*) >= 72
```

### 3.2 Analysis Pipeline

The pipeline is orchestrated by an **AWS Step Functions Express Workflow** triggered hourly by **EventBridge Scheduler**. Express Workflows
are chosen over Standard because executions are short (< 5 min), high-volume (1/customer/hour in theory), and we need low per-execution cost.

States in the workflow:

```
CheckIdempotency → (already done?) → Succeed
                 → LockExecution
                 → SubmitAthenaQuery  (Athena .sync integration)
                 → ProcessResults     (Lambda: score instances, build recommendations)
                 → WriteRecommendations (Lambda: conditional DynamoDB puts)
                 → UpdateWatermark
                 → MarkComplete
```

The `SubmitAthenaQuery` state uses native `.sync` integration — Step Functions polls Athena internally, and execution blocks until query
completes or fails. This avoids managing a separate polling Lambda.

**Analysis Engine Lambda** applies rule-based scoring:

| Rule | Condition | Action |
|---|---|---|
| Strong downsize | p95_cpu < 20 % AND p95_mem < 20 % | Recommend 2 size steps down |
| Mild downsize | p95_cpu < 40 % AND p95_mem < 40 % | Recommend 1 size step down |
| Upsize warning | p50_cpu > 70 % OR p50_mem > 70 % | Recommend 1 size step up |
| Urgent upsize | p95_cpu > 90 % OR p95_mem > 90 % | Recommend 2 size steps up |
| No change | Otherwise | No recommendation emitted |

The engine resolves "size steps" against an ordered catalog of instance types within each family (eg, `m5.large → m5.xlarge → m5.2xlarge`).
Estimated monthly savings are computed from AWS public pricing API results baked into Lambda deployment package.

Feedback signals: the feedback store records every explicit user response — accept, dismiss,
or ignore — against each recommendation. These signals are the training corpus for future ML
personalization of thresholds and rule weights. The Analysis Engine reads feedback history
to inform confidence scoring on the current rule-based pass.

### 3.3 Storage Layer (DynamoDB)

Three tables:

**`rightsizer-recommendations`**

```
PK  HASH:  customer_id
SK  RANGE: INST#{instance_id}#WIN#{window_start_epoch}

Attributes: recommendation_id (UUID), current_type, recommended_type,
            recommendation_action (DOWNSIZE | UPSIZE | TERMINATE | NONE),
            confidence (HIGH | MEDIUM | LOW), status (ACTIVE | ACCEPTED |
            DISMISSED | EXPIRED | SUPERSEDED), metrics_summary (map),
            estimated_monthly_savings_usd,
            created_at, updated_at, ttl (90 days)

GSI-1 (recommendation_id-index): PK=recommendation_id       — direct lookup
GSI-2 (instance-status-index):   PK=instance_id, SK=status  — per-instance active recs
GSI-3 (customer-status-index):   PK=customer_id, SK=status#created_at — UI list view
```

**`rightsizer-processing-state`**

```
PK  HASH:  customer_id
SK  RANGE: WATERMARK  (or per-window: WIN#{epoch})

Attributes: last_window_end, last_processed_at, query_execution_id, status
```

**`rightsizer-idempotency`**

```
PK  HASH: idempotency_key  (SHA-256 of customer_id + window_start + window_end)

Attributes: status (RUNNING | COMPLETE | FAILED), started_at, ttl (24 h)
```

All tables use **on-demand (PAY_PER_REQUEST) billing** at this stage. Point-in-time recovery and SSE with AWS-managed keys are enabled on all tables.

### 3.4 Feedback Store (Firehose → S3/Parquet)

Feedback events are not stored in DynamoDB. Because feedback is write-once and read only by batch ML jobs, DynamoDB's random-read strengths are wasted there.
Instead the API Lambda calls `firehose:PutRecord` with a JSON payload; Firehose buffers and converts to Parquet before landing in S3.

| Component | Role |
|---|---|
| **API Lambda** | Calls `PutRecord` — one JSON event per feedback action |
| **Kinesis Firehose** | Buffers up to 60 s or 64 MiB, converts to Parquet (SNAPPY), writes to S3 |
| **S3 Feedback Bucket** | `data/year=…/month=…/day=…/` — partitioned by date, 180-day lifecycle |
| **Glue Catalog Table** | Schema definition used by Firehose for Parquet conversion and by Athena for ML queries |

Feedback record fields: `recommendation_id`, `customer_id`, `instance_id`, `action`
(ACCEPT | DISMISS | IGNORE), `reason`, `user_id`, `event_timestamp`.

The 60-second buffer lag is acceptable because feedback is a training signal with no hot-path read requirement. If a future feature
needs to show a user their own feedback history in real time, a thin DynamoDB write can be added to that path alone without changing this pipeline.

### 3.5 Queue Layer

| Queue | Purpose |
|---|---|
| `rightsizer-analysis-jobs` | Carries `{customer_id, window_start, window_end, triggered_by}` messages. Consumed by the Step Functions trigger Lambda to start executions. |
| `rightsizer-late-data` | S3 Event Notifications for the data lake land here when a new object is created. The Late Data Handler Lambda checks if the object's nominal hour falls within the reprocessing window (48 h). |
| `rightsizer-dlq` | Messages from either queue that fail all retries land here for inspection. |

Visibility timeout on `rightsizer-analysis-jobs` is set to 6 minutes — longer than maximum Step Functions Express Workflow execution time — so a
failed start does not produce duplicate executions.

### 3.6 API Layer

**API Gateway REST API** (regional, not edge-optimized, because customers are enterprise and access from known regions). All routes proxy
to a single **API Handler Lambda**, which routes internally using the path/method. WAF is attached for rate limiting and SQL-injection
protection on string parameters.

Routes:

```
GET    /v1/recommendations
       ?customer_id=  &instance_id=  &status=  &limit=  &next_token=

GET    /v1/recommendations/{recommendation_id}

POST   /v1/recommendations/{recommendation_id}/feedback
       Body: { "action": "ACCEPT"|"DISMISS"|"IGNORE", "reason": "..." }

POST   /v1/recommendations/{recommendation_id}/approve
       Body: { "maintenance_window": "2026-05-01T02:00:00Z" }   [future]

GET    /v1/customers/{customer_id}/summary

POST   /v1/analysis/trigger
       Body: { "customer_id": "...", "instance_id": "..." }      [admin/testing]

GET    /v1/analysis/jobs/{execution_arn}

GET    /v1/health
```

Authentication is handled upstream (eg, Cognito authorizer or an existing platform auth layer). Terraform includes a placeholder
`aws_api_gateway_authorizer` that can be wired to either.

The `POST /v1/analysis/trigger` endpoint is intentionally admin-gated. It enqueues a message to `rightsizer-analysis-jobs`,
which makes it easy to trigger analysis from the CLI test harness without any special internal access.

### 3.7 Observability

**CloudWatch Metrics** — the pipeline Lambda publishes these custom metrics to the
`Rightsizer` namespace:

| Metric | Dimension | Unit |
|---|---|---|
| `RecommendationsGenerated` | `CustomerID` | Count |
| `InstancesAnalyzed` | `CustomerID` | Count |
| `PipelineExecutionDurationMs` | `Stage` | Milliseconds |
| `AthenaQueryDurationMs` | — | Milliseconds |
| `LateDataSignalsReceived` | — | Count |
| `LateDataReprocessed` | — | Count |
| `FeedbackReceived` | `Action` | Count |
| `RecommendationAcceptanceRate` | `CustomerID` | Percent |

**CloudWatch Alarms:**

- Pipeline failure rate > 5 % over 1 hour → SNS alert
- `rightsizer-dlq` message count > 0 → SNS alert  
- API 5xx error rate > 1 % over 5 minutes → SNS alert
- Recommendation staleness: no new ACTIVE recommendations written in > 2 hours → alert

**X-Ray tracing** is enabled on all Lambda functions and API Gateway, giving a full trace
from API request through DynamoDB reads.

**CloudWatch Dashboard** — a single dashboard shows: recommendation counts by customer,
accept / dismiss / ignore rates, pipeline execution duration, Athena costs, DLQ depth.

---

## 4. Data Flow: End to End

### 4.1 Scheduled Analysis (Happy Path)

```
1. EventBridge Scheduler fires every hour for each active customer batch.

2. Trigger Lambda receives the event, computes execution_id = SHA-256(customer_id + window_start + window_end),
   and starts a Step Functions Express Workflow execution.

3. State machine:
   a. Attempts a conditional DynamoDB PutItem on the idempotency table. If key already exists (duplicate trigger),
      execution succeeds immediately without doing any work.
   b. Reads watermark from processing-state to determine analysis window (typically: last 7 days, ending at previous hour boundary).
   c. The SFN Trigger Lambda (before starting the execution) reads the watermark from
      DynamoDB and uses the window library to compute the window bounds and build the
      parameterized Athena SQL. This is passed as $.window in the execution input.
   d. Submits Athena query via native .sync integration. Step Functions waits (up to 5 min) for query to complete.
   e. Passes query execution ID to Analysis Engine Lambda, which reads CSV result from S3, scores each instance, and returns a
      list of recommendation objects.
   f. Recommendation Writer Lambda performs a DynamoDB BatchWriteItem with a ConditionExpression: only writes if item does not exist OR
      if new confidence score differs from stored one. This makes the write idempotent.
   g. Any existing ACTIVE recommendation for the same instance from a previous window is transactionally updated to SUPERSEDED in the same
      DynamoDB write batch.
   h. The watermark is updated with new window_end timestamp.
   i. The idempotency record is updated to COMPLETE with a 24-hour TTL.

4. The API Lambda, on the next read request, returns fresh ACTIVE recommendations from DynamoDB.
```

### 4.2 Late-Arriving Data

Parquet files occasionally arrive hours after the period they represent — a common reality with upstream batch pipelines.

```
1. When a new object is written to the data lake S3 bucket, S3 Event Notifications publish a message to the rightsizer-late-data SQS queue.
   The message carries the S3 object key, which encodes the nominal hour (eg, /year=2026/month=04/day=27/hour=03/).

2. The Late Data Handler Lambda parses nominal hour from key and compares to current watermark for the relevant customer.

3. If the nominal hour falls within last 48 hours (reprocessing window), the Lambda sends a message to rightsizer-analysis-jobs to
   trigger a reprocessing run for affected window. If nominal hour is older than 48 hours, a metric is emitted (LateDataDropped) and
   message is discarded — stale data is unlikely to materially change a recommendation.

4. The reprocessing run is identical to a scheduled run. The idempotency key for reprocessing includes the S3 object ETag so that multiple
   late-arrival signals for the same file do not produce multiple runs.

5. If new recommendations differ from the stored ones (different type or confidence), the writer supersedes the old records.
   If they are identical, the conditional write is a no-op.
```

### 4.3 User Feedback

```
1. User responds to a recommendation in the UI by choosing one of three explicit actions. The UI calls:
   POST /v1/recommendations/{id}/feedback
   Body: { "action": "ACCEPT"|"DISMISS"|"IGNORE", "reason": "..." }

2. API Handler Lambda:
   a. Calls firehose:PutRecord with a JSON event containing recommendation_id, customer_id, instance_id, action, reason,
      user_id, and event_timestamp. Firehose buffers and delivers to S3 as Parquet within 60 seconds.
   b. For ACCEPT and DISMISS, updates recommendation status in rightsizer-recommendations (ACCEPT → ACCEPTED, DISMISS → DISMISSED).
      IGNORE leaves the recommendation ACTIVE — it signals indifference, not rejection.
   c. Emits a CloudWatch metric FeedbackReceived{Action=<action>}.

3. All three feedback signals accumulate in the feedback table as a time-series of user responses per recommendation and per instance.
   This dataset is the primary training corpus for ML personalization:
   - Repeated dismissals on a class of recommendation → thresholds may be poorly calibrated for this customer's workload profile.
   - Accepts followed by stable utilization → the recommended type was appropriate; reinforces the rule that triggered it.
   - Ignores signal indifference — useful as a weak negative label in a ranking or preference model.

4. A future weekly SageMaker job reads the feedback table and updates per-customer threshold parameters in Parameter Store.
   The Analysis Engine reads those parameters at cold start, making personalization live without a Lambda deployment.
```

---

## 5. Idempotency Design

Every write in the system is safe to retry:

| Layer | Mechanism |
|---|---|
| Step Functions execution start | `name` field set to the SHA-256 execution_id; duplicate starts are rejected by SFN |
| DynamoDB idempotency table | First state checks for existing key; concurrent starts race on a `ConditionExpression: attribute_not_exists(idempotency_key)` — exactly one wins |
| Recommendation writes | `ConditionExpression` allows write only if not present or if scoring changed; same recommendation written twice is a no-op |
| SQS late-data queue | Message deduplication ID set to S3 ETag — duplicate S3 events produce one message |
| API feedback | Feedback records are append-only; the counter increment is an atomic ADD on DynamoDB — even if the Lambda is retried, the counter reflects reality |

---

## 6. Late-Arriving Data and Windowing

The analysis window is a **7-day trailing tumbling window**, re-evaluated every hour. "Tumbling" means windows are non-overlapping from a
storage perspective — each recommendation record carries the window start/end it was derived from. A new window supersedes the old one.

The **reprocessing horizon** is 48 hours. Any data file with a nominal timestamp within the
last 48 hours will trigger a reprocessing run. Beyond 48 hours:

- The data is almost certainly from a failed upstream batch.
- The recommendation based on 7 days of data changes negligibly with one missed hour.
- The operational cost of unbounded reprocessing is not justified.

The watermark stored in `rightsizer-processing-state` records `last_window_end`. The Late Data Handler compares the file's nominal hour
against `last_window_end - 48h`. If the file falls between those two timestamps, reprocessing is triggered.

---

## 7. Future Extensibility

The architecture is designed to accommodate the optional capabilities without restructuring:

**Automated resize execution**

The `POST /v1/recommendations/{id}/approve` endpoint and `maintenance_window` field are already present. A future Step Functions
workflow can be triggered by the approval write in DynamoDB (DynamoDB Streams → EventBridge Pipes → SFN). The execution would
call EC2 `ModifyInstanceAttribute` or an instance replacement flow, scoped to the maintenance window time using EventBridge Scheduler.

**Multi-metric support**

The Athena query and scoring rules are parameterized. Adding more resizing metrics, such as network I/O or disk utilization,
requires adding columns to the query and extending the rule set — the pipeline topology does not change.

**ML-driven recommendation refinement**

The feedback S3/Parquet store captures every explicit user response — accept, dismiss, or ignore — with optional reason text.
Because feedback lands in S3 as Parquet, a weekly SageMaker training job can query it directly via Athena (the same workgroup used for metrics).

The ML model could as simple as a PID control algorithm or it could employ a Reinforcement Learning (RL) technique.

It would be interesting to determine if we can derive sizing recommendations for one customer from the feedback data of other customers. Statistical 
distribution relevance would be an issue but could be handled through offline training and by grouping customers into similar categories based on 
these Federal classifications: NAICS, SIC, CAGE and IRS Business Activity.

The job updates per-customer threshold parameters in Parameter Store. The Analysis Engine Lambda reads those parameters at cold start,
so a model update takes effect on the next execution without a Lambda deployment.

The Idempotency Keys table and the Processing State watermarks table in DynamoDB could be replaced with REDIS tables. It's potential volatility could be handled by synchronizing with maintenance windows.

---

## 8. Key Tradeoffs

| Decision | Alternative Considered | Rationale |
|---|---|---|
| Step Functions Express for orchestration | ECS Fargate task | Express Workflows give per-step retries, built-in Athena .sync integration, and CloudWatch execution history at lower operational cost than container management for sub-5-minute workloads |
| DynamoDB for recommendations | RDS PostgreSQL | DynamoDB scales to any customer count without connection pool management; access patterns (PK lookups + single-table GSIs) fit DynamoDB well; no joins required |
| Single API Handler Lambda | One Lambda per route | Reduces cold-start surface area and simplifies IAM management; routing is trivial; can be split later without API change |
| Rule-based scoring | ML model from day one | Rules are interpretable, easy to audit, and require no training data — appropriate for v1; the data model is designed to feed an ML model later |
| 48-hour reprocessing window | Infinite reprocessing | Bounded cost; 7-day window means one missed hour (1.4 % of data) has negligible recommendation impact; operational simplicity |
| REST API over GraphQL | GraphQL | Simpler auth, simpler caching, sufficient for known read patterns; can add GraphQL later |

