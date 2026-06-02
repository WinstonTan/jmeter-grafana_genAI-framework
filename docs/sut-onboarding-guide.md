---
title: "JMeter Performance Testing — Plug-and-Play SUT Onboarding Guide"
subtitle: "How to connect a new System Under Test (SUT) to the automated performance test framework"
date: "May 2026"
author: "demo-jmeter-with-genAi"
---

# JMeter Performance Testing — Plug-and-Play SUT Onboarding Guide

## Introduction

This framework is a self-contained performance testing toolkit built on Apache JMeter 5.6.3,
InfluxDB, and Grafana running in Docker. Out of the box it targets the Swagger Petstore REST API,
but it is designed to be extended to **any REST API SUT** with minimal effort.

This guide explains:

- Why pure copy-paste of JMX files is not enough
- The architecture that enables plug-and-play
- Step-by-step instructions for onboarding a new SUT
- What the generator can and cannot auto-detect
- End-to-end new-user workflow

---

## The Core Problem: Three Hardcoded Coupling Points

The current project has three places where Petstore-specific knowledge is baked in.
Breaking all three gives you full plug-and-play.

| # | Location | What is hardcoded | Impact |
|---|----------|-------------------|--------|
| 1 | `scripts/analyze-results.py` | `SLA` dict for TC-PERF-01/02/03 | New SUT gets no SLA assessment |
| 2 | `scripts/docker-run-tests.sh` | `case` statement mapping scenario → JMX | Only 3 test plans can run |
| 3 | `test-plans/*.jmx` | Petstore endpoints, paths, request bodies | Entirely Petstore-specific |

---

## Target Architecture

```
demo-jmeter-with-genAi/
├── sut-configs/
│   ├── petstore.yml          ← existing SUT (converted from hardcoded values)
│   └── my-new-api.yml        ← new user drops this file, done
│
├── scripts/
│   ├── generate-jmx.py       ← NEW: OpenAPI spec → JMX + sut-config scaffold
│   ├── docker-run-tests.sh   ← MINOR UPDATE: reads any JMX, not just 3
│   └── analyze-results.py    ← MINOR UPDATE: reads SLAs from YAML, not hardcoded
│
└── test-plans/
    ├── TC-PERF-01_baseline_50users.jmx   (existing Petstore)
    └── <SUT_ID>_baseline_50users.jmx     (generated for new SUT)
```

---

## The SUT Contract File: `sut-configs/<sut_id>.yml`

Every SUT is described by a single YAML file. New users copy the template and edit it —
or let the generator scaffold it automatically from an OpenAPI spec.

```yaml
sut_id: petstore
base_url: https://petstore.swagger.io/v2
openapi_spec: https://petstore.swagger.io/v2/swagger.json
application_tag: petstore     # sent to InfluxDB as 'application' label

auth:
  type: none                  # none | bearer | basic | api_key
  # bearer example:
  # type: bearer
  # token_endpoint: /user/login
  # username: test
  # password: abc123
  #
  # api_key example:
  # type: api_key
  # header: X-API-Key
  # value: ${__P(api.key)}

scenarios:
  baseline: { users: 50,  ramp_up: 5,   hold: 180, ramp_down: 5   }
  load:     { users: 100, ramp_up: 10,  hold: 180, ramp_down: 100 }
  spike:    { users: 100, ramp_up: 10,  hold: 180, ramp_down: 100,
              spike_users: 80, spike_at_s: 90, spike_hold_s: 30 }

sla:
  global_error_pct: 1.0
  warn_error_pct: 0.5
  transactions:
    TX_POST_User_Login:      { p90: 600,  p99: 1200 }
    TX_GET_Store_Inventory:  { p90: 450,  p99: 900  }
    TX_GET_Pet_FindByStatus: { p90: 600,  p99: 1200 }
    TX_GET_Pet_ById:         { p90: 400,  p99: 900  }
    TX_POST_Pet_Create:      { p90: 900,  p99: 1800 }
    TX_PUT_Pet_Update:       { p90: 900,  p99: 1800 }
    TX_POST_Store_PlaceOrder:{ p90: 900,  p99: 1800 }
    TX_GET_Store_OrderById:  { p90: 400,  p99: 900  }
    TX_DELETE_Pet_Remove:    { p90: 600,  p99: 1200 }

test_data:
  pets.csv:
    column: petId
    source: path_param
    path: /pet/{petId}
  orders.csv:
    column: orderId
    source: path_param
    path: /store/order/{orderId}
```

