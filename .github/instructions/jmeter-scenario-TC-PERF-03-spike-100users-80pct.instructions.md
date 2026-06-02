---
applyTo: "**/TC-PERF-03*,**/spike*,**/surge*"
---

# TC-PERF-03 — Spike Test Scenario: 80% Mid-Traffic Surge on 100 Users

## Scenario Identity

| Property          | Value                                              |
|-------------------|----------------------------------------------------|
| **Scenario ID**   | TC-PERF-03                                         |
| **Scenario Name** | Petstore API — Spike Test Mid-Traffic 80% Surge    |
| **JMX File**      | `test-plans/TC-PERF-03_spike_100users.jmx`         |
| **Objective**     | Validate API resilience when an abrupt 80% user surge hits at t=90s mid-steady-state; measure recovery time, error rate, and response time degradation during and after the spike |

---

## Spike Design Rationale

- **Base concurrency**: 100 users (same as TC-PERF-02)
- **Spike magnitude**: +80% of base = **+80 additional users = 180 total**
- **Spike injection point**: t = 90 seconds (exact midpoint of the 180-second steady state)
- **Spike duration**: 30 seconds (a realistic flash-sale or viral traffic event window)
- **Recovery**: Spike users ramp down aggressively in 5 seconds back to 100 base users
- **Test continues**: Remaining 60 seconds of steady state run at 100 users to observe recovery

---

## Complete Thread Lifecycle

```
Users
180 |                           /\  ← spike apex (+80 users for 30s)
    |                          /  \
    |                         /    \ 5s
    |                        / 5s   \
100 |          _____________/        \__________(60s recovery)______
    |         /                                                      \
    |        /  ramp-up                                    ramp-down  \
    |       /   10s                                          100s      \
  0 |______/                                                            \__
    0     10         90      95     125  130                230        330s

Phase       | Duration | Users | Label
------------|----------|-------|-----------------------------
Ramp-Up     |  10 sec  | 0→100 | Normal ramp
Steady-1    |  80 sec  |  100  | Pre-spike baseline
Spike Ramp  |   5 sec  | 100→180| Spike injection
Spike Hold  |  30 sec  |  180  | Peak spike traffic
Spike Down  |   5 sec  | 180→100| Aggressive recovery ramp-down
Recovery    |  60 sec  |  100  | Post-spike observation
Ramp-Down   | 100 sec  |  100→0| Graceful shutdown
```

**Total wall-clock time:** ~330 seconds

---

## JMeter Implementation Strategy

### Strategy A — UltimateThreadGroup (Recommended)

Use a **single `UltimateThreadGroup`** with multiple rows to compose the full traffic shape:

| Row | Start Threads | Initial Delay | Startup Time | Hold Load For | Shutdown Time |
|-----|---------------|---------------|--------------|---------------|---------------|
| 1   | 100           | 0             | 10           | 170           | 100           |
| 2   | 80            | 90            | 5            | 30            | 5             |

- Row 1 models the base 100-user load: ramp-up 10s, hold the entire 180s steady + 60s recovery period, ramp-down 100s
- Row 2 models the spike: inject 80 extra users starting at t=90s, ramp in 5s, hold 30s, ramp out 5s

> **Note on Row 1 Hold:** Hold duration is 170s (= 80s pre-spike + 5s spike-ramp + 30s spike + 5s recovery-ramp + 60s post-spike recovery - 10s startup overlap). Adjust if timing shifts.

### Strategy B — Throughput Shaping Timer (alternate)

Use a single large ThreadGroup of 180 threads + `jp@gc - Throughput Shaping Timer` to shape
the request rate:

```
Schedule rows (Target Throughput in req/s):
  Row 1: From=0   , To=0   , Duration=10  (ramp-up no-ops)
  Row 2: From=20  , To=20  , Duration=80  (steady at 100 users ~ 20 TPS)
  Row 3: From=20  , To=36  , Duration=5   (spike ramp to 180 users ~ 36 TPS)
  Row 4: From=36  , To=36  , Duration=30  (spike hold)
  Row 5: From=36  , To=20  , Duration=5   (spike recovery)
  Row 6: From=20  , To=20  , Duration=60  (recovery window)
  Row 7: From=20  , To=0   , Duration=100 (ramp-down)
```

**Prefer Strategy A** for demos as it produces clearer "Active Threads Over Time" graphs that
visually demonstrate the spike shape.

---

## Thread Group XML Skeleton (UltimateThreadGroup — Strategy A)

```xml
<kg.apc.jmeter.threads.UltimateThreadGroup guiclass="kg.apc.jmeter.threads.UltimateThreadGroupGui"
    testclass="kg.apc.jmeter.threads.UltimateThreadGroup"
    testname="TG-03 Spike 100+80 Users"
    enabled="true">
  <collectionProp name="ultimatethreadgroupdata">
    <!-- Row 1: Base 100 users -->
    <collectionProp name="Row1">
      <stringProp name="ThreadsCount">100</stringProp>
      <stringProp name="InitialDelay">0</stringProp>
      <stringProp name="StartTime">10</stringProp>
      <stringProp name="HoldTime">170</stringProp>
      <stringProp name="StopTime">100</stringProp>
    </collectionProp>
    <!-- Row 2: Spike +80 users at t=90 -->
    <collectionProp name="Row2">
      <stringProp name="ThreadsCount">80</stringProp>
      <stringProp name="InitialDelay">90</stringProp>
      <stringProp name="StartTime">5</stringProp>
      <stringProp name="HoldTime">30</stringProp>
      <stringProp name="StopTime">5</stringProp>
    </collectionProp>
  </collectionProp>
</kg.apc.jmeter.threads.UltimateThreadGroup>
```

