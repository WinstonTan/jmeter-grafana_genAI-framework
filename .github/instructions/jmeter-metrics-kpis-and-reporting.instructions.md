---
applyTo: "**/*.jmx,**/results/**,**/reports/**,**/performance/**"
---

# JMeter Metrics, KPIs & Reporting Standards

## Performance Metrics Reference

### Latency Metrics

| Metric              | JMeter Label        | Description                                                    |
|---------------------|---------------------|----------------------------------------------------------------|
| Response Time       | `elapsed`           | Total time from request send to full response received (ms)    |
| Latency             | `latency`           | Time to receive first byte of response (ms)                    |
| Connect Time        | `connect`           | TCP connection establishment time (ms)                         |
| Idle Time           | `idleTime`          | Time spent waiting in JMeter's thread queue (ms)               |

### Throughput Metrics

| Metric              | Description                                           |
|---------------------|-------------------------------------------------------|
| TPS / RPS           | Transactions (or Requests) per second                 |
| Throughput (KB/s)   | Data transfer rate (bytes received per second / 1024) |
| Sent KB/s           | Data upload rate from JMeter to server                |

### Concurrency Metrics

| Metric              | Description                                           |
|---------------------|-------------------------------------------------------|
| Active Threads      | Simultaneous virtual users executing at any moment    |
| Started Threads     | Cumulative threads launched since test start          |
| Finished Threads    | Cumulative threads that completed their run           |

### Reliability Metrics

| Metric              | JMeter Source       | Description                                           |
|---------------------|---------------------|-------------------------------------------------------|
| Error Count         | `!success`          | Number of failed samples                              |
| Error Rate (%)      | `errors / total`    | Percentage of all requests that failed                |
| HTTP 4xx Rate       | `responseCode`      | Client-side error proportion                          |
| HTTP 5xx Rate       | `responseCode`      | Server-side error proportion                          |
| Connection Errors   | Thread exceptions   | Network-level failures (timeouts, resets)             |

---

## Percentile Definitions

JMeter's HTML Dashboard and Aggregate Report report the following standard percentiles:

| Percentile | Meaning                                            | SLA Gate Tier |
|------------|----------------------------------------------------|---------------|
| P50 (Median)| 50% of requests completed at or under this time  | Informational |
| P75        | 75% of requests at or under this time              | Informational |
| P90        | 90% of requests at or under this time              | Warning       |
| P95        | 95% of requests at or under this time              | **SLA Gate**  |
| P99        | 99% of requests at or under this time              | Critical      |
| P99.9      | 99.9% of requests at or under this time            | Outlier watch |

> **SLA Breach Rule:** A scenario FAILS if **P95 > defined SLA** for any endpoint AND
> **error rate > 1%** simultaneously. A P95 breach alone without elevated errors triggers
> a WARNING, not a failure.

---

## Per-Scenario KPI Targets

### TC-PERF-01 — Baseline 50 Users

| Endpoint                        | P50 (ms) | P90 (ms) | P95 (ms) | P99 (ms) | Error Rate |
|---------------------------------|----------|----------|----------|----------|------------|
| Login User                      | 200      | 600      | 800      | 1200     | < 0.5%     |
| GET /v2/store/inventory         | 150      | 450      | 600      | 900      | < 0.5%     |
| GET /v2/pet/findByStatus        | 200      | 600      | 800      | 1200     | < 0.5%     |
| GET /v2/pet/{petId}             | 150      | 400      | 600      | 900      | < 0.5%     |
| POST /v2/pet                    | 300      | 900      | 1200     | 1800     | < 0.5%     |
| PUT /v2/pet                     | 300      | 900      | 1200     | 1800     | < 0.5%     |
| POST /v2/store/order            | 300      | 900      | 1200     | 1800     | < 0.5%     |
| GET /v2/store/order/{orderId}   | 150      | 400      | 600      | 900      | < 0.5%     |
| DELETE /v2/pet/{petId}          | 200      | 600      | 800      | 1200     | < 0.5%     |

### TC-PERF-02 — Load 100 Users

