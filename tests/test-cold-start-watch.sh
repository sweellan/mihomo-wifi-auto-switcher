#!/usr/bin/env bash

set -euo pipefail
export MIHOMO_WIFI_SWITCHER_NOW_EPOCH=1786507200

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-cold-start.XXXXXX")"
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
    "${TMPDIR:-/tmp}"/mihomo-wifi-cold-start.*) rm -rf -- "${TEMP_DIR}" ;;
  esac
}
trap cleanup EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
socket_path="${TEMP_DIR}/mihomo.sock"
runtime_dir="${TEMP_DIR}/app-data/runtime-output"
event_log="${runtime_dir}/events.jsonl"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${runtime_dir}" \
  --arg socket "${socket_path}" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .watch.poll_seconds=1 | .watch.settle_seconds=1 | .watch.ready_retry_seconds=1 | .watch.failure_cooldown_seconds=1' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

"${REPO_DIR}/bin/mihomo-wifi-switcher" watch --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null 2>"${TEMP_DIR}/watcher.stderr" &
WATCHER_PID="$!"
sleep 1.5
kill -0 "${WATCHER_PID}"
rg -q '"event":"mihomo_not_ready"' "${event_log}"

/usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do
  [[ -S "${socket_path}" ]] && break
  sleep 0.2
done
[[ -S "${socket_path}" ]]

reconciled=false
for _attempt in 1 2 3 4 5 6 7 8; do
  if rg -q '"event":"reconciled"' "${event_log}"; then
    reconciled=true
    break
  fi
  sleep 0.5
done
[[ "${reconciled}" == "true" ]]
kill -0 "${WATCHER_PID}"

status="$(${REPO_DIR}/bin/mihomo-wifi-switcher status --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.mihomo_ready == true and .wrapper_loaded == true and .selected_branch == "__WIFI_SWITCH_PRIMARY__" and .primary_node == "PRIMARY_NODE"' <<<"${status}" >/dev/null

if "${REPO_DIR}/bin/mihomo-wifi-switcher" watch --live --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json" >/dev/null 2>&1; then
  printf '%s\n' "expected duplicate watcher to fail" >&2
  exit 1
fi

printf '%s\n' "PASS test-cold-start-watch"