---

## The Auto-Discovery Engine: `scripts/generate-jmx.py`

This script is the main new component. It reads an OpenAPI 3.x or Swagger 2.x spec and
produces everything needed to run tests against a new SUT.

### What it does

```
User runs:
  python3 scripts/generate-jmx.py \
    --spec https://api.example.com/openapi.json \
    --sut my-api

Script workflow:
  1. Fetch + parse OpenAPI 3.x or Swagger 2.x spec (JSON or YAML)
  2. Extract:
       servers[0].url            → base URL
       paths                     → list of (METHOD, path, operationId, requestBody schema)
  3. Categorise endpoints:
       GET  (no body)            → read   → SLA defaults: P90 400ms, P99 900ms
       POST / PUT  (with body)   → write  → SLA defaults: P90 900ms, P99 1800ms
       DELETE                    → mutate → SLA defaults: P90 600ms, P99 1200ms
  4. Extract test data from spec:
       path parameters with enum/example values → CSV files under test-data/
       requestBody examples → JSON body templates
  5. Write output files:
       sut-configs/my-api.yml                        ← SLA scaffold
       test-plans/my-api_baseline_50users.jmx
       test-plans/my-api_load_100users.jmx
       test-plans/my-api_spike_100users.jmx
       test-data/my-api_ids.csv                      ← if path params found
```

### Generated JMX structure per endpoint

For each endpoint discovered in the spec, the generator emits a `TransactionController`
containing an `HTTPSamplerProxy`, optional `CSVDataSet`, request body, and response assertions:

```xml
<!-- Auto-generated from GET /pet/{petId} -->
<TransactionController testname="TX_GET_Pet_ById">
  <CSVDataSet filename="../test-data/pets.csv"
              variableNames="petId"/>
  <HTTPSamplerProxy>
    <stringProp name="HTTPSampler.path">/pet/${petId}</stringProp>
    <stringProp name="HTTPSampler.method">GET</stringProp>
  </HTTPSamplerProxy>
  <ResponseAssertion>
    <!-- assert HTTP 200 OK -->
  </ResponseAssertion>
  <JSONPathAssertion>
    <!-- assert response is valid JSON if spec declares application/json -->
  </JSONPathAssertion>
</TransactionController>
```

For POST/PUT, it uses `example` or `default` values from the OpenAPI `requestBody` schema
to populate a realistic JSON body. If no example exists, it generates a parameterised
placeholder using `${__P(body.template)}`.

---

## Updates to Existing Scripts

### `docker-run-tests.sh` — Remove the hardcoded `case` statement

**Before (hardcoded):**
```bash
case "${SCENARIO_ID}" in
  TC-PERF-01) JMX_FILE="test-plans/TC-PERF-01_baseline_50users.jmx" ;;
  TC-PERF-02) JMX_FILE="test-plans/TC-PERF-02_load_100users.jmx" ;;
  TC-PERF-03) JMX_FILE="test-plans/TC-PERF-03_spike_100users.jmx" ;;
  *) echo "ERROR: Unknown scenario"; exit 1 ;;
esac
```

**After (dynamic — works for any SUT):**
```bash
SUT_ID="${1:-TC-PERF-01}"
SCENARIO="${2:-baseline}"
JMX_FILE=$(ls test-plans/${SUT_ID}_${SCENARIO}*.jmx 2>/dev/null | head -1)
if [[ -z "$JMX_FILE" ]]; then
  echo "ERROR: No JMX found for ${SUT_ID}/${SCENARIO}. Run generate-jmx.py first."
  exit 1
fi
```

