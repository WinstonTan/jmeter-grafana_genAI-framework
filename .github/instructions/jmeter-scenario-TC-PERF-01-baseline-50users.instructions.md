---
applyTo: "**/TC-PERF-01*,**/baseline*50*,**/50users*"
---

# TC-PERF-01 — Baseline Load Scenario: 50 Concurrent Users

## Scenario Identity

| Property        | Value                                          |
|-----------------|------------------------------------------------|
| **Scenario ID** | TC-PERF-01                                     |
| **Scenario Name** | Petstore API — Baseline Low Load             |
| **JMX File**    | `test-plans/TC-PERF-01_baseline_50users.jmx`   |
| **Objective**   | Establish baseline performance under low load; verify SLAs are met with minimal concurrency |

---

## Thread Group Configuration

```
Thread Group Name : TG-01 Baseline 50 Users
Number of Threads : 50
Ramp-Up Period    : 5 seconds         ← All 50 users active within 5 sec
Duration          : 180 seconds       ← Steady-state load window
Ramp-Down         : 5 seconds         ← Graceful shutdown (UltimateThreadGroup)
Scheduler Enabled : true
Loop Count        : -1  (infinite, controlled by duration)
```

### Thread Lifecycle Diagram

```
Users
 50 |          __________________(steady 180s)__________________
    |         /                                                  \
    |        / ramp-up                                  ramp-down \
  0 |_______/ 5s                                              5s   \___
    0       5                                               185    190s
```

### Implementation Notes
- Use **jpgc ConcurrencyThreadGroup** or **UltimateThreadGroup** so ramp-down is respected.
- If using the standard JMeter `ThreadGroup`, implement ramp-down via a second summarising
  thread group that terminates at t=185 s.
- Set `scheduler` to start immediately (`Start Time = now`, `End Time = now + 190s`).

---

## Request Sampling Plan

Apply traffic mix from overview. For 50 users the expected distribution per iteration:

| Step | Sampler Label               | HTTP Method | Path                           | Weight |
|------|-----------------------------|-------------|--------------------------------|--------|
| 1    | Login User                  | POST        | `/v2/user/login`               | Always |
| 2    | Get Pet Inventory           | GET         | `/v2/store/inventory`          | 65 %   |
| 3    | Find Pets by Status=available| GET        | `/v2/pet/findByStatus?status=available` | 65 % |
| 4    | Get Pet by ID               | GET         | `/v2/pet/${petId}`             | 65 %   |
| 5    | Add New Pet                 | POST        | `/v2/pet`                      | 20 %   |
| 6    | Update Pet                  | PUT         | `/v2/pet`                      | 10 %   |
| 7    | Place Store Order           | POST        | `/v2/store/order`              | 20 %   |
| 8    | Get Order by ID             | GET         | `/v2/store/order/${orderId}`   | 65 %   |
| 9    | Delete Pet                  | DELETE      | `/v2/pet/${petId}`             | 5 %    |

Implement distribution using **Throughput Controller** (% Executions mode) wrapping each sampler group.

---

## HTTP Request Body Samples

### POST /v2/pet (Add New Pet)
```json
{
  "id": ${__Random(100,9999,)},
  "category": { "id": 1, "name": "Dogs" },
  "name": "doggie-${__threadNum}",
  "photoUrls": ["https://example.com/photo1.jpg"],
  "tags": [{ "id": 0, "name": "tag-${__threadNum}" }],
  "status": "available"
}
```

### PUT /v2/pet (Update Pet)
```json
{
  "id": ${petId},
  "category": { "id": 1, "name": "Dogs" },
  "name": "updated-dog-${__threadNum}",
  "photoUrls": ["https://example.com/updated.jpg"],
  "tags": [{ "id": 1, "name": "updated" }],
  "status": "pending"
}
```

### POST /v2/store/order (Place Order)
```json
{
  "id": ${__Random(1,100,)},
  "petId": ${petId},
  "quantity": 1,
  "shipDate": "2026-04-20T00:00:00.000Z",
  "status": "placed",
  "complete": false
}
```

