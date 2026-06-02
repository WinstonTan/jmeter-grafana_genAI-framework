---
applyTo: "**/*.jmx,**/jmeter/**,**/test-plans/**,**/performance/**"
---

# JMeter Test Design Rules, Conventions & Best Practices

## 1. Naming Conventions

### Test Plan Files

```
TC-PERF-{NN}_{description}_{concurrency}users.jmx

Examples:
  TC-PERF-01_baseline_50users.jmx
  TC-PERF-02_load_100users.jmx
  TC-PERF-03_spike_100users.jmx
```

### Thread Group Names

```
TG-{NN} {Role} {Concurrency} {Modifier}

Examples:
  TG-01 Baseline 50 Users
  TG-02 Load 100 Users
  TG-03 Spike 100+80 Users
  TG-03b Spike Burst +80 Users
```

### Transaction Controller Names

```
TX_{HTTP_Method}_{Resource}_{Action}

Examples:
  TX_GET_Pet_FindByStatus
  TX_POST_Pet_Create
  TX_POST_Store_PlaceOrder
  TX_DELETE_Pet_Remove
```

### Sampler Names

```
{HTTP_METHOD} {path}  (use actual path template, not parameterised value)

Examples:
  GET /v2/pet/findByStatus
  POST /v2/pet
  DELETE /v2/pet/{petId}
```

### Variable Names

| Variable       | Scope        | Example Value        |
|----------------|--------------|----------------------|
| `BASE_URL`     | Plan-level   | `petstore.swagger.io`|
| `PROTOCOL`     | Plan-level   | `https`              |
| `PORT`         | Plan-level   | `443`                |
| `petId`        | Thread-level | `5` (from CSV)       |
| `orderId`      | Thread-level | `3` (from CSV)       |
| `scenario.id`  | Plan property| `TC-PERF-01`         |

---

## 2. Test Plan Structure Rules

Every `.jmx` file MUST follow this element hierarchy:

```
TestPlan
  ├── User Defined Variables           ← Plan-level variables (BASE_URL, PORT, etc.)
  ├── HTTP Request Defaults            ← Server, protocol, path prefix
  │
  ├── [ThreadGroup or UltimateThreadGroup]
  │     ├── HTTP Header Manager        ← Content-Type, Accept
  │     ├── HTTP Cookie Manager        ← Session handling
  │     ├── HTTP Cache Manager         ← Browser-like caching simulation
  │     ├── CSV Data Set Config        ← Test data parameterisation
  │     │
  │     ├── TransactionController (TX_POST_User_Login)
  │     │     ├── HTTP Sampler (POST /v2/user/login)
  │     │     ├── Uniform Random Timer
  │     │     ├── Response Assertion
  │     │     └── Duration Assertion
  │     │
  │     ├── ThroughputController (65% weight)
  │     │     └── TransactionController (TX_GET_Pet_FindByStatus)
  │     │           ├── HTTP Sampler
  │     │           ├── Uniform Random Timer
  │     │           └── Assertions
  │     │
  │     └── ... (other Transaction Controllers)
  │
  ├── ResultCollector (View Results Tree)        [enabled=false]
  ├── ResultCollector (Summary Report)
  ├── ResultCollector (Aggregate Report)
  ├── CorrectedResultCollector (Response Times Over Time)
  ├── CorrectedResultCollector (Active Threads Over Time)
  ├── CorrectedResultCollector (Transactions per Second)
  └── BackendListener (InfluxDB)                [enabled=false]
```

**Strict Rules:**
- `HTTP Request Defaults` at **plan level** (shared host/port/protocol)
- `HTTP Header Manager`, `HTTP Cookie Manager`, `HTTP Cache Manager` at **thread group level**
  (supports multi-thread-group plans where groups may need different headers)
- `CSV Data Set Config` at **thread group level**
- `Assertions` and `Timers` **inside** Transaction Controllers (closest to sampler)
- `Listeners` at **test plan level** (not inside thread groups) — they collect all results

---

## 3. Parameterisation Rules

### CSV Data Files

Store in `test-data/` directory:

**`test-data/pets.csv`** (header row required):
```csv
petId
1
2
3
4
5
6
7
8
9
10
```

**`test-data/orders.csv`**:
```csv
orderId
1
2
3
4
5
6
7
8
9
10
```

