#!/usr/bin/env bash

set -euo pipefail
export MIHOMO_WIFI_SWITCHER_NOW_EPOCH=1786507200

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-layered-circuit.XXXXXX")"
SERVER_PID=""
WATCHER_PID=""
cleanup() {
  if [[ -n "${WATCHER_PID}" ]]; then
    kill "${WATCHER_PID}" 2>/dev/null || true
    wait "${WATCHER_PID}" 2>/dev/null || true
  fi
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  case "${TEMP_DIR}" in
    "${TMPDIR:-/tmp}"/mihomo-wifi-layered-circuit.*) rm -rf -- "${TEMP_DIR}" ;;
  esac
}
trap cleanup EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
socket_path="${TEMP_DIR}/mihomo.sock"
runtime_dir="${TEMP_DIR}/app-data/runtime-output"
adapter_state="${TEMP_DIR}/adapter-state.json"
adapter_path="${TEST_DIR}/fixtures/fake-network-access-adapter.py"

jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${runtime_dir}" \
  --arg socket "${socket_path}" \
  --arg adapter "${adapter_path}" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .network_access={enabled:true,adapter_path:$adapter,command_timeout_seconds:2} | .watch.poll_seconds=0.2 | .watch.settle_seconds=0 | .watch.ready_retry_seconds=0.2 | .watch.failure_cooldown_seconds=0 | .watch.failure_backoff_seconds=[0] | .watch.max_consecutive_failures=2' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

/usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do
  [[ -S "${socket_path}" ]] && break
  sleep 0.2
done
[[ -S "${socket_path}" ]]

# Establish the adapter layer first, then make it inconsistent. The subsequent
# unreadable status must open only the adapter's circuit breaker.
FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" \
  "${REPO_DIR}/bin/mihomo-wifi-switcher" resume-network --live --config "${TEMP_DIR}/config.json" >/dev/null
jq '.consistent=false' "${adapter_state}" >"${adapter_state}.next"
mv "${adapter_state}.next" "${adapter_state}"
apply_count_before="$(jq -r '.apply_count' "${adapter_state}")"

FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" FAKE_NETWORK_ADAPTER_READABLE=0 \
  "${REPO_DIR}/bin/mihomo-wifi-switcher" watch --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null 2>"${TEMP_DIR}/watcher.stderr" &
WATCHER_PID="$!"

circuit_open=false
for _attempt in $(seq 1 30); do
  if [[ -f "${runtime_dir}/operator-mode.json" ]] && jq -e '
    .route_mode == "auto"
    and .network_mode == "manual"
    and (.network_reason | startswith("circuit_breaker:"))
  ' "${runtime_dir}/operator-mode.json" >/dev/null 2>&1; then
    circuit_open=true
    break
  fi
  sleep 0.2
done
[[ "${circuit_open}" == "true" ]]
kill -0 "${WATCHER_PID}"

jq -e '.circuit_open == false and .consecutive_failures == 0' "${runtime_dir}/watch-state.json" >/dev/null
jq -e '.circuit_open == true and .consecutive_failures == 2 and .next_retry_epoch == 0' "${runtime_dir}/network-watch-state.json" >/dev/null
[[ "$(jq -r '.apply_count' "${adapter_state}")" == "${apply_count_before}" ]]
rg -q '"event":"network_access_circuit_breaker_opened"' "${runtime_dir}/events.jsonl"

route_status="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" status --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.route.mode == "auto" and .network_access.mode == "manual" and .truth.actual_branch == "__WIFI_SWITCH_PRIMARY__" and .truth.actual_node == "PRIMARY_NODE"' <<<"${route_status}" >/dev/null

printf '%s\n' "PASS test-layered-circuit-breaker"
