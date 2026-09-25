#!/usr/bin/env bash

set -euo pipefail
export MIHOMO_WIFI_SWITCHER_NOW_EPOCH=1786507200

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-operator.XXXXXX")"
SERVER_PID=""
cleanup() {
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  case "${TEMP_DIR}" in
    "${TMPDIR:-/tmp}"/mihomo-wifi-operator.*) rm -rf -- "${TEMP_DIR}" ;;
  esac
}
trap cleanup EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
socket_path="${TEMP_DIR}/mihomo.sock"
runtime_dir="${TEMP_DIR}/app-data/runtime-output"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${runtime_dir}" \
  --arg socket "${socket_path}" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .watch.ready_retry_seconds=1 | .watch.ready_timeout_seconds=1' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

/usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do
  [[ -S "${socket_path}" ]] && break
  sleep 0.2
done
[[ -S "${socket_path}" ]]

"${REPO_DIR}/bin/mihomo-wifi-switcher" apply --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null

paused="$(${REPO_DIR}/bin/mihomo-wifi-switcher pause --reason test-operator --config "${TEMP_DIR}/config.json")"
jq -e '.status == "paused" and .readback == "passed" and .operator.mode == "manual" and .operator.manual_control == true' <<<"${paused}" >/dev/null

if "${REPO_DIR}/bin/mihomo-wifi-switcher" apply --live --ssid PUBLIC_WIFI --config "${TEMP_DIR}/config.json" >"${TEMP_DIR}/manual.stdout" 2>"${TEMP_DIR}/manual.stderr"; then
  printf '%s\n' "expected apply to be rejected during manual hold" >&2
  exit 1
fi
rg -q '"error":"manual_hold"' "${TEMP_DIR}/manual.stderr"

status="$(${REPO_DIR}/bin/mihomo-wifi-switcher status --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.operator.mode == "manual" and .truth.source == "mihomo_unix_socket_api" and .truth.actual_branch == "__WIFI_SWITCH_PRIMARY__" and .truth.actual_node == "PRIMARY_NODE" and .truth.confidence == "high" and .truth.active_connections.readable == true and .truth.active_connections.through_selected_node == 1' <<<"${status}" >/dev/null

resumed="$(${REPO_DIR}/bin/mihomo-wifi-switcher resume --live --reason test-operator --ssid PUBLIC_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.status == "resumed" and .readback == "passed" and .operator.mode == "auto" and .apply.selected_branch == "__WIFI_SWITCH_B_US__" and .apply.provider_id == "provider_b"' <<<"${resumed}" >/dev/null

"${REPO_DIR}/bin/mihomo-wifi-switcher" pause --reason test-failed-resume --config "${TEMP_DIR}/config.json" >/dev/null
kill "${SERVER_PID}"
wait "${SERVER_PID}" 2>/dev/null || true
SERVER_PID=""
if "${REPO_DIR}/bin/mihomo-wifi-switcher" resume --live --reason test-failed-resume --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null 2>"${TEMP_DIR}/resume.stderr"; then
  printf '%s\n' "expected resume to fail when Mihomo is unavailable" >&2
  exit 1
fi
jq -e '.mode == "manual" and (.reason | startswith("resume_failed:"))' "${runtime_dir}/operator-mode.json" >/dev/null

printf '%s\n' "PASS test-operator-control"