### CSV Data Set Config Settings

```
Filename            : test-data/pets.csv
Variable Names      : petId              ← leave blank to use header row
Delimiter           : ,
Allow Quoted Data   : false
Recycle on EOF      : true               ← loop back to row 1 to prevent StopThread
Stop Thread on EOF  : false
Sharing Mode        : All Threads        ← all 50/100 threads share the same file pointer
```

### JMeter Functions Used

| Function                        | Purpose                                  |
|---------------------------------|------------------------------------------|
| `${__threadNum}`                | Unique thread number (1-based)           |
| `${__Random(min,max,)}`         | Random integer in range                  |
| `${__time(,)}`                  | Current timestamp (epoch ms)             |
| `${__chooseRandom(a,b,c,var)}`  | Random pick from comma-separated list    |
| `${__P(prop,default)}`          | Read JMeter property (CLI `-J` arg)      |
| `${__jexl3(expression)}`        | JSR-223 expression evaluation            |
| `${petId}`                      | CSV-supplied variable                    |

---

## 4. Think Time Rules

- Apply `Uniform Random Timer` **inside** every Transaction Controller (not at Thread Group or Plan level)
- Do **not** use `Constant Timer` alone — always add randomness to avoid artificial synchronisation
- Think time simulates human page-reading/decision delay between API calls

| Scenario           | Constant Delay | Random Add | Effective Range |
|--------------------|---------------|------------|-----------------|
| TC-PERF-01 (50u)   | 500 ms        | 1000 ms    | 500–1500 ms     |
| TC-PERF-02 (100u)  | 300 ms        | 700 ms     | 300–1000 ms     |
| TC-PERF-03 (spike) | 300 ms        | 700 ms     | 300–1000 ms     |

---

## 5. Assertion Rules

### Mandatory Assertions per Sampler

Every HTTP sampler **must** have:
1. `Response Assertion` — validate response code (`2xx` family)
2. `Duration Assertion` — enforce SLA per endpoint (see metrics instructions)

### Optional Assertions (add where specified)

3. `JSON Path Assertion` — validate response body structure on critical GETs
4. `Size Assertion` — guard against empty responses on list endpoints

### Assertion Failure Behaviour

Configure **`Stop Thread`** on assertion failure for duration and JSON assertions.
Configure **`Continue`** on response code assertion failure (to capture error samples in JTL
for analysis rather than aborting the thread).

---

## 6. Error Handling Rules

- **HTTP 429 Too Many Requests**: Do NOT mark as error; log as informational. Petstore.swagger.io
  may throttle under high concurrency — this is expected SUT behaviour.
- **HTTP 503 Service Unavailable**: Mark as warning during spike, error outside spike.
- **HTTP 500 Internal Server Error**: Always mark as error; never suppress.
- **Connection Timeout** (`java.net.ConnectException`): Log as error; count toward error rate.
- **Read Timeout**: Default JMeter timeout is 0 (infinite). Set via HTTP Request Defaults:
  ```
  Connect Timeout : 5000 ms
  Response Timeout: 10000 ms
  ```

---

## 7. Thread Ramp & Concurrency Rules

| Scenario   | Concurrency | Ramp-Up | Hold  | Ramp-Down | Implementation           |
|------------|-------------|---------|-------|-----------|--------------------------|
| TC-PERF-01 | 50          | 5s      | 180s  | 5s        | UltimateThreadGroup      |
| TC-PERF-02 | 100         | 10s     | 180s  | 100s      | UltimateThreadGroup      |
| TC-PERF-03 | 100 + 80    | 10s     | 180s  | 100s      | UltimateThreadGroup ×2   |

**Standard ThreadGroup limitation:** JMeter's built-in `ThreadGroup` does not support
ramp-down natively. Always use `jp@gc - Ultimate Thread Group` or `jp@gc - Concurrency
Thread Group` for these test plans to ensure accurate lifecycle modelling.

---

## 8. Correlation & Dynamic Values

For the Petstore API, correlation is required on:

