# Rightsizer CLI — Design Document

## 1. Purpose

`rightsizer` is a command-line tool that exercises every public API endpoint of the
Rightsizing system. It is designed for:

- **End-to-end testing** — trigger analysis, poll for completion, read recommendations, and
  submit feedback in a single script.
- **Regression testing** — run a predefined scenario against a staging environment and
  assert expected outcomes.
- **Developer ergonomics** — a faster way to interact with the API than curl or the UI
  during development.

The tool makes no assumptions about internal system state. It drives the system entirely
through the public REST API, so it tests exactly what a real client would experience.

---

## 2. Installation

```bash
pip install rightsizer-cli          # from PyPI (internal index)
# or
pipx install rightsizer-cli         # isolated environment
```

Requires Python 3.11+. No other runtime dependencies beyond `httpx`, `click`, `rich`,
`pydantic`, and `pytest` (for the test runner mode).

---

## 3. Configuration

Configuration is resolved in this priority order (highest wins):

1. CLI flags (e.g., `--api-url`)
2. Environment variables (`RIGHTSIZER_API_URL`, `RIGHTSIZER_API_KEY`, `RIGHTSIZER_CUSTOMER_ID`)
3. `~/.rightsizer/config.json`
4. Built-in defaults

```json
{
  "api_url": "https://api.rightsizer.example.com",
  "api_key": "...",
  "default_customer_id": "cust-123",
  "output_format": "table",
  "timeout_seconds": 30,
  "poll_interval_seconds": 5,
  "poll_max_attempts": 60
}
```

The API key is passed as an `X-Api-Key` header on every request. No credentials are
stored in command history.

---

## 4. Command Reference

### Top-level

```
rightsizer [OPTIONS] COMMAND [ARGS]...

Options:
  --api-url TEXT           Override API base URL
  --api-key TEXT           Override API key
  --customer-id TEXT       Override default customer ID
  --output [table|json|csv]  Output format  [default: table]
  --verbose / --no-verbose Show request/response details
  --dry-run                Print what would be sent; do not call API
  --version                Show version and exit
  --help
```

### `recommendations` group

```
rightsizer recommendations list
  --customer-id TEXT        (required if not configured)
  --instance-id TEXT        Filter to one instance
  --status [active|accepted|dismissed|all]  [default: active]
  --limit INT               [default: 50]
  --next-token TEXT         Pagination cursor

rightsizer recommendations get <RECOMMENDATION_ID>

rightsizer recommendations feedback <RECOMMENDATION_ID>
  --action [accept|dismiss]  (required)
  --reason TEXT              Optional free-text reason

rightsizer recommendations approve <RECOMMENDATION_ID>
  --maintenance-window TEXT  ISO8601 datetime for scheduled execution
```

### `analysis` group

```
rightsizer analysis trigger
  --customer-id TEXT   (required)
  --instance-id TEXT   Optional: scope to one instance

rightsizer analysis status <EXECUTION_ARN>
  --wait               Poll until terminal state (COMPLETE | FAILED)
  --timeout INT        Max seconds to wait  [default: 300]
```

### `customers` group

```
rightsizer customers summary
  --customer-id TEXT   (required)
```

### `test` group

```
rightsizer test run
  --customer-id TEXT    Customer to use for the test scenario  (required)
  --instance-id TEXT    Instance to target  (required)
  --scenario [full|readonly|feedback]  [default: full]
  --assert              Fail with exit code 1 if assertions fail
  --report [console|json]  [default: console]
  --report-file PATH    Write report to file instead of stdout

rightsizer test list-scenarios
```

### `health` command

```
rightsizer health
  --verbose   Show component-level detail
```

---

## 5. Test Scenarios

The `rightsizer test run` command executes a scripted scenario end-to-end and reports
pass/fail for each step.

### `full` scenario (default)