| Metric                   | Target               |
|--------------------------|----------------------|
| Avg Response Time        | < 800 ms             |
| P95 Response Time        | < 1500 ms            |
| P99 Response Time        | < 2500 ms            |
| Error Rate               | < 1%                 |
| Throughput               | ≥ 18 TPS             |
| P95 vs TC-PERF-01 ratio  | < 2.0× (no regression) |

### TC-PERF-03 — Spike Test

| Phase              | Error Rate      | P95 Max   | Recovery Target          |
|--------------------|-----------------|-----------|--------------------------|
| Pre-spike (0–90s)  | < 1%            | < 1500 ms | N/A                      |
| Spike apex (95–125s)| < 5% (429 OK)  | < 4500 ms | N/A                      |
| Post-spike (130s+) | < 1%            | < 1500 ms | Recover within 30 sec    |

---

## JMeter JTL File Configuration

Configure JMeter to capture all relevant fields. Add to `user.properties` or pass as `-J` args:

```properties
# Save all result fields
jmeter.save.saveservice.output_format=csv
jmeter.save.saveservice.assertion_results_failure_message=true
jmeter.save.saveservice.bytes=true
jmeter.save.saveservice.sent_bytes=true
jmeter.save.saveservice.url=true
jmeter.save.saveservice.hostname=true
jmeter.save.saveservice.thread_counts=true
jmeter.save.saveservice.sample_count=true
jmeter.save.saveservice.idle_time=true
jmeter.save.saveservice.connect_time=true
jmeter.save.saveservice.latency=true
jmeter.save.saveservice.response_code=true
jmeter.save.saveservice.response_message=true
jmeter.save.saveservice.successful=true
jmeter.save.saveservice.label=true
jmeter.save.saveservice.elapsed=true
jmeter.save.saveservice.timestamp_format=ms
jmeter.save.saveservice.print_field_names=true
```

---

## JMeter HTML Dashboard (Built-in Reporting)

Generate the HTML dashboard using the `-e -o` flags:

```bash
# During test run
jmeter -n -t <plan>.jmx -l results/<ID>/results.jtl -e -o reports/<ID>/

# Or post-run from existing .jtl
jmeter -g results/<ID>/results.jtl -o reports/<ID>/
```

### Dashboard Panels to Review

| Panel Name                       | Key Insight                                      |
|----------------------------------|--------------------------------------------------|
| Statistics (Summary Table)       | All percentiles, TPS, error rate per label       |
| Over Time — Response Times       | Latency trends; spot the spike shape             |
| Over Time — Active Threads       | Virtual user lifecycle; verify ramp shape        |
| Over Time — Bytes Throughput     | Network saturation check                         |
| Over Time — Latencies            | First-byte vs full-response gap                  |
| Over Time — Connect Time         | TCP handshake overhead                           |
| Throughput — Hits per Second     | Raw requests/s over time                        |
| Throughput — Codes per Second    | HTTP status code distribution over time          |
| Response Time — Percentiles Over Time | P95/P99 drift during test                  |
| Response Time — Distribution     | Histogram of response time spread                |
| Response Time — vs Threads       | Correlation: does latency grow with concurrency? |

---

## Listeners Configuration in JMX

Include the following listeners in every test plan. All write to parameterised results directories:

```xml
<!-- 1. View Results Tree (debug only — disable in CI) -->
<ResultCollector testname="View Results Tree" enabled="false">
  <objProp><value class="SampleSaveConfiguration">...</value></objProp>
  <stringProp name="filename">results/${scenario.id}/debug.jtl</stringProp>
</ResultCollector>

<!-- 2. Summary Report -->
<ResultCollector testname="Summary Report" enabled="true">
  <stringProp name="filename">results/${scenario.id}/summary.jtl</stringProp>
</ResultCollector>

<!-- 3. Aggregate Report -->
<ResultCollector testname="Aggregate Report" enabled="true">
  <stringProp name="filename">results/${scenario.id}/aggregate.jtl</stringProp>
</ResultCollector>

<!-- 4. jp@gc - Response Times Over Time -->
<kg.apc.jmeter.vizualizers.CorrectedResultCollector
    testname="jp@gc - Response Times Over Time" enabled="true">
  <stringProp name="filename">results/${scenario.id}/response-times.jtl</stringProp>
</kg.apc.jmeter.vizualizers.CorrectedResultCollector>

<!-- 5. jp@gc - Active Threads Over Time -->
<!-- 6. jp@gc - Transactions per Second -->
<!-- 7. jp@gc - Response Codes per Second (TC-PERF-03 only) -->
<!-- 8. jp@gc - Synthesis Report -->
```

