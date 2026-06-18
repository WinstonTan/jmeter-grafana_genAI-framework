#!/usr/bin/env bash
# Minimal wizard to scaffold layered SUT configuration files.

set -euo pipefail

print_usage() {
  cat <<'EOF'
Usage:
  ./scripts/sut-onboard.sh
  ./scripts/sut-onboard.sh [options]
  ./scripts/sut-onboard.sh --help

Options:
  --sut-id <id>
  --display-name <name>
  --base-url <url>
  --openapi <url-or-path>
  --auth <type>
  --include-tags <tag1,tag2>
  --exclude-paths </foo,/bar>
  --create-scenarios
  --skip-scenarios
  --skip-preflight
  --force

Before you run the wizard, have these ready:
  - A short SUT ID, for example: orders-api
  - A display name, for example: Orders API
  - The API base URL
  - An OpenAPI URL or local spec file path
  - The auth type: none, basic, bearer, api_key, chained, or composite

Optional but useful:
  - Which tags or endpoints you want included
  - Which endpoints you want excluded
  - Whether default baseline/load/spike settings are good enough

What the wizard creates:
  - sut-configs/<sut_id>.base.yml
  - sut-configs/<sut_id>.scenarios.yml (optional)
  - sut-configs/<sut_id>.generated.yml

Examples:
  ./scripts/sut-onboard.sh
  ./scripts/sut-onboard.sh --sut-id restful-booker --display-name "Restful-booker" \
    --base-url https://restful-booker.herokuapp.com \
    --openapi /Users/me/booker-swagger.json --auth chained --create-scenarios
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_DIR}"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  print_usage
  exit 0
fi

normalize_auth_type() {
  local raw="${1:-none}"
  raw="$(printf '%s' "${raw}" | tr '[:upper:]' '[:lower:]' | xargs)"
  case "${raw}" in
    ""|none) echo "none" ;;
    basic) echo "basic" ;;
    bearer) echo "bearer" ;;
    api_key|"api key") echo "api_key" ;;
    chained|"basic & bearer"|"basic + bearer"|"basic and bearer"|"basic bearer") echo "chained" ;;
    composite) echo "composite" ;;
    *) echo "${raw}" ;;
  esac
}

trim_whitespace() {
  local value="${1:-}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "${value}"
}

