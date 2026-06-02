#!/usr/bin/env bash
# ============================================================
# Petstore API — JMeter Performance Test Runner
# ============================================================
# Usage:
#   ./scripts/run-tests.sh [SCENARIO_ID]
#
# Examples:
#   ./scripts/run-tests.sh TC-PERF-01     # Run baseline 50-user test
#   ./scripts/run-tests.sh TC-PERF-02     # Run load 100-user test
#   ./scripts/run-tests.sh TC-PERF-03     # Run spike test
#   ./scripts/run-tests.sh all            # Run all scenarios sequentially
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Verify JMeter is available
if ! command -v jmeter &>/dev/null; then
  echo "ERROR: 'jmeter' not found in PATH. Install Apache JMeter 5.6+ and ensure it is on your PATH."
  exit 1
fi

echo "JMeter version: $(jmeter --version 2>&1 | head -5)"

run_scenario() {
  local SCENARIO_ID="$1"
  local JMX_FILE=""
  local THREADS=""
  local RAMPUP=""
  local DURATION=""
  local RAMPDOWN=""
  local EXTRA_ARGS=""

  case "${SCENARIO_ID}" in
    TC-PERF-01)
      JMX_FILE="test-plans/TC-PERF-01_baseline_50users.jmx"
      THREADS=50; RAMPUP=5; DURATION=180; RAMPDOWN=5
      ;;
    TC-PERF-02)
      JMX_FILE="test-plans/TC-PERF-02_load_100users.jmx"
      THREADS=100; RAMPUP=10; DURATION=180; RAMPDOWN=100
      ;;
    TC-PERF-03)
      JMX_FILE="test-plans/TC-PERF-03_spike_100users.jmx"
      THREADS=100; RAMPUP=10; DURATION=180; RAMPDOWN=100
      EXTRA_ARGS="-Jbase.threads=100 -Jspike.threads=80 -Jspike.delay=90 -Jspike.ramp=5 -Jspike.hold=30"
      ;;
    *)
      echo "ERROR: Unknown scenario '${SCENARIO_ID}'. Use TC-PERF-01, TC-PERF-02, TC-PERF-03, or 'all'."
      exit 1
      ;;
  esac

  local RESULTS_DIR="${PROJECT_DIR}/results/${SCENARIO_ID}"
  local REPORTS_DIR="${PROJECT_DIR}/reports/${SCENARIO_ID}"

  echo ""
  echo "============================================================"
  echo "  Running: ${SCENARIO_ID}"
  echo "  JMX:     ${JMX_FILE}"
  echo "  Threads: ${THREADS} | Ramp-up: ${RAMPUP}s | Duration: ${DURATION}s | Ramp-down: ${RAMPDOWN}s"
  echo "============================================================"

  # Clean previous results (JMeter -o requires empty directory)
  rm -rf "${RESULTS_DIR:?}" "${REPORTS_DIR:?}"
  mkdir -p "${RESULTS_DIR}" "${REPORTS_DIR}"

  # Start live stats monitor in background
  cd "${PROJECT_DIR}"
  local JTL_FILE="${RESULTS_DIR}/results.jtl"

  # Launch live stats tail in background
  (
    # Wait for JTL file to appear
    while [[ ! -f "${JTL_FILE}" ]]; do sleep 0.5; done
    sleep 2  # Let some data accumulate

    echo ""
    echo "  ┌─────────────────────────────────────────────────────────────────────┐"
    echo "  │  LIVE STATS (updating every 5s)                                     │"
    echo "  └─────────────────────────────────────────────────────────────────────┘"
    echo ""

    local PREV_LINES=1
    while true; do
      if [[ ! -f "${JTL_FILE}" ]]; then break; fi

      local TOTAL_LINES
      TOTAL_LINES=$(wc -l < "${JTL_FILE}" 2>/dev/null || echo 1)
      local NEW_SAMPLES=$((TOTAL_LINES - PREV_LINES))

      if (( TOTAL_LINES > 1 )); then
        # Compute live metrics from the JTL (CSV format)
        local STATS
        STATS=$(awk -F',' '
        NR > 1 && $3 !~ /^[0-9]+$/ && $3 != "" {
          total++
          elapsed += $2
          if ($8 == "false") errors++
          if ($2+0 > max) max = $2+0
          if (min == 0 || $2+0 < min) min = $2+0
          # Track active threads from last line
          threads = $12+0
        }
        END {
          if (total > 0) {
            avg = elapsed / total
            err_pct = (errors / total) * 100
            # Estimate time window from first/last timestamp
            printf "Samples: %-7d | Avg: %-6.0f ms | Min: %-5.0f | Max: %-5.0f | Err: %.1f%% (%d) | Threads: %d\n",
              total, avg, min, max, err_pct, errors, threads
          }
        }' "${JTL_FILE}" 2>/dev/null)

        # Compute TPS from last 5 seconds of data
        local NOW_MS
        NOW_MS=$(date +%s)000
        local TPS
        TPS=$(awk -F',' -v now="${NOW_MS}" '
        NR > 1 && $3 !~ /^[0-9]+$/ && $3 != "" {
          if (($1+0) > (now - 5000)) recent++
        }
        END { if (recent > 0) printf "%.1f", recent/5.0; else print "0.0" }
        ' "${JTL_FILE}" 2>/dev/null)

        if [[ -n "${STATS}" ]]; then
          printf "\r  ⏱  %s | TPS: %s" "${STATS}" "${TPS}"
        fi
      fi

      PREV_LINES=${TOTAL_LINES}
      sleep 5

      # Check if JMeter is still running
      if ! jobs -l 2>/dev/null | grep -q "jmeter" && (( NEW_SAMPLES == 0 )); then
        break
      fi
    done
  ) &
  local MONITOR_PID=$!

  # Run JMeter in non-GUI mode with frequent summariser output
  jmeter -n \
    -t "${JMX_FILE}" \
    -l "${JTL_FILE}" \
    -e -o "${REPORTS_DIR}/" \
    -Jscenario.id="${SCENARIO_ID}" \
    -Jthreads="${THREADS}" \
    -Jrampup="${RAMPUP}" \
    -Jduration="${DURATION}" \
    -Jrampdown="${RAMPDOWN}" \
    -Jsummariser.interval=5 \
    ${EXTRA_ARGS} 2>&1 | while IFS= read -r line; do
      # Format JMeter summariser lines for readability
      if [[ "${line}" == summary* ]]; then
        echo ""
        echo "  📊 ${line}"
      elif [[ "${line}" == *"Starting standalone"* ]]; then
        echo "  🚀 ${line}"
      elif [[ "${line}" == *"Tidying up"* ]]; then
        echo ""
        echo "  🏁 ${line}"
      elif [[ "${line}" == *"end of run"* ]]; then
        echo "  ✅ ${line}"
      fi
    done

  # Stop live monitor
  kill "${MONITOR_PID}" 2>/dev/null || true
  wait "${MONITOR_PID}" 2>/dev/null || true

  echo ""
  echo "  ────────────────────────────────────────────────────────────────────"

  # Print final summary from JTL
  echo ""
  echo "  📈 FINAL RESULTS — ${SCENARIO_ID}"
  echo "  ────────────────────────────────────────────────────────────────────"
  awk -F',' '
  NR > 1 && $3 !~ /^[0-9]+$/ && $3 != "" {
    label = $3
    count[label]++
    total_count++
    elapsed[label] += $2
    total_elapsed += $2
    if ($8 == "false") { errors[label]++; total_errors++ }
    if ($2+0 > max[label]) max[label] = $2+0
    if (min[label] == 0 || $2+0 < min[label]) min[label] = $2+0
    if ($2+0 > total_max) total_max = $2+0
    if (total_min == 0 || $2+0 < total_min) total_min = $2+0
    # Store individual times for P90/P95 (sampled)
  }
  END {
    printf "  %-35s %7s %7s %7s %7s %8s\n", "Label", "Count", "Avg(ms)", "Min", "Max", "Err%"
    printf "  %-35s %7s %7s %7s %7s %8s\n", "-----------------------------------", "-------", "-------", "-------", "-------", "--------"
    for (l in count) {
      if (l ~ /^TX_/) continue  # Skip transaction wrappers
      avg = elapsed[l] / count[l]
      err_pct = (errors[l]+0) / count[l] * 100
      printf "  %-35s %7d %7.0f %7.0f %7.0f %7.1f%%\n", l, count[l], avg, min[l], max[l], err_pct
    }
    avg_total = total_elapsed / total_count
    err_total = (total_errors+0) / total_count * 100
    printf "  %-35s %7s %7s %7s %7s %8s\n", "-----------------------------------", "-------", "-------", "-------", "-------", "--------"
    printf "  %-35s %7d %7.0f %7.0f %7.0f %7.1f%%\n", "TOTAL", total_count, avg_total, total_min, total_max, err_total
  }' "${JTL_FILE}"

  echo ""
  echo "  Results: ${RESULTS_DIR}/results.jtl"
  echo "  Report:  ${REPORTS_DIR}/index.html"
  echo "  ${SCENARIO_ID} — DONE"
  echo ""
}

# Main
SCENARIO="${1:-all}"

if [[ "${SCENARIO}" == "all" ]]; then
  for s in TC-PERF-01 TC-PERF-02 TC-PERF-03; do
    run_scenario "${s}"
  done
  echo "All scenarios completed."
else
  run_scenario "${SCENARIO}"
fi
