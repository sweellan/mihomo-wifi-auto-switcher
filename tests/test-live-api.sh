#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-live-api.XXXXXX")"
SERVER_PID=""
cleanup() {
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  case "${TEMP_DIR}" in
    "${TMPDIR:-/tmp}"/mihomo-wifi-live-api.*) rm -rf -- "${TEMP_DIR}" ;;
  esac
}
trap cleanup EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
socket_path="${TEMP_DIR}/mihomo.sock"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${TEMP_DIR}/app-data/runtime-output" \
  --arg socket "${socket_path}" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .watch.ready_timeout_seconds=5' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

/usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do
  [[ -S "${socket_path}" ]] && break
  sleep 0.2
done
[[ -S "${socket_path}" ]]

primary="$(${REPO_DIR}/bin/mihomo-wifi-switcher apply --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.status == "applied" and .network_class == "primary" and .selected_branch == "__WIFI_SWITCH_PRIMARY__" and .selected_node == "PRIMARY_NODE" and .readback == "passed"' <<<"${primary}" >/dev/null

fallback="$(${REPO_DIR}/bin/mihomo-wifi-switcher apply --live --ssid PUBLIC_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.status == "applied" and .network_class == "other" and .selected_branch == "__WIFI_SWITCH_FALLBACK__" and .selected_node == "WIFI-SWITCH::FALLBACK_US_1" and .delay_probe.delay_ms == 25' <<<"${fallback}" >/dev/null

status="$(${REPO_DIR}/bin/mihomo-wifi-switcher status --ssid PUBLIC_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.mihomo_ready == true and .wrapper_loaded == true and .selected_branch == "__WIFI_SWITCH_FALLBACK__"' <<<"${status}" >/dev/null

health="$(${REPO_DIR}/bin/mihomo-wifi-switcher health --ssid PUBLIC_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.healthy == true and .actual_branch == "__WIFI_SWITCH_FALLBACK__" and .delay_probe.delay_ms == 25' <<<"${health}" >/dev/null

rollback="$(${REPO_DIR}/bin/mihomo-wifi-switcher rollback --live --config "${TEMP_DIR}/config.json")"
jq -e '.status == "rolled_back" and .original_config_loaded == true and .selector_readback == "passed"' <<<"${rollback}" >/dev/null

printf '%s\n' "PASS test-live-api"