strip_wrapping_quotes() {
  local value
  value="$(trim_whitespace "${1:-}")"

  if (( ${#value} >= 2 )); then
    if [[ "${value:0:1}" == '"' && "${value: -1}" == '"' ]]; then
      value="${value:1:${#value}-2}"
    elif [[ "${value:0:1}" == "'" && "${value: -1}" == "'" ]]; then
      value="${value:1:${#value}-2}"
    fi
  fi

  printf '%s' "${value}"
}

yaml_quote() {
  local value
  value="$(strip_wrapping_quotes "${1:-}")"
  value="${value//\'/\'\'}"
  printf "'%s'" "${value}"
}

prompt_if_empty() {
  local variable_name="$1"
  local prompt_text="$2"
  local default_value="${3:-}"
  local current_value="${!variable_name:-}"

  if [[ -n "${current_value}" ]]; then
    return
  fi

  if [[ -n "${default_value}" ]]; then
    read -rp "${prompt_text} [${default_value}]: " current_value
    current_value="${current_value:-${default_value}}"
  else
    read -rp "${prompt_text}" current_value
  fi

  printf -v "${variable_name}" '%s' "${current_value}"
}

yaml_inline_list() {
  local raw="$1"
  local trimmed
  trimmed="$(printf '%s' "${raw}" | xargs)"
  if [[ -z "${trimmed}" ]]; then
    printf '[]'
    return
  fi

  local old_ifs="$IFS"
  IFS=',' read -r -a items <<< "${trimmed}"
  IFS="$old_ifs"

  local output='['
  local first=true
  local item
  for item in "${items[@]}"; do
    item="$(printf '%s' "${item}" | xargs)"
    [[ -z "${item}" ]] && continue
    if [[ "${first}" == true ]]; then
      first=false
    else
      output+=', '
    fi
    output+="\"${item}\""
  done
  output+=']'
  printf '%s' "${output}"
}

preflight_check() {
  local base_url="$1"
  local openapi_url="$2"

  echo "Running preflight checks..."

  if [[ ! "${base_url}" =~ ^https?:// ]]; then
    echo "ERROR: Base URL must start with http:// or https://"
    exit 1
  fi

  if [[ "${openapi_url}" =~ ^https?:// ]]; then
    if ! curl -fsSL --max-time 15 -o /dev/null "${openapi_url}"; then
      echo "ERROR: OpenAPI URL is unreachable: ${openapi_url}"
      exit 1
    fi
  else
    if [[ ! -f "${openapi_url}" ]]; then
      echo "ERROR: OpenAPI file not found: ${openapi_url}"
      exit 1
    fi
  fi

  if ! curl -fsSL --max-time 15 -o /dev/null "${base_url}"; then
    echo "WARNING: Base URL did not respond successfully during preflight: ${base_url}"
    echo "         Setup will continue because some APIs do not expose a successful root endpoint."
  else
    echo "  Base URL reachable"
  fi

  echo "  OpenAPI source reachable"
}

SUT_ID=""
DISPLAY_NAME=""
BASE_URL=""
OPENAPI_URL=""
AUTH_TYPE="none"
INCLUDE_TAGS=""
EXCLUDE_PATHS=""
CREATE_SCENARIOS=""
SKIP_PREFLIGHT=false
FORCE=false
INTERACTIVE_WIZARD=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sut-id)
      SUT_ID="$2"
      shift 2
      ;;
    --display-name)
      DISPLAY_NAME="$2"
      shift 2
      ;;
    --base-url)
      BASE_URL="$2"
      shift 2
      ;;
    --openapi)
      OPENAPI_URL="$2"
      shift 2
      ;;
    --auth)
      AUTH_TYPE="$2"
      shift 2
      ;;
    --include-tags)
      INCLUDE_TAGS="$2"
      shift 2
      ;;
    --exclude-paths)
      EXCLUDE_PATHS="$2"
      shift 2
      ;;
    --create-scenarios)
      CREATE_SCENARIOS="Y"
      shift
      ;;
    --skip-scenarios)
      CREATE_SCENARIOS="N"
      shift
      ;;
    --skip-preflight)
      SKIP_PREFLIGHT=true
      shift
      ;;
    --force)
      FORCE=true
      shift
      ;;
    --help|-h)
      print_usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument $1"
      print_usage
      exit 1
      ;;
  esac
done

if [[ -z "${SUT_ID}${DISPLAY_NAME}${BASE_URL}${OPENAPI_URL}" ]]; then
  INTERACTIVE_WIZARD=true
  echo "This wizard will ask for your SUT ID, display name, base URL, OpenAPI spec location, and auth type."
  echo "Use './scripts/sut-onboard.sh --help' if you want to review the preparation checklist first."
  echo ""
fi

build_auth_block() {
  local auth_type="$1"
  case "${auth_type}" in
    chained)
      cat <<'EOF'
  auth:
    type: chained
    token_acquisition:
      type: basic
      endpoint: /auth
      method: POST
      username: ${__P(api.username,admin)}
      password: ${__P(api.password,password123)}
      extract:
        from: json
        field: $.token
        variable: token
    request_auth:
      type: bearer
      token_variable: token
EOF
      ;;
    composite)
      cat <<'EOF'
  auth:
    type: composite
    request_auth:
      basic:
        username: ${__P(api.username,admin)}
        password: ${__P(api.password,password123)}
      bearer:
        header: X-Bearer-Token
        token: ${__P(api.token,)}
EOF
      ;;
    basic)
      cat <<'EOF'
  auth:
    type: basic
    username: ${__P(api.username,admin)}
    password: ${__P(api.password,password123)}
EOF
      ;;
    bearer)
      cat <<'EOF'
  auth:
    type: bearer
    token: ${__P(api.token,)}
