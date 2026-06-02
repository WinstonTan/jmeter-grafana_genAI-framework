#!/usr/bin/env bash
# ============================================================
# Capture a Grafana dashboard record for a completed test run.
# ============================================================
# Usage:
#   ./scripts/grafana-snapshot.sh TC-PERF-01 [path/to/results.jtl]
#
# Outputs (in results/<SCENARIO_ID>/):
#   grafana-url_<TIMESTAMP>.txt   — absolute-time dashboard URL
#   metrics-summary_<TIMESTAMP>.csv — key metrics from InfluxDB
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_DIR}"

SCENARIO_ID="${1:?Usage: $0 <SCENARIO_ID> [path/to/results.jtl]}"
JTL_OVERRIDE="${2:-}"

RESULTS_DIR="results/${SCENARIO_ID}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
mkdir -p "${RESULTS_DIR}"

# ── Find JTL file ─────────────────────────────────────────────
if [ -n "${JTL_OVERRIDE}" ] && [ -f "${JTL_OVERRIDE}" ]; then
  JTL_FILE="${JTL_OVERRIDE}"
else
  JTL_FILE=$(ls -t "${RESULTS_DIR}"/results*.jtl 2>/dev/null | head -1 || true)
fi

# ── Extract absolute time range from JTL ──────────────────────
if [ -n "${JTL_FILE}" ] && [ -f "${JTL_FILE}" ] && [ "$(wc -l < "${JTL_FILE}")" -gt 1 ]; then
  # JTL CSV: timeStamp is column 1 (epoch ms)
  START_MS=$(awk -F, 'NR==2{print $1; exit}' "${JTL_FILE}")
  END_MS=$(awk -F, 'NR>1{last=$1} END{print last+30000}' "${JTL_FILE}")
  echo "Time range from JTL: $(date -r $((START_MS/1000)) '+%H:%M:%S') → $(date -r $((END_MS/1000)) '+%H:%M:%S')"
else
  # Fallback: use JMX-derived duration counting back from now
  case "${SCENARIO_ID}" in
    TC-PERF-01) JMX_FILE="test-plans/TC-PERF-01_baseline_50users.jmx" ;;
    TC-PERF-02) JMX_FILE="test-plans/TC-PERF-02_load_100users.jmx" ;;
    TC-PERF-03) JMX_FILE="test-plans/TC-PERF-03_spike_100users.jmx" ;;
    *) JMX_FILE="" ;;
  esac
  DURATION_SECS=360
  if [ -n "${JMX_FILE}" ] && [ -f "${JMX_FILE}" ]; then
    DURATION_SECS=$(python3 - "${JMX_FILE}" <<'PYEOF'
import sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
max_end = 0
for tg in tree.getroot().iter('kg.apc.jmeter.threads.UltimateThreadGroup'):
    data = tg.find('.//collectionProp[@name="ultimatethreadgroupdata"]')
    if data is None: continue
    for row in data:
        vals = [int(sp.text) for sp in row.findall('stringProp') if sp.text and sp.text.isdigit()]
        if len(vals) >= 5:
            end = vals[1] + vals[2] + vals[3] + vals[4]
            max_end = max(max_end, end)
print(max_end if max_end > 0 else 360)
PYEOF
    )
    echo "No JTL found — using JMX-derived duration: ${DURATION_SECS}s"
  fi
  END_MS=$(date +%s000)
  START_MS=$(( END_MS - DURATION_SECS * 1000 ))
fi

# ── Generate absolute-time Grafana URL ────────────────────────
URL_FILE="${RESULTS_DIR}/grafana-url_${TIMESTAMP}.txt"
GRAFANA_URL="http://localhost:3000/d/jmeter-live?orgId=1&from=${START_MS}&to=${END_MS}"
echo "${GRAFANA_URL}" > "${URL_FILE}"
echo "✓ Dashboard URL: ${GRAFANA_URL}"
echo "  Saved to: ${URL_FILE}"

# ── Export metrics summary from InfluxDB ──────────────────────
SUMMARY_FILE="${RESULTS_DIR}/metrics-summary_${TIMESTAMP}.csv"
if docker exec influxdb influx -database jmeter -format csv \
  -execute "SELECT last(avg) as avg_ms, last(\"pct90.0\") as p90_ms, last(\"pct99.0\") as p99_ms, last(count) as samples, last(countError) as errors FROM jmeter WHERE application='petstore-${SCENARIO_ID}' GROUP BY transaction" \
  > "${SUMMARY_FILE}" 2>/dev/null && [ -s "${SUMMARY_FILE}" ]; then
  echo "✓ Metrics summary: ${SUMMARY_FILE}"
else
  echo "  ⚠  No InfluxDB data found for petstore-${SCENARIO_ID} — is InfluxDB running?"
  rm -f "${SUMMARY_FILE}"
fi

# ── Expert Analysis ────────────────────────────────────────────
if [ -f "${SUMMARY_FILE}" ]; then
  echo ""
  python3 "${SCRIPT_DIR}/analyze-results.py" \
    "${SCENARIO_ID}" \
    "${SUMMARY_FILE}" \
    "${JTL_FILE:-}" || true
fi