```
Step 1  HEALTH CHECK             GET /v1/health
        Assert: HTTP 200, status == "ok"

Step 2  TRIGGER ANALYSIS         POST /v1/analysis/trigger
        Assert: HTTP 202, execution_arn present

Step 3  POLL ANALYSIS            GET /v1/analysis/jobs/{arn}
        Poll until status IN [COMPLETE, FAILED] or timeout
        Assert: status == COMPLETE

Step 4  LIST RECOMMENDATIONS     GET /v1/recommendations?customer_id=&status=active
        Assert: HTTP 200, at least one recommendation returned

Step 5  GET RECOMMENDATION       GET /v1/recommendations/{id}
        Assert: HTTP 200, fields: recommendation_id, current_type, recommended_type,
                confidence, status, estimated_monthly_savings_usd

Step 6  SUBMIT DISMISS FEEDBACK  POST /v1/recommendations/{id}/feedback
        Body: { "action": "DISMISS", "reason": "test scenario" }
        Assert: HTTP 204

Step 7  VERIFY FEEDBACK RECORDED GET /v1/recommendations/{id}
        Assert: status still ACTIVE (single dismissal does not suppress),
                dismissal_count == 1

Step 8  CUSTOMER SUMMARY         GET /v1/customers/{customer_id}/summary
        Assert: HTTP 200, totals consistent with observed recommendations
```

### `readonly` scenario

Runs Steps 1, 4, 5, 8 only — safe to run against production without mutation.

### `feedback` scenario

Runs Steps 1, 4, 6, 7 — verifies the feedback loop without triggering analysis.

---

## 6. Output Formats

### Report formats (for `test run`)

`console` (default) uses **rich** to render a color-coded step table directly to the
terminal. `json` writes a structured Python dict serialized to JSON:

```json
{
  "scenario": "full",
  "customer_id": "cust-acme",
  "instance_id": "i-0a1b2c3d",
  "passed": 7,
  "failed": 1,
  "duration_seconds": 34.2,
  "steps": [
    { "name": "HEALTH CHECK", "status": "PASS", "duration_seconds": 0.4 },
    { "name": "TRIGGER ANALYSIS", "status": "PASS", "duration_seconds": 0.8 },
    { "name": "SUBMIT DISMISS FEEDBACK", "status": "FAIL",
      "duration_seconds": 0.3,
      "error": "Expected HTTP 204, got 500: Internal Server Error" }
  ]
}
```

The `--report-file` flag writes the output to a file. A Python helper script
(`tools/parse_report.py`, included in the repo) reads the JSON and exits non-zero if any
steps failed — usable as a CI gate without external tooling.

### `table` (default for data commands)

```
┌──────────────────────────┬────────────┬──────────────┬──────────────┬──────────────┬──────────┐
│ Recommendation ID        │ Instance   │ Current Type │ Rec. Type    │ Savings/mo   │ Status   │
├──────────────────────────┼────────────┼──────────────┼──────────────┼──────────────┼──────────┤
│ rec-abc123               │ i-0a1b2c3d │ m5.xlarge    │ m5.large     │ $73.00       │ ACTIVE   │
│ rec-def456               │ i-0e5f6g7h │ r5.2xlarge   │ r5.xlarge    │ $146.00      │ ACTIVE   │
└──────────────────────────┴────────────┴──────────────┴──────────────┴──────────────┴──────────┘
```

### `json`

Raw API response body, pretty-printed. Suitable for piping to `jq`.

### `csv`

Header row + data rows. Suitable for import into spreadsheets.

---

## 7. Exit Codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | API returned an error response |
| 2 | Configuration error (missing required config) |
| 3 | Timeout waiting for async operation |
| 4 | Assertion failure (in `test run --assert` mode) |

The exit code is the primary CI gate. The JSON report is for human inspection and
post-processing with standard Python tooling (`json` stdlib, `jq`, or `parse_report.py`).

---

## 8. Internal Architecture

