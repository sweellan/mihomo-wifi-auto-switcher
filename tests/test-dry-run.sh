#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-dry-run.XXXXXX")"
trap 'case "${TEMP_DIR}" in "${TMPDIR:-/tmp}"/mihomo-wifi-dry-run.*) rm -rf -- "${TEMP_DIR}" ;; esac' EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${TEMP_DIR}/app-data/runtime-output" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true"' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

primary="$(${REPO_DIR}/bin/mihomo-wifi-switcher dry-run --ssid PRIMARY_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.status == "dry-run" and .identity.classification == "primary" and .plan.target_node == "PRIMARY_NODE" and .mutation == false' <<<"${primary}" >/dev/null

fallback="$(${REPO_DIR}/bin/mihomo-wifi-switcher dry-run --ssid PUBLIC_WIFI --config "${TEMP_DIR}/config.json")"
jq -e '.status == "dry-run" and .identity.classification == "other" and .plan.provider_strategy == "fresh_remaining_quota_with_deadband" and .plan.node_strategy == "fastest_reachable_with_stickiness" and .plan.region_order == ["us","sg","other"] and .plan.excluded_regions_enforced == true and .mutation == false' <<<"${fallback}" >/dev/null

if "${REPO_DIR}/bin/mihomo-wifi-switcher" dry-run --ssid '<redacted>' --config "${TEMP_DIR}/config.json" >/dev/null 2>&1; then
  printf '%s\n' "expected redacted SSID to fail closed" >&2
  exit 1
fi

printf '%s\n' "PASS test-dry-run"
