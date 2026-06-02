---
applyTo: "**/*.jmx,**/jmeter/**,**/performance/**,**/load-test/**"
---

# JMeter Performance Test Plan — Project Overview & Context

## Purpose
Generate Apache JMeter test plans (`.jmx`) for **demo performance testing** of the publicly available
Swagger Petstore REST API. All test plans serve as educational demonstrations of JMeter capabilities
combined with generative-AI-assisted test design.

---

## Target System Under Test (SUT)

| Property         | Value                                         |
|------------------|-----------------------------------------------|
| **Base URL**     | `https://petstore.swagger.io`                 |
| **API Spec**     | https://petstore.swagger.io/v2/swagger.json   |
| **Protocol**     | HTTPS / REST                                  |
| **Auth**         | API Key via header `api_key` (optional scope) |
| **Content-Type** | `application/json`                            |
| **Format**       | OpenAPI 2.0 (Swagger)                         |

### Key Endpoints in Scope

| Method | Path                        | Description                  | SLA Target (P95) |
|--------|-----------------------------|------------------------------|-----------------|
| GET    | `/v2/pet/findByStatus`      | Find pets by status          | ≤ 800 ms         |
| GET    | `/v2/pet/{petId}`           | Find pet by ID               | ≤ 600 ms         |
| POST   | `/v2/pet`                   | Add new pet                  | ≤ 1200 ms        |
| PUT    | `/v2/pet`                   | Update existing pet          | ≤ 1200 ms        |
| DELETE | `/v2/pet/{petId}`           | Delete a pet                 | ≤ 800 ms         |
| GET    | `/v2/store/inventory`       | Returns pet inventories      | ≤ 600 ms         |
| POST   | `/v2/store/order`           | Place an order               | ≤ 1200 ms        |
| GET    | `/v2/store/order/{orderId}` | Find purchase order by ID    | ≤ 600 ms         |
| POST   | `/v2/user/login`            | Logs user into the system    | ≤ 800 ms         |

---

## Traffic Mix (Weighted Distribution)

Design request sampling to reflect realistic read-heavy API usage:

| Endpoint Group       | Weight |
|----------------------|--------|
| GET (read) endpoints | 65 %   |
| POST (create) ops    | 20 %   |
| PUT (update) ops     | 10 %   |
| DELETE ops           | 5 %    |

---

## Test Scenarios Summary

| Scenario ID | Name                     | Concurrency | Ramp-Up | Duration | Ramp-Down | Special Condition      |
|-------------|--------------------------|-------------|---------|----------|-----------|------------------------|
| TC-PERF-01  | Baseline — Low Load      | 50 users    | 5 sec   | 180 sec  | 5 sec     | None                   |
| TC-PERF-02  | Load — Moderate Traffic  | 100 users   | 10 sec  | 180 sec  | 100 sec   | None                   |
| TC-PERF-03  | Spike — Mid-traffic Surge| 100 users   | 10 sec  | 180 sec  | 100 sec   | +80% spike at t=90 sec |

---

## JMeter Version & Required Plugins

- **JMeter**: 5.6.x or higher
- **Required Plugins** (via JMeter Plugins Manager):
  - `jpgc-graphs-basic` — Basic Graphs
  - `jpgc-tst` — Throughput Shaping Timer (for spike scenario)
  - `jpgc-casutg` — Custom Thread Groups (Concurrency Thread Group / Ultimate Thread Group)
  - `jpgc-perfmon` — Server Performance Monitoring (optional)
  - `jpgc-synthesis` — Synthesis Report
- **JMeter Properties**: Set via `user.properties` or CLI `-J` flags

---

## Project File Layout