Usage becomes:
```bash
./scripts/docker-run-tests.sh bookstore baseline
./scripts/docker-run-tests.sh bookstore load
./scripts/docker-run-tests.sh bookstore spike
```

### `analyze-results.py` — Read SLAs from YAML instead of hardcoded dict

**Before (hardcoded):**
```python
SLA = {
    "TC-PERF-01": { "type": "per_transaction", ... },
    "TC-PERF-02": { "type": "aggregate", ... },
    ...
}
```

**After (config-driven):**
```python
import yaml
sut_config = yaml.safe_load(open(f"sut-configs/{sut_id}.yml"))
sla = sut_config["sla"]
```

---

## End-to-End New User Workflow

```bash
# Step 1: Generate test plans and SUT config from OpenAPI spec
python3 scripts/generate-jmx.py \
  --spec https://bookstore.example.com/api/v1/openapi.json \
  --sut bookstore

# Output:
#   ✓ sut-configs/bookstore.yml
#   ✓ test-plans/bookstore_baseline_50users.jmx
#   ✓ test-plans/bookstore_load_100users.jmx
#   ✓ test-plans/bookstore_spike_100users.jmx
#   ✓ test-data/bookstore_ids.csv
#
#   Next: review sut-configs/bookstore.yml and adjust SLA thresholds

# Step 2: Review and adjust SLAs
#   Open sut-configs/bookstore.yml and tune P90/P99 thresholds for your
#   environment. Add auth configuration if the API requires it.

# Step 3: Run baseline first to establish normal performance
./scripts/docker-run-tests.sh bookstore baseline

# Step 4: Run load and spike scenarios
./scripts/docker-run-tests.sh bookstore load
./scripts/docker-run-tests.sh bookstore spike

# Step 5: Open Grafana for live results
open http://localhost:3000   # admin / admin
# Open the URL from: cat results/bookstore/grafana-url_*.txt | tail -1

# Step 6: Read the expert analysis report
cat $(ls -t results/bookstore/analysis_*.txt | head -1)
```

---

## What the Generator Can and Cannot Auto-Detect

| Input from OpenAPI Spec | Auto-Generated? | Notes |
|------------------------|----------------|-------|
| All endpoints + HTTP methods | ✅ Yes | Every `paths` entry |
| Base URL | ✅ Yes | `servers[0].url` (OAS3) or `host` + `basePath` (Swagger 2) |
| Path parameter names (`{petId}`) | ✅ Yes | Creates CSV DataSet placeholder |
| Request body structure (POST/PUT) | ✅ If spec has `example` values | Falls back to `${placeholder}` |
| Auth scheme (bearer/apikey/basic) | ✅ Detected, scaffold generated | Actual credentials must be supplied |
| Realistic test data values | ⚠ Partial | Only when spec has `enum` or `example` fields |
| Correct SLA thresholds | ⚠ Auto-defaults | Categorised by endpoint type; **user must tune** |
| Business flow ordering (login before operate) | ❌ No | User reorders Transaction Controllers in JMX or YAML |
| Dependent operations (create → get ID → use ID) | ❌ No | Requires `depends_on` config or manual regex extractors |

### Handling the Gaps

**Business flow ordering** — Add a `flow:` section to the SUT YAML listing Transaction
Controller names in execution order. The generator will honour this ordering when building
the JMX Thread Group.

**Dependent operations** — For create-then-use patterns (e.g., POST `/pet` → capture `id`
→ GET `/pet/{id}`), add a `regex_extractors:` block under the source transaction in the
YAML. The generator will emit a `RegexExtractor` post-processor in the JMX:

```yaml
# In sut-configs/bookstore.yml
transactions:
  TX_POST_Book_Create:
    regex_extractors:
      - variable: bookId
        expression: '"id"\s*:\s*(\d+)'
        match_no: 1
  TX_GET_Book_ById:
    path_override: /books/${bookId}
```

---

## SLA Default Reference

When the generator cannot determine SLA thresholds from the spec, it applies these
category-based defaults. Review and override in `sut-configs/<sut_id>.yml`.

| Endpoint Category | Method | P90 Default | P99 Default |
|-------------------|--------|-------------|-------------|
| Read (simple lookup) | GET | 400ms | 900ms |
| Read (collection / search) | GET | 600ms | 1200ms |
| Write (create) | POST | 900ms | 1800ms |
| Write (update) | PUT / PATCH | 900ms | 1800ms |
| Delete | DELETE | 600ms | 1200ms |
| Auth | POST `/login`, `/token` | 600ms | 1200ms |

Global error rate thresholds (all scenarios unless overridden):

| Level | Threshold | Verdict |
|-------|-----------|---------|
| PASS  | < 0.5% | All green |
| WARN  | 0.5% – 1.0% | Warning band |
| FAIL  | > 1.0% | Breach (only if latency also breached) |
| Spike apex | up to 5% | Acceptable during TC-PERF-03 spike phase |

> **SLA Breach Rule:** FAIL requires **both** latency breach AND error rate above threshold
> simultaneously. A latency breach with 0% errors is always classified as WARN, not FAIL.

---

## Auth Configuration Reference

| Auth Type | YAML block | What gets generated in JMX |
|-----------|-----------|---------------------------|
| None | `type: none` | No auth headers |
| Bearer token | `type: bearer` + `token_endpoint` | HTTP Sampler for login + Regex Extractor → `Authorization: Bearer ${token}` header |
| API Key header | `type: api_key` + `header` + `value` | HTTP Header Manager with the key |
| Basic Auth | `type: basic` + `username` + `password` | HTTP Authorization Manager |

Sensitive values should be passed as JMeter properties at runtime rather than stored in YAML:

```bash
./scripts/docker-run-tests.sh myapi baseline \
  -Japi.key=secret123 \
  -Japi.username=loadtest \
  -Japi.password=pass
```

---

## Troubleshooting New SUTs

| Symptom | Likely Cause | Fix |
|---------|-------------|-----|
| All requests return 401/403 | Auth not configured | Add `auth:` block to SUT YAML and re-generate |
| Path param variables unresolved (`${petId}` literal) | CSV DataSet file missing or empty | Check `test-data/<sut>_ids.csv` exists and has data |
| Analysis shows "transaction not found in SLA" | Transaction name mismatch | Align `sla.transactions` keys in YAML with `testname` in JMX |
| 0 samples in results | JMX generated but not runnable | Check `test-plans/<sut>_baseline*.jmx` exists; check JMeter log |
| Business flow fails mid-run (dependent IDs) | create-then-use ordering wrong | Add `regex_extractors:` and `path_override:` to SUT YAML |
| SLA thresholds too tight / too loose | Generator defaults not suited to SUT | Tune `sla.transactions` in `sut-configs/<sut_id>.yml` |

---

## Quick-Reference Card

```
# Onboard a new SUT
python3 scripts/generate-jmx.py --spec <URL or file> --sut <id>

# Edit SLA thresholds + auth
nano sut-configs/<id>.yml

# Run tests
./scripts/docker-run-tests.sh <id> baseline
./scripts/docker-run-tests.sh <id> load
./scripts/docker-run-tests.sh <id> spike

# View live dashboard
open http://localhost:3000   (admin / admin)

# Get exact-window dashboard URL after run
cat results/<id>/grafana-url_*.txt | tail -1

# Re-run expert analysis on existing results
python3 scripts/analyze-results.py <id> \
  results/<id>/metrics-summary_<TS>.csv \
  results/<id>/results_<TS>.jtl

# Stop all infrastructure
docker compose down
```