---

## Grafana + InfluxDB Integration (Optional Enhanced Reporting)

For real-time dashboard during load test execution:

### InfluxDB Backend Listener (add to each test plan)

```xml
<BackendListener guiclass="BackendListenerGui"
    testclass="BackendListener"
    testname="InfluxDB Backend Listener"
    enabled="false">
  <elementProp name="arguments">
    <collectionProp name="Arguments.arguments">
      <elementProp name="influxdbUrl">
        <stringProp name="Argument.value">http://localhost:8086/write?db=jmeter</stringProp>
      </elementProp>
      <elementProp name="application">
        <stringProp name="Argument.value">petstore-${scenario.id}</stringProp>
      </elementProp>
      <elementProp name="measurement">
        <stringProp name="Argument.value">jmeter</stringProp>
      </elementProp>
      <elementProp name="summaryOnly">
        <stringProp name="Argument.value">false</stringProp>
      </elementProp>
      <elementProp name="samplersRegex">
        <stringProp name="Argument.value">.*</stringProp>
      </elementProp>
      <elementProp name="percentiles">
        <stringProp name="Argument.value">90;95;99</stringProp>
      </elementProp>
    </collectionProp>
  </elementProp>
  <stringProp name="classname">
    org.apache.jmeter.visualizers.backend.influxdb.InfluxdbBackendListenerClient
  </stringProp>
</BackendListener>
```

Disable by default (`enabled="false"`); enable in environments where InfluxDB is available.

### Grafana Dashboard

Import Apache JMeter Dashboard (Grafana Dashboard ID: **5496**) for out-of-the-box
JMeter + InfluxDB visualisation with panels for TPS, response time, error rate, and
active users.

---

## Report Pass/Fail Automation

Add a post-execution validation script `scripts/check-results.sh`:

```bash
#!/usr/bin/env bash
SCENARIO=$1
JTL="results/${SCENARIO}/results.jtl"

# Extract error rate
TOTAL=$(tail -n +2 "$JTL" | wc -l)
ERRORS=$(tail -n +2 "$JTL" | awk -F',' '$8 == "false"' | wc -l)
ERROR_RATE=$(echo "scale=4; $ERRORS / $TOTAL * 100" | bc)

echo "Scenario: $SCENARIO"
echo "Total Samples: $TOTAL"
echo "Errors: $ERRORS"
echo "Error Rate: ${ERROR_RATE}%"

# Fail if error rate > 1%
if (( $(echo "$ERROR_RATE > 1" | bc -l) )); then
  echo "FAIL: Error rate ${ERROR_RATE}% exceeds 1% threshold"
  exit 1
fi

echo "PASS: Error rate within acceptable threshold"
exit 0
```

---

## AI Generation Instructions for Metrics & Reporting

When generating or reviewing JMeter `.jmx` files:

1. Always include all 8 listener types listed above; `View Results Tree` must default to `enabled="false"`.
2. All listener `filename` paths must use `${__P(scenario.id,TC-PERF-XX)}/` variable interpolation.
3. Include the InfluxDB `BackendListener` in every test plan with `enabled="false"` so it can be
   activated without modifying the JMX.
4. Ensure `jmeter.save.saveservice.*` properties are set (via `TestPlan > User Defined Variables`
   or a `setProperty` call at start) to capture all fields listed in the JTL section.
5. When asked to analyse results, always report: Avg, P50, P90, P95, P99, Min, Max,
   Throughput (TPS), Error Rate (%), Bytes/sec — grouped by sampler label.
6. For TC-PERF-03 spike analysis, always segment results into the 5 phase labels defined
   in the spike scenario instructions and report KPIs per phase.
