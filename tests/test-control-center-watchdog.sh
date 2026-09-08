#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-control-center-watchdog.XXXXXX")"
trap 'case "${TEMP_DIR}" in "${TMPDIR:-/tmp}"/mihomo-control-center-watchdog.*) rm -rf -- "${TEMP_DIR}" ;; esac' EXIT

STATE_DIR="${TEMP_DIR}/state"
CONTROL_ROOT="${TEMP_DIR}/control-center"
UI_MODE_FILE="${CONTROL_ROOT}/operator-ui-mode.json"
RENDER_RECEIPT="${CONTROL_ROOT}/last-render.json"
WATCHDOG_STATE="${CONTROL_ROOT}/watchdog-state.json"
EVENT_LOG="${TEMP_DIR}/launchctl-events.log"
LABEL="io.github.mihomo-wifi-auto-switcher.control-center"
mkdir -p "${STATE_DIR}" "${CONTROL_ROOT}"
: >"${STATE_DIR}/${LABEL}.loaded"
printf '1111\n' >"${STATE_DIR}/${LABEL}.pid"
: >"${EVENT_LOG}"
jq -cn '{mode:"visible"}' >"${UI_MODE_FILE}"
jq -cn '{state:"rendered"}' >"${RENDER_RECEIPT}"
touch -t 202001010000 "${RENDER_RECEIPT}"

watchdog="${REPO_DIR}/bin/control-center-watchdog"
render_mtime="$(stat -f '%m' "${RENDER_RECEIPT}")"
common_env=(
  MIHOMO_WIFI_TEST_STATE_DIR="${STATE_DIR}"
  MIHOMO_WIFI_TEST_EVENT_LOG="${EVENT_LOG}"
  MIHOMO_WIFI_LAUNCHCTL_BIN="${TEST_DIR}/fixtures/fake-control-center-watchdog-launchctl.sh"
  MIHOMO_WIFI_LAUNCHD_DOMAIN="gui/test"
  MIHOMO_WIFI_CONTROL_CENTER_LABEL="${LABEL}"
  MIHOMO_WIFI_CONTROL_CENTER_ROOT="${CONTROL_ROOT}"
  MIHOMO_WIFI_UI_MODE_FILE="${UI_MODE_FILE}"
  MIHOMO_WIFI_RENDER_RECEIPT="${RENDER_RECEIPT}"
  MIHOMO_WIFI_WATCHDOG_STATE="${WATCHDOG_STATE}"
  MIHOMO_WIFI_WATCHDOG_LOCK="${CONTROL_ROOT}/watchdog.lock"
  MIHOMO_WIFI_WATCHDOG_STALE_AFTER_SECONDS=180
  MIHOMO_WIFI_WATCHDOG_RESTART_COOLDOWN_SECONDS=300
  MIHOMO_WIFI_WATCHDOG_READBACK_WAIT_SECONDS=2
)

# A fresh, visible render is healthy and must not restart the control center.
env "${common_env[@]}" MIHOMO_WIFI_WATCHDOG_NOW_EPOCH="$((render_mtime + 10))" "${watchdog}"
[[ ! -s "${EVENT_LOG}" ]]
[[ ! -f "${WATCHDOG_STATE}" ]]

# A stale render restarts only the control-center service and records readback.
env "${common_env[@]}" MIHOMO_WIFI_WATCHDOG_NOW_EPOCH="$((render_mtime + 1000))" "${watchdog}"
[[ "$(wc -l <"${EVENT_LOG}" | tr -d ' ')" == "1" ]]
jq -e '
  .status == "restarted" and
  .reason == "render_stale" and
  .previous_pid == 1111 and
  .current_pid == 2222 and
  .last_restart_epoch > 0
' "${WATCHDOG_STATE}" >/dev/null

# Cooldown prevents a restart storm.
env "${common_env[@]}" MIHOMO_WIFI_WATCHDOG_NOW_EPOCH="$((render_mtime + 1001))" "${watchdog}"
[[ "$(wc -l <"${EVENT_LOG}" | tr -d ' ')" == "1" ]]

# A user-hidden center is intentional and must never be reopened.
jq -cn '{mode:"hidden"}' >"${UI_MODE_FILE}"
rm -f "${WATCHDOG_STATE}"
printf '1111\n' >"${STATE_DIR}/${LABEL}.pid"
env "${common_env[@]}" MIHOMO_WIFI_WATCHDOG_NOW_EPOCH="$((render_mtime + 2000))" "${watchdog}"
[[ "$(wc -l <"${EVENT_LOG}" | tr -d ' ')" == "1" ]]
[[ ! -f "${WATCHDOG_STATE}" ]]

# A disabled control-center service is also an intentional stop boundary.
jq -cn '{mode:"visible"}' >"${UI_MODE_FILE}"
: >"${STATE_DIR}/${LABEL}.disabled"
env "${common_env[@]}" MIHOMO_WIFI_WATCHDOG_NOW_EPOCH="$((render_mtime + 3000))" "${watchdog}"
[[ "$(wc -l <"${EVENT_LOG}" | tr -d ' ')" == "1" ]]
[[ ! -f "${WATCHDOG_STATE}" ]]

printf '%s\n' "PASS test-control-center-watchdog"
