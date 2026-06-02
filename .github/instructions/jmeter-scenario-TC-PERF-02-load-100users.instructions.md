---
applyTo: "**/TC-PERF-02*,**/load*100*,**/100users*"
---

# TC-PERF-02 — Load Scenario: 100 Concurrent Users

## Scenario Identity

| Property          | Value                                            |
|-------------------|--------------------------------------------------|
| **Scenario ID**   | TC-PERF-02                                       |
| **Scenario Name** | Petstore API — Moderate Load 100 Users           |
| **JMX File**      | `test-plans/TC-PERF-02_load_100users.jmx`        |
| **Objective**     | Validate API stability and SLA compliance under double the baseline concurrency; measure degradation vs TC-PERF-01 |

---

## Thread Group Configuration

```
Thread Group Name : TG-02 Load 100 Users
Number of Threads : 100
Ramp-Up Period    : 10 seconds         ← All 100 users active within 10 sec
Duration          : 180 seconds        ← Steady-state load window
Ramp-Down         : 100 seconds        ← Slow graceful shutdown (simulates EOD drain)
Scheduler Enabled : true
Loop Count        : -1  (infinite, controlled by duration)
```

### Thread Lifecycle Diagram

```
Users
100 |            _______________(steady 180s)_______________
    |           /                                           \
    |          /  ramp-up                         slow       \
    |         /   10s                         ramp-down       \
    |        /                                  100s           \
  0 |_______/                                                   \___
    0      10                                  190              290s
```

**Total test wall-clock time:** ~290 seconds (10s ramp-up + 180s steady + 100s ramp-down)

### Implementation Notes
- Prefer **`ConcurrencyThreadGroup`** (jpgc) over standard `ThreadGroup` to honour the
  100-second ramp-down precisely — standard ThreadGroup does not support ramp-down natively.
- Alternatively model with **`UltimateThreadGroup`**:
  ```
  Row 1: Start Threads=100, Initial Delay=0, Startup Time=10,
          Hold Load For=180, Shutdown Time=100
  ```
- The prolonged 100-second ramp-down is intentional: it models real-world graceful session
  termination (e.g., end-of-business-day traffic drain) and exercises server resource reclaim.

---

## Request Sampling Plan

Identical traffic mix to TC-PERF-01; doubled concurrency stresses connection pooling and
server-side session management.

| Step | Sampler Label               | HTTP Method | Path                                    | Weight |
|------|-----------------------------|-------------|-----------------------------------------|--------|
| 1    | Login User                  | POST        | `/v2/user/login`                        | Always |
| 2    | Get Pet Inventory           | GET         | `/v2/store/inventory`                   | 65 %   |
| 3    | Find Pets by Status=available| GET        | `/v2/pet/findByStatus?status=available` | 65 %   |
| 4    | Find Pets by Status=pending  | GET        | `/v2/pet/findByStatus?status=pending`   | 20 %   |
| 5    | Get Pet by ID               | GET         | `/v2/pet/${petId}`                      | 65 %   |
| 6    | Add New Pet                 | POST        | `/v2/pet`                               | 20 %   |
| 7    | Update Pet                  | PUT         | `/v2/pet`                               | 10 %   |
| 8    | Place Store Order           | POST        | `/v2/store/order`                       | 20 %   |
| 9    | Get Order by ID             | GET         | `/v2/store/order/${orderId}`            | 65 %   |
| 10   | Delete Pet                  | DELETE      | `/v2/pet/${petId}`                      | 5 %    |

---

## HTTP Request Body Samples

Reuse bodies from TC-PERF-01 (see baseline instructions). Update thread-specific variables:

### POST /v2/pet
```json
{
  "id": ${__Random(10000,99999,)},
  "category": { "id": ${__Random(1,5,)}, "name": "Category-${__threadNum}" },
  "name": "load-pet-${__threadNum}-${__Random(1,999,)}",
  "photoUrls": ["https://example.com/pet-${__threadNum}.jpg"],
  "tags": [{ "id": ${__threadNum}, "name": "load-tag-${__threadNum}" }],
  "status": "${__chooseRandom(available,pending,sold,status)}"
}
```

### POST /v2/store/order
```json
{
  "id": ${__Random(101,9999,)},
  "petId": ${petId},
  "quantity": ${__Random(1,5,)},
  "shipDate": "2026-04-20T${__Random(0,23,)}:00:00.000Z",
  "status": "placed",
  "complete": false
}
```