1. **POST /v2/pet → `id`** — Extract the created pet ID from response to use in subsequent
   GET/PUT/DELETE calls within the same thread:
   ```xml
   <JSONPathExtractor>
     <stringProp name="JSONPathExtractor.refname">createdPetId</stringProp>
     <stringProp name="JSONPathExtractor.jsonPathExprs">$.id</stringProp>
     <stringProp name="JSONPathExtractor.defaultValues">-1</stringProp>
   </JSONPathExtractor>
   ```
   Use `${createdPetId}` in follow-up samplers within the same Transaction Controller group.

2. **POST /v2/store/order → `id`** — Extract created order ID for GET /v2/store/order/{id}:
   ```xml
   <JSONPathExtractor>
     <stringProp name="JSONPathExtractor.refname">createdOrderId</stringProp>
     <stringProp name="JSONPathExtractor.jsonPathExprs">$.id</stringProp>
     <stringProp name="JSONPathExtractor.defaultValues">-1</stringProp>
   </JSONPathExtractor>
   ```

Place JSON extractors as **post-processors** on the respective HTTP samplers.

---

## 9. Test Isolation Rules

- Each scenario (TC-PERF-01/02/03) runs as an **independent `.jmx` file** — never combine
  scenarios into a single test plan.
- Do not share state between thread groups (no cross-group variable references).
- Clean results directory before each run:
  ```bash
  rm -rf results/${SCENARIO_ID}/* && mkdir -p results/${SCENARIO_ID}
  ```

---

## 10. JMeter Properties & Runtime Configuration

Always expose these as CLI-overridable properties (using `${__P(prop,default)}`):

```properties
# In User Defined Variables or referenced via __P():
threads     = 50
rampup      = 5
duration    = 180
rampdown    = 5
scenario.id = TC-PERF-01
```

This allows CI/CD pipelines to run different load profiles against the same JMX:
```bash
jmeter -n -t plan.jmx -Jthreads=200 -Jrampup=30 -Jduration=300
```

---

## 11. Security Rules for Load Test Plans

- Do **not** hardcode credentials, API keys, or tokens in `.jmx` files.
- Use JMeter properties (`-J`) or environment variables for sensitive values.
- The Petstore demo API is public and unauthenticated for most endpoints — API key header
  can be omitted for demo purposes.
- Do **not** include load test tools or JMX files in application Docker images.
- Run load tests from isolated infrastructure to avoid interfering with production.

---

## 12. CI/CD Integration Pattern

```yaml
# Example GitHub Actions step for running JMeter tests
- name: Run JMeter Load Test ${{ matrix.scenario }}
  run: |
    mkdir -p results/${{ matrix.scenario }} reports/${{ matrix.scenario }}
    jmeter -n \
      -t test-plans/${{ matrix.jmx }} \
      -l results/${{ matrix.scenario }}/results.jtl \
      -e -o reports/${{ matrix.scenario }}/ \
      -Jscenario.id=${{ matrix.scenario }} \
      -Jthreads=${{ matrix.threads }} \
      -Jrampup=${{ matrix.rampup }} \
      -Jduration=${{ matrix.duration }} \
      -Jrampdown=${{ matrix.rampdown }}
  strategy:
    matrix:
      include:
        - scenario: TC-PERF-01
          jmx: TC-PERF-01_baseline_50users.jmx
          threads: 50
          rampup: 5
          duration: 180
          rampdown: 5
        - scenario: TC-PERF-02
          jmx: TC-PERF-02_load_100users.jmx
          threads: 100
          rampup: 10
          duration: 180
          rampdown: 100
```

---

## 13. AI Copilot Usage Rules for This Project

When GitHub Copilot (or any AI assistant) is asked to work on JMeter files in this project:

1. **Always reference the overview instructions** (`jmeter-performance-test-overview.instructions.md`)
   before generating any test plan element.
2. **Validate** generated JMX against JMeter 5.6.x XML schema before suggesting.
3. **Never truncate** JMX output — always produce complete, runnable XML.
4. When modifying existing `.jmx` files, **preserve** all existing listeners, variables,
   and config elements unless explicitly asked to remove them.
5. When asked "generate the JMX" — produce the full file, not a skeleton.
6. When asked "review the test plan" — check against all rules in this file and report
   any violations explicitly.
7. Suggest running `jmeter --version` and confirming plugin availability before running
   plans that use `UltimateThreadGroup` or `ConcurrencyThreadGroup`.
