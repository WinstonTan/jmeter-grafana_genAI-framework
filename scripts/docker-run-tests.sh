#!/usr/bin/env bash
# ============================================================
# Docker-based JMeter Performance Test Runner
# ============================================================
# Usage:
#   ./scripts/docker-run-tests.sh [SCENARIO_ID]
#   ./scripts/docker-run-tests.sh <SUT_ID> <SCENARIO_ID>
#
# Examples:
#   ./scripts/docker-run-tests.sh TC-PERF-01            # Legacy petstore baseline test
#   ./scripts/docker-run-tests.sh TC-PERF-02            # Legacy petstore load test
#   ./scripts/docker-run-tests.sh petstore TC-PERF-03   # Explicit petstore spike test
#   ./scripts/docker-run-tests.sh orders-api TC-PERF-01 # Generated SUT baseline test
#
# Prerequisites:
#   Docker and Docker Compose must be installed and running.
#
# Grafana dashboard:  http://localhost:3000  (admin/admin)
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_DIR}"

print_usage() {
  cat <<'EOF'
Usage:
  ./scripts/docker-run-tests.sh [SCENARIO_ID]
  ./scripts/docker-run-tests.sh <SUT_ID> <SCENARIO_ID>

Examples:
  ./scripts/docker-run-tests.sh TC-PERF-01
  ./scripts/docker-run-tests.sh petstore TC-PERF-02
  ./scripts/docker-run-tests.sh orders-api TC-PERF-03
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  print_usage
  exit 0
fi

if [[ $# -gt 2 ]]; then
  print_usage
  exit 1
fi

if [[ $# -eq 2 ]]; then
  SUT_ID="$1"
  SCENARIO_ID="$2"
else
  SUT_ID="petstore"
  SCENARIO_ID="${1:-TC-PERF-01}"
fi

CONFIG_FILE="sut-configs/${SUT_ID}.generated.yml"
ANALYZER_CONFIG=""

if [[ -f "${CONFIG_FILE}" ]]; then
  CONFIG_VALUES="$(ruby -ryaml -e '
config = YAML.safe_load(File.read(ARGV[0]), permitted_classes: [], aliases: false)
scenario_id = ARGV[1]
scenario = config.dig("runtime", "scenarios", scenario_id)
abort("Missing scenario #{scenario_id} in #{ARGV[0]}") if scenario.nil?
template_values = {
  "${SCENARIO_ID}" => scenario_id,
  "${sut.id}" => config.dig("sut", "id").to_s,
  "${scenario.output_file}" => scenario.fetch("output_file")
}
substitute = lambda do |value|
  template_values.reduce(value.to_s) { |memo, (key, replacement)| memo.gsub(key, replacement) }
end
jmx_file = File.join("test-plans", scenario.fetch("output_file"))
results_dir = substitute.call(config.dig("runner", "results_dir_template") || "results/${SCENARIO_ID}")
application = substitute.call(config.dig("runtime", "backend_listener", "arguments", "application") || "#{config.dig("sut", "id")}-#{scenario_id}")
print [jmx_file, results_dir, application].join("|")
' "${CONFIG_FILE}" "${SCENARIO_ID}")"
  IFS='|' read -r JMX_FILE RESULTS_DIR APPLICATION_TAG <<< "${CONFIG_VALUES}"
  ANALYZER_CONFIG="${CONFIG_FILE}"
else
  if [[ "${SUT_ID}" != "petstore" ]]; then
    echo "ERROR: Missing generated config ${CONFIG_FILE}. Run ./scripts/sut-config-gen.rb build --sut-id ${SUT_ID} and ./scripts/jmx-generator.rb ${CONFIG_FILE} first."
    exit 1
  fi

  case "${SCENARIO_ID}" in
    TC-PERF-01) JMX_FILE="test-plans/TC-PERF-01_baseline_50users.jmx" ;;
    TC-PERF-02) JMX_FILE="test-plans/TC-PERF-02_load_100users.jmx" ;;
    TC-PERF-03) JMX_FILE="test-plans/TC-PERF-03_spike_100users.jmx" ;;
    *)
      echo "ERROR: Unknown scenario '${SCENARIO_ID}'. Use TC-PERF-01, TC-PERF-02, or TC-PERF-03."
      exit 1
      ;;
  esac

  RESULTS_DIR="results/${SCENARIO_ID}"
  APPLICATION_TAG="petstore-${SCENARIO_ID}"
fi

if [[ ! -f "${JMX_FILE}" ]]; then
  echo "ERROR: Missing JMX file ${JMX_FILE}. Generate it with ./scripts/jmx-generator.rb ${CONFIG_FILE}"
  exit 1
fi

TIMESTAMP=$(date +%Y%m%d_%H%M%S)
JTL_FILE="${RESULTS_DIR}/results_${TIMESTAMP}.jtl"

# ── Step 1: Start InfluxDB + Grafana ──────────────────────────
echo "═══════════════════════════════════════════════════════════"
echo "  Starting InfluxDB + Grafana..."
echo "═══════════════════════════════════════════════════════════"
docker compose up -d influxdb grafana

echo ""
echo "  Waiting for services to be healthy..."
sleep 5

# Verify InfluxDB is up
until docker compose exec -T influxdb influx -execute "SHOW DATABASES" 2>/dev/null | grep -q jmeter; do
  echo "  Waiting for InfluxDB..."
  sleep 2
done
echo "  ✓ InfluxDB is ready (database: jmeter)"

# Verify Grafana is up
until curl -sf http://localhost:3000/api/health > /dev/null 2>&1; do
  echo "  Waiting for Grafana..."
  sleep 2
done
echo "  ✓ Grafana is ready"

echo ""
echo "═══════════════════════════════════════════════════════════"
echo "  Open Grafana dashboard:  http://localhost:3000"
echo "  Login: admin / admin"
echo "  Dashboard: JMeter Live Test Dashboard"
echo "═══════════════════════════════════════════════════════════"
echo ""

# ── Step 2: Create results directory ──────────────────────────
mkdir -p "${RESULTS_DIR}"

# ── Step 3: Run JMeter in Docker ──────────────────────────────
echo "  Running ${SCENARIO_ID} via Docker..."
echo "  JMX: ${JMX_FILE}"
echo "  JTL: ${JTL_FILE}"
echo ""

docker compose run --rm \
  -e JVM_ARGS="-Xms512m -Xmx1g" \
  jmeter \
  jmeter -n \
    -t "${JMX_FILE}" \
    -l "${JTL_FILE}" \
    -Jinfluxdb.host=influxdb \
    -JSCENARIO_ID="${SCENARIO_ID}" \
    -j "${RESULTS_DIR}/jmeter_${TIMESTAMP}.log"

echo ""
echo "═══════════════════════════════════════════════════════════"
echo "  Test completed!"
echo "  Results: ${JTL_FILE}"
echo "  Log:     ${RESULTS_DIR}/jmeter_${TIMESTAMP}.log"
echo ""

# ── Step 4: Capture dashboard record ─────────────────────────
echo "  Capturing dashboard record..."

# Extract absolute time range from the JTL file
START_MS=$(awk -F, 'NR==2{print $1; exit}' "${JTL_FILE}" 2>/dev/null || echo "")
END_MS=$(awk -F, 'NR>1{last=$1} END{print last+30000}' "${JTL_FILE}" 2>/dev/null || echo "")

if [ -n "${START_MS}" ] && [ -n "${END_MS}" ]; then
  # Absolute-time Grafana URL — opens exact test window
  URL_FILE="${RESULTS_DIR}/grafana-url_${TIMESTAMP}.txt"
  GRAFANA_URL="http://localhost:3000/d/jmeter-live?orgId=1&from=${START_MS}&to=${END_MS}"
  echo "${GRAFANA_URL}" > "${URL_FILE}"
  echo "  ✓ Dashboard URL: ${GRAFANA_URL}"
else
  echo "  ⚠  Could not extract timestamps from JTL — skipping URL."
fi

# Export metrics summary from InfluxDB
SUMMARY_FILE="${RESULTS_DIR}/metrics-summary_${TIMESTAMP}.csv"
if docker exec influxdb influx -database jmeter -format csv \
  -execute "SELECT last(avg) as avg_ms, last(\"pct90.0\") as p90_ms, last(\"pct99.0\") as p99_ms, last(count) as samples, last(countError) as errors FROM jmeter WHERE application='${APPLICATION_TAG}' GROUP BY transaction" \
  > "${SUMMARY_FILE}" 2>/dev/null && [ -s "${SUMMARY_FILE}" ]; then
  echo "  ✓ Metrics summary: ${SUMMARY_FILE}"
else
  echo "  ⚠  No InfluxDB data — metrics summary skipped."
  rm -f "${SUMMARY_FILE}"
fi

# ── Step 5: Expert Analysis ───────────────────────────────────
if [ -f "${SUMMARY_FILE}" ]; then
  echo ""
  echo "═══════════════════════════════════════════════════════════"
  echo "  EXPERT PERFORMANCE ANALYSIS"
  echo "═══════════════════════════════════════════════════════════"
  ANALYZE_ARGS=(
    "${SCENARIO_ID}"
    "${SUMMARY_FILE}"
    "${JTL_FILE}"
  )
  if [[ -n "${ANALYZER_CONFIG}" ]]; then
    ANALYZE_ARGS+=("${ANALYZER_CONFIG}")
  fi
  python3 "${SCRIPT_DIR}/analyze-results.py" "${ANALYZE_ARGS[@]}" || true
fi

echo ""
echo "  Grafana dashboard stays live at http://localhost:3000"
echo "  To stop infrastructure:  docker compose down"
echo "═══════════════════════════════════════════════════════════"