---

## Request Sampling Plan

Identical to TC-PERF-02 traffic mix. During the spike window (t=90–125s), all 180 threads
execute the same samplers — no special branching required; the extra threads inherently
increase load.

---

## Spike Observation Checkpoints

Define the following **Sub-Results Markers** in the test plan to enable post-analysis filtering
by phase in the `.jtl` results file:

| Phase Label              | Start (sec) | End (sec) |
|--------------------------|-------------|-----------|
| `[pre-spike]`            | 10          | 90        |
| `[spike-ramp-in]`        | 90          | 95        |
| `[spike-peak]`           | 95          | 125       |
| `[spike-ramp-out]`       | 125         | 130       |
| `[post-spike-recovery]`  | 130         | 190       |

Implement using `BeanShell Sampler` or `JSR223 Sampler` (Groovy) writing phase name to
a custom JTL field via `vars.put("phase", "[spike-peak]")` and logging with `prev.setSampleLabel`.

---

## Assertions

### Additional Spike-Phase Assertions

During spike (all 180 users), error rate tolerance widens slightly to account for server
backpressure responses (HTTP 429 / 503 are acceptable, not failures):

```
Response Assertion on spike-phase samplers:
  Pattern: 200|201|204|429|503
  Test Type: Contains
```

Add a **separate assertion group** for 429/503 responses during spike to capture rate-limit
and circuit-breaker activations distinctly in reports.

### Duration Assertion — Spike Phase (Relaxed SLA)

| Sampler                | Normal Max (ms) | Spike-Phase Max (ms) |
|------------------------|-----------------|----------------------|
| Get Pet by ID          | 600             | 3000                 |
| Find Pets by Status    | 800             | 3000                 |
| Add New Pet            | 1200            | 5000                 |
| Get Pet Inventory      | 600             | 3000                 |

---

## Spike-Specific KPIs

| Metric                       | Target / Observation                            |
|------------------------------|-------------------------------------------------|
| Max error rate during spike  | < 5% (429/503 acceptable, 500 not acceptable)   |
| P95 at spike apex            | < 3× normal P95                                 |
| Recovery time after spike    | ≤ 30 seconds to return to pre-spike P95 levels  |
| Connection timeout rate      | 0% (server must not drop connections)           |
| Throughput at spike apex     | ~30–36 TPS (proportional to 180 users)          |

---

## Post-Spike Recovery Analysis

After running TC-PERF-03, produce the following analysis:

1. **Graph**: Overlay "Active Threads Over Time" with "Response Times Over Time" — the spike
   shape on the thread line should correlate with a bulge in response times.
2. **Table**: P95 per phase label (`[pre-spike]` vs `[spike-peak]` vs `[post-spike-recovery]`).
3. **Recovery Time Calculation**:
   ```
   Recovery Time = first timestamp in [post-spike-recovery] where
                   P95 (rolling 10s window) ≤ P95 in [pre-spike] + 10%
   ```
4. **Error Spike Analysis**: Count HTTP 429, 503, 500 errors separately by phase.

---

## Listeners for this Scenario

```
jp@gc - Active Threads Over Time   → results/TC-PERF-03/active-threads.jtl
jp@gc - Response Times Over Time   → results/TC-PERF-03/response-times.jtl
jp@gc - Transactions per Second    → results/TC-PERF-03/tps.jtl
jp@gc - Response Codes per Second  → results/TC-PERF-03/response-codes.jtl
Aggregate Report                   → results/TC-PERF-03/aggregate.csv
Summary Report                     → results/TC-PERF-03/summary.csv
jp@gc - Synthesis Report           → results/TC-PERF-03/synthesis.csv
```

Enable **`Response Codes per Second`** listener specifically for spike visibility on 429/503.

---

## CLI Execution Command

```bash
jmeter -n \
  -t test-plans/TC-PERF-03_spike_100users.jmx \
  -l results/TC-PERF-03/results.jtl \
  -e -o reports/TC-PERF-03/ \
  -Jscenario.id=TC-PERF-03 \
  -Jbase.threads=100 \
  -Jspike.threads=80 \
  -Jrampup=10 \
  -Jduration=180 \
  -Jrampdown=100 \
  -Jspike.delay=90 \
  -Jspike.ramp=5 \
  -Jspike.hold=30
```

---

## AI Generation Instructions for TC-PERF-03

When generating `TC-PERF-03_spike_100users.jmx`:

1. Use **`UltimateThreadGroup`** with exactly 2 rows as specified in the XML skeleton above.
2. Name the Thread Group: **"TG-03 Spike 100+80 Users"**.
3. Add a `JSR223 Sampler` (disabled, for documentation) at the top of the Thread Group with
   a Groovy comment block documenting the spike design rationale and phase timeline.
4. Request sampling plan must be identical to TC-PERF-02 (same endpoints, same weights).
5. Apply **dual assertion mode**: standard assertions for normal operation, relaxed assertions
   (allow 429/503) for the spike window. Use `If Controller` with condition:
   `${__jexl3(${__P(elapsed,0)} >= 90 && ${__P(elapsed,0)} <= 130)}` to branch.
6. Configure **`Response Codes per Second`** listener in addition to all standard listeners.
7. Add all listeners targeting `results/TC-PERF-03/` directory.
8. Apply `Uniform Random Timer` (300ms constant + 700ms random) throughout.
9. Test Plan name: `"Petstore API — TC-PERF-03 Spike Test 80% Mid-Traffic Surge"`.
10. Add a `Comment` element at Test Plan root describing the spike scenario, its detection
    targets, and recovery criteria.
