#!/usr/bin/env bash
# Minimal wizard to scaffold layered SUT configuration files.

set -euo pipefail

print_usage() {
  cat <<'EOF'
Usage:
  ./scripts/sut-onboard.sh
  ./scripts/sut-onboard.sh --help

Before you run the wizard, have these ready:
  - A short SUT ID, for example: orders-api
  - A display name, for example: Orders API
  - The API base URL
  - An OpenAPI URL or local spec file path
  - The auth type: none, basic, bearer, or api_key

Optional but useful:
  - Which tags or endpoints you want included
  - Which endpoints you want excluded
  - Whether default baseline/load/spike settings are good enough

What the wizard creates:
  - sut-configs/<sut_id>.base.yml
  - sut-configs/<sut_id>.scenarios.yml (optional)
  - sut-configs/<sut_id>.generated.yml
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_DIR}"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  print_usage
  exit 0
fi

echo "This wizard will ask for your SUT ID, display name, base URL, OpenAPI spec location, and auth type."
echo "Use './scripts/sut-onboard.sh --help' if you want to review the preparation checklist first."
echo ""

read -rp "SUT id (example: petstore): " SUT_ID
if [[ -z "${SUT_ID}" ]]; then
  echo "ERROR: SUT id is required"
  exit 1
fi

read -rp "Display name: " DISPLAY_NAME
read -rp "Base URL (example: https://api.example.com): " BASE_URL
read -rp "OpenAPI URL or local spec path: " OPENAPI_URL
read -rp "Auth type (none/basic/bearer/api_key) [none]: " AUTH_TYPE
AUTH_TYPE="${AUTH_TYPE:-none}"

BASE_FILE="sut-configs/${SUT_ID}.base.yml"
SCENARIOS_FILE="sut-configs/${SUT_ID}.scenarios.yml"
GENERATED_FILE="sut-configs/${SUT_ID}.generated.yml"

if [[ -f "${BASE_FILE}" ]]; then
  echo "ERROR: ${BASE_FILE} already exists"
  exit 1
fi

cat > "${BASE_FILE}" <<EOF
version: 1
contract:
  type: sut-config-base
  purpose: human-authored onboarding layer (minimal)
sut:
  id: ${SUT_ID}
  display_name: ${DISPLAY_NAME}
  kind: rest-api
  base_url: ${BASE_URL}
  openapi_url: ${OPENAPI_URL}
  auth:
    type: ${AUTH_TYPE}
endpoint_scope:
  include_tags: []
  exclude_paths: []
defaults:
  scenario_profiles:
    baseline:
      users: 50
      ramp_up_s: 5
      hold_s: 180
      ramp_down_s: 5
    load:
      users: 100
      ramp_up_s: 10
      hold_s: 180
      ramp_down_s: 100
    spike:
      base_users: 100
      spike_users: 80
      spike_at_s: 90
      spike_hold_s: 30
      ramp_up_s: 10
      hold_s: 180
      ramp_down_s: 100
  think_time_profiles:
    baseline:
      constant_ms: 500
      random_max_ms: 1000
    load:
      constant_ms: 300
      random_max_ms: 700
    spike:
      constant_ms: 300
      random_max_ms: 700
analysis_defaults:
  global_error_pct_default: 1.0
  warn_error_pct_default: 0.5
runner:
  results_dir_template: results/\${SCENARIO_ID}
  report_dir_template: reports/\${SCENARIO_ID}
  jmx_output_template: test-plans/\${scenario.output_file}
EOF

echo "Created ${BASE_FILE}"

read -rp "Create starter scenario overrides file? (y/N): " CREATE_SCENARIOS
if [[ "${CREATE_SCENARIOS}" =~ ^[Yy]$ ]]; then
  if [[ -f "${SCENARIOS_FILE}" ]]; then
    echo "Skipping existing ${SCENARIOS_FILE}"
  else
    cat > "${SCENARIOS_FILE}" <<EOF
version: 1
contract:
  type: sut-config-scenarios
  purpose: optional scenario overrides layer
scenarios:
  TC-PERF-01:
    scenario_key: baseline
    display_name: TC-PERF-01 Baseline
    output_file: TC-PERF-01_baseline_50users.jmx
    objective: Baseline scenario
    thread_group_rows: []
    listeners:
      summary: true
      aggregate: true
      response_times: true
      active_threads: true
      tps: true
      synthesis: true
      response_codes: false
    overrides: {}
  TC-PERF-02:
    scenario_key: load
    display_name: TC-PERF-02 Load
    output_file: TC-PERF-02_load_100users.jmx
    objective: Load scenario
    thread_group_rows: []
    listeners:
      summary: true
      aggregate: true
      response_times: true
      active_threads: true
      tps: true
      synthesis: true
      response_codes: false
    overrides: {}
  TC-PERF-03:
    scenario_key: spike
    display_name: TC-PERF-03 Spike
    output_file: TC-PERF-03_spike_100users.jmx
    objective: Spike scenario
    thread_group_rows: []
    listeners:
      summary: true
      aggregate: true
      response_times: true
      active_threads: true
      tps: true
      synthesis: true
      response_codes: true
    overrides: {}
EOF
    echo "Created ${SCENARIOS_FILE}"
  fi
fi

if [[ -f "${SCENARIOS_FILE}" ]]; then
  ./scripts/sut-config-gen.rb build --sut-id "${SUT_ID}" --base "${BASE_FILE}" --scenarios "${SCENARIOS_FILE}" --output "${GENERATED_FILE}"
else
  ./scripts/sut-config-gen.rb build --sut-id "${SUT_ID}" --base "${BASE_FILE}" --output "${GENERATED_FILE}"
fi

./scripts/jmx-generator.rb "${GENERATED_FILE}"

echo ""
echo "Next steps:"
echo "  1) Edit ${BASE_FILE}"
echo "  2) Optionally edit ${SCENARIOS_FILE}"
echo "  3) Rebuild: ./scripts/sut-config-gen.rb build --sut-id ${SUT_ID}"
echo "  4) Regenerate JMX files: ./scripts/jmx-generator.rb ${GENERATED_FILE}"
echo "  5) Run a scenario: ./scripts/docker-run-tests.sh ${SUT_ID} TC-PERF-01"
