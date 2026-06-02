#!/usr/bin/env bash
# ============================================================
# Smart local setup for the JMeter + Docker demo stack
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DOCKER_CONTEXT_DIR="${PROJECT_DIR}/docker/jmeter/jmeter"
FORCE_COPY=false
FORCE_BUILD=false
SKIP_SMOKE=false

print_usage() {
  cat <<'EOF'
Usage:
  ./scripts/setup.sh [options]

Options:
  --force-copy    Re-copy local JMeter into the Docker build context.
  --force-build   Rebuild the JMeter Docker image even if it already exists.
  --skip-smoke    Skip the InfluxDB/Grafana smoke check.
  --help          Show this help message.

What this script does:
  1. Validates Docker and Docker Compose v2.
  2. Detects a local JMeter installation.
  3. Copies JMeter into docker/jmeter/jmeter/.
  4. Builds the Docker image used by the test runner.
  5. Optionally smoke-checks InfluxDB and Grafana.

What you still need to provide:
  - Docker Desktop or Docker Engine with Compose v2
  - A local Apache JMeter 5.6+ installation
EOF
}

log_section() {
  printf '\n%s\n' '============================================================'
  printf '  %s\n' "$1"
  printf '%s\n' '============================================================'
}

require_command() {
  local name="$1"
  local hint="$2"

  if ! command -v "${name}" >/dev/null 2>&1; then
    echo "ERROR: '${name}' is required. ${hint}"
    exit 1
  fi
}

check_docker() {
  require_command docker "Install Docker Desktop 4.x+ or a compatible Docker Engine."

  if ! docker compose version >/dev/null 2>&1; then
    echo "ERROR: Docker Compose v2 is required. 'docker compose version' failed."
    exit 1
  fi

  if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker daemon is not running. Start Docker Desktop and retry."
    exit 1
  fi
}

find_jmeter_home() {
  if [[ -n "${JMETER_HOME:-}" && -x "${JMETER_HOME}/bin/jmeter" ]]; then
    printf '%s\n' "${JMETER_HOME}"
    return 0
  fi

  if [[ -n "${JMETER_SOURCE_DIR:-}" && -x "${JMETER_SOURCE_DIR}/bin/jmeter" ]]; then
    printf '%s\n' "${JMETER_SOURCE_DIR}"
    return 0
  fi

  if command -v jmeter >/dev/null 2>&1; then
    local jmeter_bin
    jmeter_bin="$(command -v jmeter)"
    local candidate
    candidate="$(cd "$(dirname "${jmeter_bin}")/.." && pwd)"
    if [[ -x "${candidate}/bin/jmeter" ]]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  fi

  local candidates=(
    /opt/homebrew/opt/jmeter/libexec
    /usr/local/opt/jmeter/libexec
    /opt/homebrew/Cellar/jmeter/*/libexec
    /usr/local/Cellar/jmeter/*/libexec
    "$HOME/apache-jmeter"*
  )

  local path
  for path in "${candidates[@]}"; do
    if [[ -x "${path}/bin/jmeter" ]]; then
      printf '%s\n' "${path}"
      return 0
    fi
  done

  return 1
}

copy_jmeter() {
  local source_dir="$1"

  if [[ -d "${DOCKER_CONTEXT_DIR}" && "${FORCE_COPY}" == false ]]; then
    echo "Using existing Docker JMeter context at ${DOCKER_CONTEXT_DIR}"
    return 0
  fi

  rm -rf "${DOCKER_CONTEXT_DIR}"
  mkdir -p "${DOCKER_CONTEXT_DIR}"
  cp -R "${source_dir}/." "${DOCKER_CONTEXT_DIR}/"
  echo "Copied local JMeter from ${source_dir}"
}

image_exists() {
  local image_id
  image_id="$(cd "${PROJECT_DIR}" && docker compose images -q jmeter 2>/dev/null || true)"
  [[ -n "${image_id}" ]]
}

build_image() {
  if image_exists && [[ "${FORCE_BUILD}" == false ]]; then
    echo "Docker image for service 'jmeter' already exists. Skipping build."
    return 0
  fi

  (cd "${PROJECT_DIR}" && docker compose build jmeter)
}

wait_for_influxdb() {
  local attempts=30
  while (( attempts > 0 )); do
    if (cd "${PROJECT_DIR}" && docker compose exec -T influxdb influx -execute "SHOW DATABASES" 2>/dev/null | grep -q jmeter); then
      return 0
    fi
    attempts=$((attempts - 1))
    sleep 2
  done
  return 1
}

wait_for_grafana() {
  local attempts=30
  while (( attempts > 0 )); do
    if curl -sf http://localhost:3000/api/health >/dev/null 2>&1; then
      return 0
    fi
    attempts=$((attempts - 1))
    sleep 2
  done
  return 1
}

smoke_check() {
  log_section "Smoke checking InfluxDB + Grafana"
  require_command curl "curl is used to verify Grafana health."

  (cd "${PROJECT_DIR}" && docker compose up -d influxdb grafana)

  if ! wait_for_influxdb; then
    echo "ERROR: InfluxDB did not become ready in time."
    exit 1
  fi
  echo "InfluxDB is ready"

  if ! wait_for_grafana; then
    echo "ERROR: Grafana did not become ready in time."
    exit 1
  fi
  echo "Grafana is ready at http://localhost:3000"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force-copy)
      FORCE_COPY=true
      ;;
    --force-build)
      FORCE_BUILD=true
      ;;
    --skip-smoke)
      SKIP_SMOKE=true
      ;;
    --help|-h)
      print_usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option '$1'"
      print_usage
      exit 1
      ;;
  esac
  shift
done

log_section "Checking local prerequisites"
check_docker

echo "Docker is available"
echo "Docker Compose v2 is available"

echo "Searching for local JMeter installation..."
JMETER_HOME_DETECTED="$(find_jmeter_home || true)"
if [[ -z "${JMETER_HOME_DETECTED}" ]]; then
  echo "ERROR: Could not find a local JMeter installation."
  echo "Install Apache JMeter 5.6+ or set JMETER_HOME to the directory containing bin/jmeter."
  exit 1
fi

echo "Using local JMeter at ${JMETER_HOME_DETECTED}"

log_section "Preparing Docker build context"
copy_jmeter "${JMETER_HOME_DETECTED}"

log_section "Building test runner image"
build_image

if [[ "${SKIP_SMOKE}" == false ]]; then
  smoke_check
fi

log_section "Setup complete"
echo "Next steps:"
echo "  1) Try the demo: ./scripts/docker-run-tests.sh TC-PERF-01"
echo "  2) Onboard your own API: ./scripts/sut-onboard.sh"