---

## Assertions

### Per-Sampler Response Code Assertion
```xml
<ResponseAssertion>
  <collectionProp>
    <stringProp>2xx</stringProp>
  </collectionProp>
  <intProp name="Assertion.test_type">33</intProp>  <!-- Contains -->
</ResponseAssertion>
```

### Duration Assertions (per SLA)

| Sampler                    | Max Duration (ms) |
|----------------------------|-------------------|
| Login User                 | 800               |
| Get Pet Inventory          | 600               |
| Find Pets by Status        | 800               |
| Get Pet by ID              | 600               |
| Add New Pet                | 1200              |
| Update Pet                 | 1200              |
| Place Store Order          | 1200              |
| Get Order by ID            | 600               |
| Delete Pet                 | 800               |

### JSON Assertion — GET /v2/pet/{petId}
- Assert `$.id` is not null
- Assert `$.status` matches pattern `available|pending|sold`

---

## Timers

```
Uniform Random Timer
  Constant Delay Offset  : 500 ms
  Random Delay Maximum   : 1000 ms
  → Effective think time : 500–1500 ms per sampler
```

Place timer **inside** each sampler (not at thread group level) for per-request pacing.

---

## Expected Baseline Performance Targets

| Metric              | Expected Value (TC-PERF-01) |
|---------------------|-----------------------------|
| Avg Response Time   | < 500 ms                    |
| P90 Response Time   | < 800 ms                    |
| P95 Response Time   | < 1000 ms                   |
| P99 Response Time   | < 1500 ms                   |
| Throughput          | ~10–15 TPS                  |
| Error Rate          | < 0.5 %                     |
| Concurrent Users    | Max 50 active threads       |

---

## Listeners for this Scenario

Configure all listeners to write to `results/TC-PERF-01/`:

```
jp@gc - Active Threads Over Time   → results/TC-PERF-01/active-threads.jtl
jp@gc - Response Times Over Time   → results/TC-PERF-01/response-times.jtl
jp@gc - Transactions per Second    → results/TC-PERF-01/tps.jtl
Aggregate Report                   → results/TC-PERF-01/aggregate.csv
Summary Report                     → results/TC-PERF-01/summary.csv
jp@gc - Synthesis Report           → results/TC-PERF-01/synthesis.csv
```

---

## CLI Execution Command

```bash
jmeter -n \
  -t test-plans/TC-PERF-01_baseline_50users.jmx \
  -l results/TC-PERF-01/results.jtl \
  -e -o reports/TC-PERF-01/ \
  -Jscenario.id=TC-PERF-01 \
  -Jthreads=50 \
  -Jrampup=5 \
  -Jduration=180 \
  -Jrampdown=5
```

---

## AI Generation Instructions for TC-PERF-01

When generating `TC-PERF-01_baseline_50users.jmx`:

1. Create a single `UltimateThreadGroup` (or `ConcurrencyThreadGroup`) named **"TG-01 Baseline 50 Users"**.
2. Rows for `UltimateThreadGroup`:
   - Row 1: Start Threads=50, Initial Delay=0, Startup Time=5, Hold Load For=180, Shutdown Time=5
3. Wrap samplers in a `TransactionController` named after each user journey step.
4. Use `CSV Data Set Config` to read `petId` values from `test-data/pets.csv`.
5. Apply `Uniform Random Timer` (500ms constant + 1000ms random) inside every Transaction Controller.
6. Add all assertions as described above.
7. Add all listeners targeting `results/TC-PERF-01/` directory.
8. Add `HTTP Request Defaults`, `HTTP Header Manager`, `HTTP Cookie Manager`, `HTTP Cache Manager`
   at Thread Group level (not plan level, to keep scenarios independent).
9. Set Test Plan name: `"Petstore API — TC-PERF-01 Baseline 50 Users"`.
10. Set `functional_mode=false` and `serialize_threadgroups=false` in Test Plan element.
