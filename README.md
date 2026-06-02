# JMeter Performance Testing — with GenAI-Assisted Analysis

Automated performance test suite for the [Swagger Petstore REST API](https://petstore.swagger.io),
running Apache JMeter 5.6.3 inside Docker with live Grafana dashboards and an expert
post-run analysis report generated automatically after every test.

---

## Table of Contents

- [Quick Start](#quick-start)
- [Architecture Overview](#architecture-overview)
- [What You Need](#what-you-need)
- [First-Time Setup](#first-time-setup)
- [End User Journey](#end-user-journey)
- [Onboard a New API (Preview)](#onboard-a-new-api-preview)
- [Running Tests](#running-tests)
- [Understanding Test Output](#understanding-test-output)
- [Post-Run Analysis](#post-run-analysis)
- [Live Grafana Dashboard](#live-grafana-dashboard)
- [Standalone Utilities](#standalone-utilities)
- [Test Scenarios Reference](#test-scenarios-reference)
- [Project Structure](#project-structure)
- [Troubleshooting](#troubleshooting)

---

## Quick Start

If you want to try the built-in Petstore demo immediately:

```bash
git clone <repo-url>
cd demo-jmeter-with-genAi
./scripts/setup.sh
./scripts/docker-run-tests.sh TC-PERF-01
```

If you want to onboard your own API after setup:

```bash
./scripts/setup.sh
./scripts/sut-onboard.sh --help
./scripts/sut-onboard.sh
```

After the first run:

- Grafana: `http://localhost:3000`
- Latest analysis report: `results/<SCENARIO_ID>/analysis_<TIMESTAMP>.txt`
- Latest dashboard URL: `results/<SCENARIO_ID>/grafana-url_<TIMESTAMP>.txt`

---

## Architecture Overview

```
┌────────────────────────────────────────────────────────────┐
│                      docker-compose                        │
│                                                            │
│  ┌──────────┐    metrics    ┌──────────┐   dashboard       │
│  │  JMeter  │ ────────────► │ InfluxDB │ ◄──────── Grafana │
│  │ (Docker) │               │  :8086   │           :3000   │
│  └──────────┘               └──────────┘                   │
│       │                                                     │
│       │ results.jtl                                        │
│       ▼                                                     │
│  results/<SCENARIO>/                                        │
│    ├── results_<TS>.jtl       raw samples                  │
│    ├── metrics-summary_<TS>.csv  InfluxDB export           │
│    ├── grafana-url_<TS>.txt   exact-window dashboard link  │
│    └── analysis_<TS>.txt     expert analysis report        │
└────────────────────────────────────────────────────────────┘
```

**Stack:**

| Component | Version | Purpose |
|-----------|---------|---------|
| Apache JMeter | 5.6.3 | Load generator |
| jpgc plugins | casutg-2.10, graphs-basic-2.0, synthesis-2.2 | UltimateThreadGroup, charts, synthesis report |
| InfluxDB | 1.8 | Time-series metrics storage |
| Grafana | 10.4.2 | Live test dashboard |
| eclipse-temurin | 21-jre (Debian) | JMeter container base image |

---

## What You Need

| Requirement | Notes |
|-------------|-------|
| Docker Desktop ≥ 4.x | Docker Compose v2 (`docker compose`) must work |
| macOS / Linux | Tested on macOS arm64 (Apple Silicon) |
| JMeter 5.6.x (local) | Required for first-time setup only (copy to Docker build context) |
| Python 3 | Pre-installed on macOS; used by analysis script |

> **Corporate network users:** The Docker image is built by copying a local JMeter installation
> rather than downloading from the internet, avoiding firewall/TLS issues during `docker build`.

---

## First-Time Setup

### Recommended: smart automated setup

Run:

```bash
./scripts/setup.sh
```

What it does for you:

1. Checks Docker and Docker Compose v2.
2. Detects a local JMeter installation.
3. Copies JMeter into the Docker build context.
4. Builds the JMeter Docker image used by this project.
5. Smoke-checks InfluxDB and Grafana unless you skip that step.

Helpful options:

```bash
./scripts/setup.sh --help
./scripts/setup.sh --skip-smoke
./scripts/setup.sh --force-copy --force-build
```

If the automated path cannot detect your local JMeter installation, use the manual fallback below.

### 1. Copy local JMeter into the Docker build context

The Docker image is built from your local Homebrew JMeter installation (no outbound network
needed during build).

```bash
# Homebrew default path on Apple Silicon
cp -r /opt/homebrew/opt/jmeter/libexec docker/jmeter/jmeter/
```

> If JMeter is installed elsewhere, replace the source path accordingly.
> The destination **must** be `docker/jmeter/jmeter/`.

### 2. Build the JMeter Docker image

```bash
docker compose build jmeter
```

Expected output: `✔ Image demo-jmeter-with-genai-jmeter Built`

This only needs to be done once (or after updating JMeter/plugins).

### 3. Verify the stack starts cleanly

```bash
docker compose up -d influxdb grafana
```

Check health:

```bash
docker ps
# influxdb should show "(healthy)"
```

---

## End User Journey

There are two common ways to use this project.

### Path A: try the built-in demo

1. Clone the repo.
2. Run `./scripts/setup.sh` once.
3. Start the baseline demo with `./scripts/docker-run-tests.sh TC-PERF-01`.
4. Open Grafana and review the generated analysis report.

### Path B: onboard your own API

1. Clone the repo.
2. Run `./scripts/setup.sh` once.
3. Review the pre-wizard checklist.
4. Run `./scripts/sut-onboard.sh`.
5. Fill in the requested API details.
6. Review the generated config files if needed.
7. Regenerate after edits.
8. Run the appropriate test flow when generation support is complete.

What you need to provide:

- a short SUT ID
- a display name
- the API base URL
- an OpenAPI URL or local spec file path
- the auth type

What the system handles:

- local setup validation
- Docker image preparation
- layered config scaffolding
- generated runtime contract creation
- infrastructure startup for test execution
- metrics export and analysis for the built-in demo flow

---

## Onboard a New API (Preview)

The transformation-first onboarding flow is now scaffolded with a 3-layer model:

1. `sut-configs/<sut_id>.base.yml` (human-edited, minimal required fields)
2. `sut-configs/<sut_id>.scenarios.yml` (optional scenario overrides)
3. `sut-configs/<sut_id>.generated.yml` (machine-generated runtime contract)

### Migrate from existing monolithic config

```bash
./scripts/sut-config-gen.rb migrate --sut-id petstore
./scripts/sut-config-gen.rb build --sut-id petstore
```

This creates:

- `sut-configs/petstore.base.yml`
- `sut-configs/petstore.scenarios.yml`
- `sut-configs/petstore.generated.yml`

### Before You Run the Wizard

Prepare these required inputs before you start:

1. `SUT ID`
  Example: `orders-api`
2. `Display name`
  Example: `Orders API`
3. `Base URL`
  Example: `https://api.acme.com`
4. `OpenAPI URL` or local spec file path
  Example: `./specs/orders-openapi.yaml`
5. `Auth type`
  One of: `none`, `basic`, `bearer`, `api_key`

Optional but useful:

- which tags or endpoints should be included
- which endpoints should be excluded
- any important business flows you care about most
- whether the default baseline/load/spike settings are acceptable

### Wizard onboarding for a new SUT

```bash
./scripts/sut-onboard.sh --help
./scripts/sut-onboard.sh
```

The wizard prompts for minimal fields and writes a starter base file (and optional
scenario overrides), then generates the runtime contract.

Example interaction:

```text
SUT id (example: petstore): orders-api
Display name: Orders API
Base URL (example: https://api.example.com): https://api.acme.com
OpenAPI URL or local spec path: ./specs/orders-openapi.yaml
Auth type (none/basic/bearer/api_key) [none]: bearer
Create starter scenario overrides file? (y/N): y
```

Files created:

- `sut-configs/<sut_id>.base.yml`
- `sut-configs/<sut_id>.scenarios.yml` (optional)
- `sut-configs/<sut_id>.generated.yml`

Edit only:

- `sut-configs/<sut_id>.base.yml`
- `sut-configs/<sut_id>.scenarios.yml` if you need scenario-specific changes

Do not edit:

- `sut-configs/<sut_id>.generated.yml`

### Regenerate after edits

```bash
./scripts/sut-config-gen.rb build --sut-id <your_sut_id>
```

Note: merge precedence is currently:

`openapi_inference -> base_file -> scenario_overrides_file -> project_defaults -> derived_fields`

The `openapi_inference` step is declared in metadata but not implemented yet in this version.

Current status:

- The wizard already scaffolds layered config files.
- Full automatic transformation into runnable JMX plans is the next implementation step.

---

## Running Tests

All tests are run via a single script. It handles infrastructure startup, test execution,
metrics export, dashboard URL generation, and expert analysis automatically.

```bash
./scripts/docker-run-tests.sh <SCENARIO_ID>
```

| Scenario | Command | Users | Duration |
|----------|---------|-------|----------|
| Baseline | `./scripts/docker-run-tests.sh TC-PERF-01` | 50 | ~190s |
| Load | `./scripts/docker-run-tests.sh TC-PERF-02` | 100 | ~290s |
| Spike | `./scripts/docker-run-tests.sh TC-PERF-03` | 100 + 80 surge | ~330s |

**What the script does:**

1. Starts InfluxDB + Grafana (skips if already running)
2. Waits for both services to be healthy
3. Runs JMeter in Docker, streaming live summary lines to the terminal
4. Exports metrics from InfluxDB to a CSV file
5. Generates an absolute-time Grafana dashboard URL
6. Runs the expert performance analysis and prints the full report

**Example output:**

```
═══════════════════════════════════════════════════════════
  Starting InfluxDB + Grafana...
═══════════════════════════════════════════════════════════
  ✓ InfluxDB is ready (database: jmeter)
  ✓ Grafana is ready

  Running TC-PERF-01 via Docker...
  ...
  summary = 11482 in 00:03:10 = 60.5/s Avg: 548 ...

  ✓ Dashboard URL: http://localhost:3000/d/jmeter-live?from=...&to=...
  ✓ Metrics summary: results/TC-PERF-01/metrics-summary_20260428_140829.csv

═══════════════════════════════════════════════════════════
  EXPERT PERFORMANCE ANALYSIS
═══════════════════════════════════════════════════════════
  ...full analysis report...

  Analysis saved → results/TC-PERF-01/analysis_20260428_141149.txt
```

---

## Understanding Test Output

Every test run produces the following files in `results/<SCENARIO_ID>/`:

| File | Description |
|------|-------------|
| `results_<TS>.jtl` | Raw JMeter sample data (CSV). Every HTTP request including sub-samplers. |
| `jmeter_<TS>.log` | JMeter engine log. Check here first for errors or plugin warnings. |
| `metrics-summary_<TS>.csv` | Per-transaction aggregates exported from InfluxDB (avg, P90, P99, samples, errors). |
| `grafana-url_<TS>.txt` | Grafana URL pre-set to the exact test time window. Open in browser to see the dashboard. |
| `analysis_<TS>.txt` | Full expert analysis report (same content printed to terminal). |
| `active-threads.jtl` | Active thread count over time (jpgc listener). |
| `response-times.jtl` | Response times over time (jpgc listener). |
| `synthesis.csv` | jpgc Synthesis Report — per-transaction summary including percentiles. |

> **Tip:** To retrieve the latest dashboard URL or analysis for a scenario:
> ```bash
> cat results/TC-PERF-01/grafana-url_*.txt | tail -1
> cat $(ls -t results/TC-PERF-01/analysis_*.txt | head -1)
> ```

---

## Post-Run Analysis

The expert analysis report is generated automatically at the end of every run. It covers:

- **Scenario context** — objective, thread schedule, spike design rationale
- **Execution summary** — total samples, TPS, TPS/VU efficiency metric
- **SLA assessment table** — per-transaction PASS / WARN / FAIL verdicts with justifications
- **Overall verdict** — single result applying the SLA Breach Rule:
  - `✗ FAIL` — latency breach AND error rate > threshold simultaneously
  - `⚠ WARN` — latency breach without elevated errors, or error rate in warning band
  - `✓ PASS` — all thresholds met
- **Performance observations** — slowest transactions, P99/P90 long-tail risk, read vs write comparison, error breakdown
- **DevOps & capacity insights** — scalability projection, Kubernetes/HPA sizing, connection pool recommendations, CDN cache candidates, CI/CD gate thresholds
- **Assumptions & limitations** — explicit documentation of external API variability, Docker environment effects, percentile accuracy, think time modeling

To re-run analysis against existing results without re-running the test:

```bash
python3 scripts/analyze-results.py \
  TC-PERF-01 \
  results/TC-PERF-01/metrics-summary_<TIMESTAMP>.csv \
  results/TC-PERF-01/results_<TIMESTAMP>.jtl
```

Or use the snapshot script which also re-runs analysis:

```bash
./scripts/grafana-snapshot.sh TC-PERF-01
```

---

## Live Grafana Dashboard

Open **http://localhost:3000** — login `admin` / `admin`

Navigate to **Dashboards → JMeter Live Test Dashboard**.

The dashboard auto-refreshes every 5 seconds and shows:

| Panel | What to watch |
|-------|--------------|
| Active Threads | Virtual user ramp shape — verify it matches the test design |
| Throughput (TPS) | Requests/s over time — should be stable in steady state |
| Avg / P90 / P99 Response Times | Latency trends — rising P99 signals saturation |
| Error Rate % | Should stay below 1% (5% allowed during TC-PERF-03 spike) |
| Response Times Over Time | Per-transaction latency bands |
| Errors Over Time | Error spikes correlated with thread count |

After the test completes, open the `grafana-url_<TS>.txt` URL to see the exact test window
rather than the live "last 5 minutes" view.

---

## Standalone Utilities

### grafana-snapshot.sh

Generate a dashboard URL and metrics summary for any completed test run:

```bash
./scripts/grafana-snapshot.sh <SCENARIO_ID>
```

Duration window is auto-detected from the JMX test plan. Override it:

```bash
./scripts/grafana-snapshot.sh TC-PERF-03 15   # 15-minute lookback
```

### analyze-results.py

Run the expert analysis standalone:

```bash
python3 scripts/analyze-results.py <SCENARIO_ID> <METRICS_CSV> [JTL_FILE]
```

Exit codes: `0` = PASS/WARN, `2` = FAIL (suitable for CI/CD pipeline gating).

---

## Test Scenarios Reference

### TC-PERF-01 — Baseline (50 users)

```
Users: 50 │ Ramp-up: 5s │ Hold: 180s │ Ramp-down: 5s │ Total: ~190s
```

Establishes the performance baseline. All SLAs must pass cleanly. A breach here indicates
a fundamental problem before load is applied.

**KPI targets (P90 / P99 per transaction):**

| Transaction | P90 SLA | P99 SLA |
|-------------|---------|---------|
| POST /v2/user/login | 600ms | 1200ms |
| GET /v2/store/inventory | 450ms | 900ms |
| GET /v2/pet/findByStatus | 600ms | 1200ms |
| GET /v2/pet/{petId} | 400ms | 900ms |
| POST /v2/pet | 900ms | 1800ms |
| PUT /v2/pet | 900ms | 1800ms |
| POST /v2/store/order | 900ms | 1800ms |
| GET /v2/store/order/{orderId} | 400ms | 900ms |
| DELETE /v2/pet/{petId} | 600ms | 1200ms |

---

### TC-PERF-02 — Load (100 users)

```
Users: 100 │ Ramp-up: 10s │ Hold: 180s │ Ramp-down: 100s │ Total: ~290s
```

2× baseline concurrency. The 100s slow ramp-down models end-of-business-day traffic drain.

**Aggregate KPI targets:**

| Metric | Target |
|--------|--------|
| Avg response time | < 800ms |
| P99 response time | < 2500ms |
| Error rate | < 1% |
| Throughput | ≥ 18 TPS |

---

### TC-PERF-03 — Spike (+80% surge at t=90s)

```
Base: 100 users │ Spike: +80 users (180 total) at t=90s │ Spike hold: 30s │ Total: ~330s
```

Simulates a flash-sale or viral traffic event. The spike is injected at the midpoint of
steady state and held for 30 seconds before ramping back down.

**Phase-aware KPI targets:**

| Phase | Error Rate | P99 Max |
|-------|-----------|---------|
| Pre-spike (0–90s) | < 1% | < 1500ms |
| Spike apex (95–125s) | < 5% (429s OK) | < 4500ms |
| Post-spike (130s+) | < 1% | < 1500ms |

---

## Project Structure

```
demo-jmeter-with-genAi/
├── docker/
│   ├── jmeter/
│   │   ├── Dockerfile          # eclipse-temurin:21-jre + local JMeter COPY
│   │   └── jmeter/             # Local JMeter installation (git-ignored)
│   └── grafana/
│       ├── provisioning/
│       │   ├── datasources/    # Auto-provisions InfluxDB datasource
│       │   └── dashboards/     # Auto-loads dashboard JSON
│       └── dashboards/
│           └── jmeter-dashboard.json
├── test-plans/
│   ├── TC-PERF-01_baseline_50users.jmx
│   ├── TC-PERF-02_load_100users.jmx
│   └── TC-PERF-03_spike_100users.jmx
├── test-data/
│   ├── pets.csv                # Pet IDs for CSV DataSet
│   └── orders.csv              # Order IDs for CSV DataSet
├── results/
│   ├── TC-PERF-01/             # Auto-created per run
│   ├── TC-PERF-02/
│   └── TC-PERF-03/
├── scripts/
│   ├── docker-run-tests.sh     # Main test runner
│   ├── grafana-snapshot.sh     # Dashboard URL + metrics export
│   └── analyze-results.py     # Expert analysis engine
├── .github/instructions/       # AI coding assistant instructions
│   ├── jmeter-performance-test-overview.instructions.md
│   ├── jmeter-metrics-kpis-and-reporting.instructions.md
│   ├── jmeter-results-analysis.instructions.md
│   └── jmeter-scenario-TC-PERF-0{1,2,3}-*.instructions.md
└── docker-compose.yml
```

---

## Troubleshooting

### Docker image not found / build fails

```bash
# Ensure local JMeter is copied first
cp -r /opt/homebrew/opt/jmeter/libexec docker/jmeter/jmeter/
docker compose build --no-cache jmeter
```

### Test exits immediately with no samples

Check `results/<SCENARIO>/jmeter_<TS>.log` for errors. Common causes:

| Error | Fix |
|-------|-----|
| `NullPointerException` in `InfluxdbBackendListenerClient` | BackendListener is missing the `influxdbMetricsSender` parameter in the JMX |
| `orders.csv must exist and be readable` | CSV paths in JMX must be `../test-data/orders.csv` (relative to JMX location) |
| `ActiveThreadsOverTimeGui not found` | Replace with `ThreadsStateOverTimeGui` in the JMX |

### InfluxDB has no data after test

```bash
docker exec influxdb influx -database jmeter -execute "SHOW MEASUREMENTS"
```

If empty, the BackendListener failed to connect. Verify:
- InfluxDB container is healthy: `docker ps`
- Test was run with `-Jinfluxdb.host=influxdb` (not `localhost`)

### Grafana dashboard shows "No data"

1. Confirm the test sent data: see InfluxDB check above
2. Open the `grafana-url_<TS>.txt` URL — this targets the exact test time window
3. If using the live dashboard, check the time range selector in the top-right

### Analysis shows wrong verdict

The SLA Breach Rule requires **both** latency breach AND error rate > threshold to trigger FAIL.
A latency-only breach with 0% errors is classified as WARN. This matches the instructions in
`.github/instructions/jmeter-metrics-kpis-and-reporting.instructions.md`.

### Stop all infrastructure

```bash
docker compose down
```
