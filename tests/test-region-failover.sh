#!/usr/bin/env bash

set -euo pipefail
export MIHOMO_WIFI_SWITCHER_NOW_EPOCH=1786507200

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-region.XXXXXX")"
SERVER_PID=""
cleanup_server() {
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
    SERVER_PID=""
  fi
}
cleanup() {
  cleanup_server
  case "${TEMP_DIR}" in
    "${TMPDIR:-/tmp}"/mihomo-wifi-region.*) rm -rf -- "${TEMP_DIR}" ;;
  esac
}
trap cleanup EXIT

run_case() {
  local label="$1"
  local unreachable="$2"
  local expected_provider="$3"
  local expected_region="$4"
  local expected_branch="$5"
  local case_dir="${TEMP_DIR}/${label}"
  local socket_path="${case_dir}/mihomo.sock"
  local output
  mkdir -p "${case_dir}"
  cp -R "${TEST_DIR}/fixtures/app-data" "${case_dir}/app-data"
  jq --arg app_data "${case_dir}/app-data" --arg runtime "${case_dir}/app-data/runtime-output" --arg socket "${socket_path}" \
    '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .probe.final_attempts=1' \
    "${REPO_DIR}/config/config.example.json" >"${case_dir}/config.json"
  FAKE_MIHOMO_UNREACHABLE_PATTERN="${unreachable}" /usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
  SERVER_PID="$!"
  for _attempt in 1 2 3 4 5; do [[ -S "${socket_path}" ]] && break; sleep 0.2; done
  [[ -S "${socket_path}" ]]
  output="$(${REPO_DIR}/bin/mihomo-wifi-switcher apply --live --ssid PUBLIC_WIFI --config "${case_dir}/config.json")"
  jq -e --arg provider "${expected_provider}" --arg region "${expected_region}" --arg branch "${expected_branch}" \
    '.provider_id == $provider and .region == $region and .selected_branch == $branch and .readback == "passed"' <<<"${output}" >/dev/null
  cleanup_server
}

run_case preferred_us 'a^' provider_b us __WIFI_SWITCH_B_US__
run_case alternate_us '^WIFI-B::B_US' provider_a us __WIFI_SWITCH_A_US__
run_case singapore '::.*_US_' provider_b sg __WIFI_SWITCH_B_SG__
run_case other '::.*_(US|SG)_' provider_b other __WIFI_SWITCH_B_OTHER__

case_dir="${TEMP_DIR}/all-timeout"
socket_path="${case_dir}/mihomo.sock"
mkdir -p "${case_dir}"
cp -R "${TEST_DIR}/fixtures/app-data" "${case_dir}/app-data"
jq --arg app_data "${case_dir}/app-data" --arg runtime "${case_dir}/app-data/runtime-output" --arg socket "${socket_path}" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true" | .runtime.mihomo_socket=$socket | .probe.require_http_204=false | .probe.final_attempts=1' \
  "${REPO_DIR}/config/config.example.json" >"${case_dir}/config.json"
FAKE_MIHOMO_UNREACHABLE_PATTERN='^WIFI-' /usr/bin/python3 "${TEST_DIR}/fixtures/fake-mihomo.py" "${socket_path}" &
SERVER_PID="$!"
for _attempt in 1 2 3 4 5; do [[ -S "${socket_path}" ]] && break; sleep 0.2; done
if "${REPO_DIR}/bin/mihomo-wifi-switcher" apply --live --ssid PUBLIC_WIFI --config "${case_dir}/config.json" >"${case_dir}/stdout" 2>"${case_dir}/stderr"; then
  printf '%s\n' "expected all-timeout apply to fail" >&2
  exit 1
fi
rg -q 'no_reachable_fallback_candidates' "${case_dir}/stderr"
active="$(curl --silent --unix-socket "${socket_path}" http://localhost/proxies | jq -r '.proxies["__WIFI_SWITCH_ACTIVE__"].now')"
[[ "${active}" == "__WIFI_SWITCH_PRIMARY__" ]]
cleanup_server

printf '%s\n' "PASS test-region-failover"