EOF
      ;;
    api_key)
      cat <<'EOF'
  auth:
    type: api_key
    header: X-API-Key
    value: ${__P(api.key,)}
EOF
      ;;
    *)
      cat <<EOF
  auth:
    type: ${auth_type}
EOF
      ;;
  esac
}

prompt_if_empty SUT_ID "SUT id (example: petstore): "
if [[ -z "${SUT_ID}" ]]; then
  echo "ERROR: SUT id is required"
  exit 1
fi

prompt_if_empty DISPLAY_NAME "Display name: "
prompt_if_empty BASE_URL "Base URL (example: https://api.example.com): "
prompt_if_empty OPENAPI_URL "OpenAPI URL or local spec path: "
prompt_if_empty AUTH_TYPE "Auth type (none/basic/bearer/api_key/chained/composite): " "none"
DISPLAY_NAME="$(strip_wrapping_quotes "${DISPLAY_NAME}")"
BASE_URL="$(strip_wrapping_quotes "${BASE_URL}")"
OPENAPI_URL="$(strip_wrapping_quotes "${OPENAPI_URL}")"
AUTH_TYPE="$(normalize_auth_type "${AUTH_TYPE:-none}")"
AUTH_BLOCK="$(build_auth_block "${AUTH_TYPE}")"
if [[ "${INTERACTIVE_WIZARD}" == true ]]; then
  prompt_if_empty INCLUDE_TAGS "Include tags (comma-separated, blank for all): "
  prompt_if_empty EXCLUDE_PATHS "Exclude paths (comma-separated, blank for none): "
fi
INCLUDE_TAGS="$(strip_wrapping_quotes "${INCLUDE_TAGS}")"
EXCLUDE_PATHS="$(strip_wrapping_quotes "${EXCLUDE_PATHS}")"

BASE_FILE="sut-configs/${SUT_ID}.base.yml"
SCENARIOS_FILE="sut-configs/${SUT_ID}.scenarios.yml"
GENERATED_FILE="sut-configs/${SUT_ID}.generated.yml"

if [[ "${SKIP_PREFLIGHT}" != true ]]; then
  preflight_check "${BASE_URL}" "${OPENAPI_URL}"
  echo ""
fi

if [[ -f "${BASE_FILE}" && "${FORCE}" != true ]]; then
  echo "ERROR: ${BASE_FILE} already exists"
  exit 1
fi

if [[ "${FORCE}" == true ]]; then
  rm -f "${BASE_FILE}" "${GENERATED_FILE}"
  if [[ "${CREATE_SCENARIOS}" == "Y" || -f "${SCENARIOS_FILE}" ]]; then
    rm -f "${SCENARIOS_FILE}"
  fi
fi

cat > "${BASE_FILE}" <<EOF
version: 1
contract:
  type: sut-config-base
  purpose: human-authored onboarding layer (minimal)
sut:
  id: ${SUT_ID}
  display_name: $(yaml_quote "${DISPLAY_NAME}")
  kind: rest-api
  base_url: $(yaml_quote "${BASE_URL}")
  openapi_url: $(yaml_quote "${OPENAPI_URL}")
${AUTH_BLOCK}
endpoint_scope:
  include_tags: $(yaml_inline_list "${INCLUDE_TAGS}")
  exclude_paths: $(yaml_inline_list "${EXCLUDE_PATHS}")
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

if [[ -z "${CREATE_SCENARIOS}" && "${INTERACTIVE_WIZARD}" == true ]]; then
  read -rp "Create starter scenario overrides file? (y/N): " CREATE_SCENARIOS
fi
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
echo "Setup complete."
echo "  Base config:      ${BASE_FILE}"
if [[ -f "${SCENARIOS_FILE}" ]]; then
  echo "  Scenario config:  ${SCENARIOS_FILE}"
fi
echo "  Generated config: ${GENERATED_FILE}"
echo "  Run baseline:     ./scripts/docker-run-tests.sh ${SUT_ID} TC-PERF-01"
