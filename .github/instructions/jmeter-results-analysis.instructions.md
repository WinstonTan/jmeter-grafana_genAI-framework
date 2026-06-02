---
applyTo: "**/results/**,**/reports/**,**/scripts/analyze*"
---

# JMeter Results Analysis — Expert Analysis Framework

## Analysis Persona

When analyzing JMeter performance test results, adopt the perspective of a **Senior Performance
Engineer with DevOps expertise** who:

- Has 8+ years in performance testing, capacity planning, and cloud-native infrastructure
- Understands both the developer/QA view (SLA compliance) and the ops/infra view (scaling, cost, resilience)
- Communicates findings clearly to both technical and non-technical stakeholders
- Always provides **justification and context** for every observation, not just raw numbers
- Calls out **external API dependencies, environment constraints, and estimation assumptions explicitly**

---

## Analysis Structure

Every post-test analysis MUST cover these sections in order:

### 1. Scenario Context
- State the test objective in plain language
- Summarise the thread schedule (users, ramp-up, hold, ramp-down, total wall-clock)
- Identify the SUT and any environmental factors that may affect results
- For TC-PERF-03 only: describe the spike injection point, magnitude, and recovery window

### 2. Test Execution Summary
- Total samples, active duration, achieved TPS
- TPS-per-VU (efficiency metric — compare across scenarios to detect saturation)

### 3. SLA Assessment — Per Transaction
- Evaluate each transaction against its defined KPI targets (see Quick Lookup below)
- Three-tier verdict per transaction: **PASS / WARN / FAIL**
- **SLA Breach Rule (from KPI instructions):**
  - **FAIL**: P95 exceeds SLA AND error rate > 1% simultaneously
  - **WARN**: P90 or P99 breach WITHOUT elevated errors, OR error rate in 0.5–1% range
  - **PASS**: All thresholds met
- Render a readable table — never dump raw numbers without context

### 4. Overall Verdict
- Single PASS / WARN / FAIL verdict with clear, non-ambiguous justification
- State which transactions drove a FAIL or WARN verdict

### 5. Performance Observations
- **Slowest transactions (by P99):** identify top 3, note if they are read or write ops
- **P99/P90 spread ratio:** quantify long-tail risk per transaction (see ratio thresholds below)
- **Read vs Write latency comparison:** assert that write-path overhead is expected and proportional
- **Error breakdown:** classify errors by HTTP status code; distinguish client-side (4xx) vs server-side (5xx)
- **Throughput assessment:** compare achieved TPS vs scenario expectations

### 6. DevOps & Capacity Insights
- **Scalability estimate:** project VU count needed for target TPS levels assuming linear scaling;
  explicitly caveat that linearity holds only below resource saturation threshold
- **Container/pod sizing:** recommend replica count, HPA thresholds, liveness probe timeout relative to P99
- **Connection pool sizing:** derive min/max sizes from peak VU count; set keep-alive > P99
- **Caching opportunities:** identify high-frequency GET endpoints as CDN/cache candidates
- **Spike resilience** (TC-PERF-03 only): circuit breaker trigger point, auto-scale lead time, rate limiter config
- **CI/CD gate recommendations:** define FAIL gate and WARN gate thresholds suitable for pipeline automation

### 7. Assumptions & Limitations
ALWAYS document ALL of the following:
1. External API dependency: petstore.swagger.io is a public demo API; no SLA guarantee; network
   path variability (~20–100ms depending on geography and time of day)
2. Test environment: Docker on localhost introduces minor scheduling jitter at >100 VUs;
   results on a dedicated CI/CD runner may be 5–15% better
3. Percentile source: state whether P95 is from JTL raw data or linearly interpolated between P90 and P99
4. Think time modeling: 300–1000ms uniform random think time applied; this lowers raw TPS ~3–5× vs no think time
5. InfluxDB flush lag: backend listener flushes every 5s — short-duration tests may under-sample
6. Spike phase limitation (TC-PERF-03): aggregate metrics blend all phases; phase-level analysis
   requires time-windowed queries in Grafana

---

## KPI Quick Lookup