```
demo-jmeter-with-genAi/
├── .github/
│   └── instructions/               ← AI prompt/instruction files (this directory)
├── test-plans/
│   ├── TC-PERF-01_baseline_50users.jmx
│   ├── TC-PERF-02_load_100users.jmx
│   └── TC-PERF-03_spike_100users.jmx
├── test-data/
│   ├── pets.csv                    ← Pet IDs for parameterisation
│   └── orders.csv                  ← Order payloads
├── results/
│   ├── TC-PERF-01/
│   ├── TC-PERF-02/
│   └── TC-PERF-03/
├── reports/
│   ├── TC-PERF-01/                 ← JMeter HTML dashboard
│   ├── TC-PERF-02/
│   └── TC-PERF-03/
└── scripts/
    └── run-tests.sh                ← CLI runner script
```

---

## Global JMeter Design Standards

When generating any `.jmx` test plan, always apply the following:

1. **HTTP Request Defaults** — Set `Server Name`, `Port`, `Protocol` at plan level via
   `HTTP Request Defaults` config element. Never hardcode host in individual samplers.

2. **HTTP Header Manager** — Attach at Thread Group level:
   ```
   Content-Type: application/json
   Accept: application/json
   ```

3. **Cookie Manager** — Add `HTTP Cookie Manager` per Thread Group.

4. **Cache Manager** — Add `HTTP Cache Manager` to simulate browser-like caching.

5. **Think Time** — Use `Uniform Random Timer` between HTTP samplers:
   - Constant delay: `500` ms
   - Random delay: `1000` ms
   - *(simulates realistic user pacing)*

6. **Assertions** — Apply per sampler:
   - `Response Assertion`: Response code in `[200, 201, 204]`
   - `Duration Assertion`: Define per SLA target in endpoint table above
   - `JSON Assertion` on critical responses to validate payload structure

7. **Listeners** — Include in every test plan:
   - `View Results Tree` (disabled in non-GUI run; enable only for debug)
   - `Summary Report`
   - `Aggregate Report`
   - `Response Times Over Time` (jpgc plugin)
   - `Active Threads Over Time` (jpgc plugin)
   - `Transactions per Second` (jpgc plugin)
   - `jp@gc - Synthesis Report`
   - Write results to: `results/${SCENARIO_ID}/results.jtl`

8. **JTL Output** — Configure `jmeter.save.saveservice.*` to include: timestamp, elapsed,
   label, responseCode, responseMessage, threadName, success, bytes, sentBytes, latency,
   connect, hostname, idleTime.

9. **CSV Data Set Config** — Parameterise `petId` (1–10) and `orderId` (1–10) via CSV files.
   Set `Sharing Mode = All Threads`, `Recycle on EOF = true`.

10. **Test Plan Variables** — Define at plan level:
    ```
    BASE_URL       = petstore.swagger.io
    PROTOCOL       = https
    PORT           = 443
    RESULTS_DIR    = results/${__P(scenario.id,TC-PERF-01)}
    ```

---

## Acceptance Criteria (Global)

| Metric              | Threshold       |
|---------------------|-----------------|
| Error Rate          | < 1 %           |
| Avg Response Time   | < 1000 ms       |
| P90 Response Time   | < 1500 ms       |
| P95 Response Time   | ≤ per SLA table |
| P99 Response Time   | < 3000 ms       |
| Throughput          | Report actual TPS|
| Max Active Threads  | Match configured concurrency |

---

## AI Generation Instructions

When asked to generate or modify JMeter test plans for this project:

- Always produce valid, complete `.jmx` XML — never truncate or use placeholders like `<!-- ... -->`.
- Follow the file naming convention: `TC-PERF-{NN}_{description}_{users}users.jmx`.
- Embed all config elements, listeners, and assertions as per standards above.
- Use `ThreadGroup` for simple scenarios; use `ConcurrencyThreadGroup` (jpgc plugin) for
  scenarios requiring precise ramp shapes.
- Spike scenarios **must** use `Ultimate Thread Group` or `Throughput Shaping Timer` to
  model the mid-test surge accurately.
- Validate generated XML with JMeter schema before finalising.
- Annotate each Thread Group with a `TestPlan` comment explaining its role.