```
cli/
├── __main__.py          Entry point; builds Click app from command groups
├── config.py            Loads and merges config from all sources
├── client.py            Thin httpx wrapper; adds auth header, retries on 429/503
├── commands/
│   ├── recommendations.py
│   ├── analysis.py
│   ├── customers.py
│   ├── test_runner.py   Scenario engine; each step is a TestStep dataclass
│   └── health.py
├── formatters/
│   ├── table.py         rich.table renderer
│   ├── json_fmt.py
│   └── csv_fmt.py
├── models/
│   ├── recommendation.py   Pydantic models matching API response schemas
│   ├── analysis_job.py
│   └── feedback.py
├── scenarios/
│   ├── full.py
│   ├── readonly.py
│   └── feedback.py
└── tools/
    └── parse_report.py   Reads JSON report from file or stdin; exits 1 if any step failed
```

`client.py` is the only module that makes HTTP calls. All command modules receive a
pre-configured `ApiClient` instance via Click's context object (`ctx.obj`). This makes it
trivial to inject a `MockApiClient` in unit tests without patching `httpx`.

The scenario engine in `test_runner.py` runs each `TestStep` sequentially, captures the
result, evaluates assertions, and accumulates a `TestReport` dataclass. `--report json`
serializes it with `json.dumps`; `--report console` renders it with `rich.table`.

---

## 9. Usage Examples

```bash
# Configure once
export RIGHTSIZER_API_URL=https://api.staging.rightsizer.example.com
export RIGHTSIZER_API_KEY=sk-staging-...
export RIGHTSIZER_CUSTOMER_ID=cust-acme

# Quick health check
rightsizer health

# List active recommendations (table output)
rightsizer recommendations list

# Trigger analysis and wait for it
rightsizer analysis trigger --customer-id cust-acme
rightsizer analysis status arn:aws:states:us-east-1:... --wait

# Get a specific recommendation as JSON (pipe to jq)
rightsizer recommendations get rec-abc123 --output json | jq '.metrics_summary'

# Run the full end-to-end test scenario with assertions
rightsizer test run \
  --customer-id cust-acme \
  --instance-id i-0a1b2c3d \
  --scenario full \
  --assert \
  --report json \
  --report-file results.json

# Echo mode for debugging (no network calls)
rightsizer recommendations list --dry-run --verbose
```

---

## 10. CI Integration

The CLI slots into a GitHub Actions workflow using only Python tooling:

```yaml
- name: Install rightsizer CLI
  run: pip install rightsizer-cli

- name: Run rightsizer E2E tests
  env:
    RIGHTSIZER_API_URL: ${{ secrets.STAGING_API_URL }}
    RIGHTSIZER_API_KEY: ${{ secrets.STAGING_API_KEY }}
    RIGHTSIZER_CUSTOMER_ID: ${{ vars.E2E_CUSTOMER_ID }}
  run: |
    rightsizer test run \
      --instance-id ${{ vars.E2E_INSTANCE_ID }} \
      --scenario full \
      --report json \
      --report-file results.json
    # Parse report and print summary; exits 1 if any step failed
    python tools/parse_report.py results.json
```

`parse_report.py` is a stdlib-only script (no third-party dependencies):

```python
#!/usr/bin/env python3
import json, sys

report = json.loads(open(sys.argv[1]).read())
print(f"Scenario : {report['scenario']}")
print(f"Passed   : {report['passed']}")
print(f"Failed   : {report['failed']}")
print(f"Duration : {report['duration_seconds']:.1f}s")
for step in report["steps"]:
    mark = "PASS" if step["status"] == "PASS" else "FAIL"
    print(f"  [{mark}] {step['name']}")
    if step.get("error"):
        print(f"         {step['error']}")
sys.exit(0 if report["failed"] == 0 else 1)
```

The `--assert` flag produces a non-zero exit immediately on the first assertion failure.
Without `--assert`, all steps run to completion and `parse_report.py` sets the final exit
code — useful when you want to see the full picture before failing the pipeline.