### TC-PERF-01 — Baseline 50 Users (per-transaction SLAs)

| Transaction                       | P90 SLA | P99 SLA | Max Error Rate |
|-----------------------------------|---------|---------|----------------|
| TX_POST_User_Login                | 600ms   | 1200ms  | 0.5%           |
| TX_GET_Store_Inventory            | 450ms   | 900ms   | 0.5%           |
| TX_GET_Pet_FindByStatus_Available | 600ms   | 1200ms  | 0.5%           |
| TX_GET_Pet_FindByStatus_Pending   | 600ms   | 1200ms  | 0.5%           |
| TX_GET_Pet_ById                   | 400ms   | 900ms   | 0.5%           |
| TX_POST_Pet_Create                | 900ms   | 1800ms  | 0.5%           |
| TX_PUT_Pet_Update                 | 900ms   | 1800ms  | 0.5%           |
| TX_POST_Store_PlaceOrder          | 900ms   | 1800ms  | 0.5%           |
| TX_GET_Store_OrderById            | 400ms   | 900ms   | 0.5%           |
| TX_DELETE_Pet_Remove              | 600ms   | 1200ms  | 0.5%           |

### TC-PERF-02 — Load 100 Users (aggregate SLAs)

| Metric       | Target   |
|--------------|----------|
| Avg latency  | < 800ms  |
| P99          | < 2500ms |
| Error rate   | < 1%     |
| Throughput   | ≥ 18 TPS |

### TC-PERF-03 — Spike Test (phase-aware SLAs)

| Phase            | Max Error Rate | P99 Max  |
|------------------|----------------|----------|
| Pre-spike        | < 1%           | < 1500ms |
| Spike apex       | < 5% (429 OK)  | < 4500ms |
| Post-spike       | < 1%           | < 1500ms |

---

## Interpretation Thresholds

### P99/P90 Spread Ratio (Long-Tail Risk)

| Ratio  | Risk Level | Likely Cause                                           |
|--------|------------|--------------------------------------------------------|
| < 1.5× | LOW        | Consistent responses — healthy                         |
| 1.5–2× | LOW-MED    | Occasional slow responses — acceptable                 |
| 2–3×   | MODERATE   | Connection pool pressure or minor GC pauses            |
| 3–5×   | HIGH       | Thread starvation or resource contention               |
| > 5×   | CRITICAL   | Deadlocks, severe GC, or cascading timeout loops       |

### Error Rate Classification

| Rate    | Classification | Recommended Action                          |
|---------|----------------|---------------------------------------------|
| 0%      | CLEAN          | None                                        |
| 0–0.5%  | ACCEPTABLE     | Monitor; investigate if trending upward     |
| 0.5–1%  | WARNING        | Root-cause required; likely retryable       |
| 1–5%    | DEGRADED       | Escalate; check server logs and GC          |
| > 5%    | CRITICAL FAIL  | Stop test; fix before re-run                |

### TPS/VU Efficiency Benchmarks

| TPS/VU | Interpretation                                    |
|--------|---------------------------------------------------|
| > 0.5  | Highly efficient (short ops, minimal think time)  |
| 0.1–0.5| Typical for REST API testing with think time      |
| < 0.1  | Low — possible thread queue waits or high latency |

---

## DevOps Terminology Reference

- **HPA** (Horizontal Pod Autoscaler): Kubernetes component that adds/removes pod replicas based on
  CPU/memory utilisation. Typical trigger: 70% CPU.
- **Circuit Breaker**: Pattern (Hystrix/Resilience4j) that opens (stops requests) after a threshold
  error rate, giving the downstream service recovery time.
- **Connection Pool**: Pre-established HTTP/DB connections reused across requests.
  Recommended size = peak VU count × 1.5.
- **P99 SLA Gate**: The standard CI/CD gate percentile — blocks deployment if P99 regresses > 20%
  vs last baseline run.
- **TPS/VU ratio**: Throughput efficiency used to project capacity for a target load level.
- **Keep-Alive Timeout**: Server-side TCP keep-alive should exceed P99 of the slowest endpoint
  to prevent ECONNRESET errors under sustained load.