---

## Think Time

```
Uniform Random Timer
  Constant Delay Offset : 300 ms      ← Slightly tighter pacing at higher concurrency
  Random Delay Maximum  : 700 ms
  → Effective think time: 300–1000 ms per sampler
```

Tighter think time at 100 users deliberately increases server-side pressure to surface
throughput ceilings and connection pool saturation earlier in the test.

---

## Assertions

Same response code and duration assertions as TC-PERF-01. Additionally:

### JSON Path Assertion — GET /v2/store/inventory
- Assert $.available is an integer ≥ 0
- Assert JSON response is not empty `{}`

### Size Assertion — GET /v2/pet/findByStatus
- Assert response body size > 10 bytes (guards against silent empty arrays)

---

## Expected Load Performance Targets

| Metric              | TC-PERF-01 (50 users) | TC-PERF-02 (100 users) Target |
|---------------------|-----------------------|-------------------------------|
| Avg Response Time   | < 500 ms              | < 800 ms                      |
| P90 Response Time   | < 800 ms              | < 1200 ms                     |
| P95 Response Time   | < 1000 ms             | < 1500 ms                     |
| P99 Response Time   | < 1500 ms             | < 2500 ms                     |
| Throughput          | ~10–15 TPS            | ~18–25 TPS                    |
| Error Rate          | < 0.5 %               | < 1 %                         |
| Concurrent Users    | Max 50                | Max 100                       |

> **Regression Rule:** If P95 at 100 users exceeds 2× the P95 at 50 users, flag as
> performance regression requiring investigation.

---

## Comparative Analysis Instructions

After running both TC-PERF-01 and TC-PERF-02, generate a side-by-side comparison table using
JMeter HTML dashboard data showing:
- Response time percentiles (P50, P75, P90, P95, P99) per endpoint
- Error rate per endpoint
- Throughput (req/s)
- Max active threads over time

---

## Listeners for this Scenario

```
jp@gc - Active Threads Over Time   → results/TC-PERF-02/active-threads.jtl
jp@gc - Response Times Over Time   → results/TC-PERF-02/response-times.jtl
jp@gc - Transactions per Second    → results/TC-PERF-02/tps.jtl
Aggregate Report                   → results/TC-PERF-02/aggregate.csv
Summary Report                     → results/TC-PERF-02/summary.csv
jp@gc - Synthesis Report           → results/TC-PERF-02/synthesis.csv
```

---

## CLI Execution Command

```bash
jmeter -n \
  -t test-plans/TC-PERF-02_load_100users.jmx \
  -l results/TC-PERF-02/results.jtl \
  -e -o reports/TC-PERF-02/ \
  -Jscenario.id=TC-PERF-02 \
  -Jthreads=100 \
  -Jrampup=10 \
  -Jduration=180 \
  -Jrampdown=100
```

---

## AI Generation Instructions for TC-PERF-02

When generating `TC-PERF-02_load_100users.jmx`:

1. Create a single `UltimateThreadGroup` named **"TG-02 Load 100 Users"**.
2. UltimateThreadGroup row:
   ```
   Start Threads=100, Initial Delay=0, Startup Time=10, Hold Load For=180, Shutdown Time=100
   ```
3. Add `Throughput Controller` elements to implement the traffic weighting table above.
4. Wrap each endpoint call in a `TransactionController` for clear transaction labelling in reports.
5. Use `CSV Data Set Config` with `Sharing Mode=All Threads` so all 100 threads share the
   same CSV row iteration (prevents rapid exhaustion of test data).
6. Apply `Uniform Random Timer` (300ms constant + 700ms random) inside each Transaction Controller.
7. Add all assertions (Response Code + Duration + JSON/Size where specified).
8. Add all listeners targeting `results/TC-PERF-02/` directory.
9. Add standard config elements (`HTTP Request Defaults`, `HTTP Header Manager`,
   `HTTP Cookie Manager`, `HTTP Cache Manager`) at Thread Group scope.
10. Test Plan name: `"Petstore API — TC-PERF-02 Load 100 Users"`.
11. Do not reuse the same Thread Group from TC-PERF-01; this must be a standalone `.jmx`.
