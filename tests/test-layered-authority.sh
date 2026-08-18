#!/usr/bin/env bash

set -euo pipefail
export MIHOMO_WIFI_SWITCHER_NOW_EPOCH=1786507200

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-layered-authority.XXXXXX")"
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
    "${TMPDIR:-/tmp}"/mihomo-wifi-layered-authority.*) rm -rf -- "${TEMP_DIR}" ;;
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
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .network_access={enabled:true,adapter_path:$adapter,command_timeout_seconds:2} | .watch.poll_seconds=0.2 | .watch.settle_seconds=0 | .watch.ready_retry_seconds=0.2 | .watch.ready_timeout_seconds=1 | .watch.failure_cooldown_seconds=0 | .watch.failure_backoff_seconds=[0] | .watch.max_consecutive_failures=5' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

initial="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" status --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.authority.route.mode == "auto" and .network_access.mode == "disabled" and .network_access.configured == true and .network_access.adapter.consistent == false' <<<"${initial}" >/dev/null

mkdir -p "${runtime_dir}"
printf '%s\n' '{"schema":"mihomo-wifi-operator-mode/v1","mode":"manual","reason":"legacy-test"}' >"${runtime_dir}/operator-mode.json"
legacy="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" status --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.authority.route.mode == "manual" and .network_access.mode == "disabled" and .operator.reason == "legacy-test"' <<<"${legacy}" >/dev/null
rm -f -- "${runtime_dir}/operator-mode.json"

one_network="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" apply-network-once --live --config "${TEMP_DIR}/config.json")"
jq -e '.status == "network_applied_once" and .readback == "passed" and .operator.route.mode == "auto" and .operator.network.mode == "disabled" and .apply.after.consistent == true' <<<"${one_network}" >/dev/null

already_consistent_non_actionable="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" FAKE_NETWORK_ADAPTER_ACTIONABLE=0 "${REPO_DIR}/bin/mihomo-wifi-switcher" resume-network --live --config "${TEMP_DIR}/config.json")"
jq -e '.status == "network_resumed" and .readback == "passed" and .operator.route.mode == "auto" and .operator.network.mode == "auto" and .apply.status == "already_consistent" and .apply.before.actionable == false' <<<"${already_consistent_non_actionable}" >/dev/null

paused_route="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-control" pause-route --reason test-layered --config "${TEMP_DIR}/config.json")"
jq -e '.status == "route_paused" and .route.mode == "manual" and .operator.network.mode == "auto"' <<<"${paused_route}" >/dev/null

/usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do
  [[ -S "${socket_path}" ]] && break
  sleep 0.2
done
[[ -S "${socket_path}" ]]

one_route="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" apply-route-once --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.status == "route_applied_once" and .readback == "passed" and .operator.route.mode == "manual" and .apply.selected_branch == "__WIFI_SWITCH_PRIMARY__"' <<<"${one_route}" >/dev/null

kill "${SERVER_PID}"
wait "${SERVER_PID}" 2>/dev/null || true
SERVER_PID=""

jq '.consistent=false' "${adapter_state}" >"${adapter_state}.next"
mv "${adapter_state}.next" "${adapter_state}"
resumed_network="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-control" resume-network --live --reason test-layered --config "${TEMP_DIR}/config.json")"
jq -e '.status == "network_resumed" and .readback == "passed" and .operator.route.mode == "manual" and .operator.network.mode == "auto" and .apply.after.consistent == true' <<<"${resumed_network}" >/dev/null

jq '.consistent=false' "${adapter_state}" >"${adapter_state}.next"
mv "${adapter_state}.next" "${adapter_state}"
FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" watch --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null 2>"${TEMP_DIR}/watcher.stderr" &
WATCHER_PID="$!"

reconciled=false
for _attempt in $(seq 1 40); do
  if [[ "$(jq -r '.consistent' "${adapter_state}")" == "true" ]] && rg -q '"event":"network_access_reconciled"' "${runtime_dir}/events.jsonl"; then
    reconciled=true
    break
  fi
  sleep 0.2
done
[[ "${reconciled}" == "true" ]]
kill -0 "${WATCHER_PID}"

kill "${WATCHER_PID}"
wait "${WATCHER_PID}" 2>/dev/null || true
WATCHER_PID=""

jq '.consistent=false' "${adapter_state}" >"${adapter_state}.next"
mv "${adapter_state}.next" "${adapter_state}"
apply_count_before="$(jq -r '.apply_count' "${adapter_state}")"
FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" FAKE_NETWORK_ADAPTER_READABLE=0 "${REPO_DIR}/bin/mihomo-wifi-switcher" watch --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null 2>"${TEMP_DIR}/unreadable-watcher.stderr" &
WATCHER_PID="$!"

unreadable_seen=false
for _attempt in $(seq 1 40); do
  if rg -q '"event":"network_access_reconcile_failed"' "${runtime_dir}/events.jsonl"; then
    unreadable_seen=true
    break
  fi
  sleep 0.2
done
[[ "${unreadable_seen}" == "true" ]]
[[ "$(jq -r '.apply_count' "${adapter_state}")" == "${apply_count_before}" ]]
kill -0 "${WATCHER_PID}"
jq -e '.route_mode == "manual" and .network_mode == "auto"' "${runtime_dir}/operator-mode.json" >/dev/null

kill "${WATCHER_PID}"
wait "${WATCHER_PID}" 2>/dev/null || true
WATCHER_PID=""

if global_route_partial="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" "${REPO_DIR}/bin/mihomo-wifi-switcher" resume --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"; then
  printf '%s\n' "expected global route partial resume to return nonzero" >&2
  exit 1
fi
jq -e '.status == "resume_partial" and .readback == "partial" and .failed_layers == ["route"] and .operator.route.mode == "manual" and .operator.network.mode == "auto" and .network.status == "network_resumed" and .route.status == "route_resume_failed"' <<<"${global_route_partial}" >/dev/null

/usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do
  [[ -S "${socket_path}" ]] && break
  sleep 0.2
done
[[ -S "${socket_path}" ]]

if global_network_partial="$(FAKE_NETWORK_ADAPTER_STATE="${adapter_state}" FAKE_NETWORK_ADAPTER_READABLE=0 "${REPO_DIR}/bin/mihomo-wifi-switcher" resume --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"; then
  printf '%s\n' "expected global network partial resume to return nonzero" >&2
  exit 1
fi
jq -e '.status == "resume_partial" and .readback == "partial" and .failed_layers == ["network_access"] and .operator.route.mode == "auto" and .operator.network.mode == "manual" and .route.status == "route_resumed" and .apply.selected_branch == "__WIFI_SWITCH_PRIMARY__" and .network.status == "network_resume_failed"' <<<"${global_network_partial}" >/dev/null

printf '%s\n' "PASS test-layered-authority"
