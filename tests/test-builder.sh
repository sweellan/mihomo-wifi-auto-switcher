#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-builder.XXXXXX")"
trap 'case "${TEMP_DIR}" in "${TMPDIR:-/tmp}"/mihomo-wifi-builder.*) rm -rf -- "${TEMP_DIR}" ;; esac' EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${TEMP_DIR}/app-data/runtime-output" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true"' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

"${REPO_DIR}/bin/build-runtime-config.rb" --config "${TEMP_DIR}/config.json" >/dev/null
runtime_config="${TEMP_DIR}/app-data/runtime-output/runtime-config.yaml"
manifest="${TEMP_DIR}/app-data/runtime-output/runtime-manifest.json"

[[ "$(stat -f '%Lp' "${runtime_config}" 2>/dev/null || stat -c '%a' "${runtime_config}")" == "600" ]]
[[ "$(stat -f '%Lp' "${manifest}" 2>/dev/null || stat -c '%a' "${manifest}")" == "600" ]]

ruby - "${runtime_config}" <<'RUBY'
require "yaml"
path = ARGV.fetch(0)
data = YAML.respond_to?(:unsafe_load_file) ? YAML.unsafe_load_file(path) : YAML.load_file(path)
groups = Array(data["proxy-groups"]).to_h { |group| [group["name"], group] }
abort "active group missing" unless groups["__WIFI_SWITCH_ACTIVE__"]["proxies"] == ["__WIFI_SWITCH_PRIMARY__", "__WIFI_SWITCH_FALLBACK__"]
abort "primary group wrong" unless groups["__WIFI_SWITCH_PRIMARY__"]["proxies"] == ["PRIMARY_NODE"]
abort "fallback filter wrong" unless groups["__WIFI_SWITCH_FALLBACK__"]["proxies"] == ["WIFI-SWITCH::FALLBACK_US_1"]
abort "fallback proxy missing" unless Array(data["proxies"]).any? { |proxy| proxy["name"] == "WIFI-SWITCH::FALLBACK_US_1" }
abort "nonmatching proxy leaked" if Array(data["proxies"]).any? { |proxy| proxy["name"].to_s.include?("FALLBACK_EU_1") }
abort "rules were not rewritten" unless Array(data["rules"]).all? { |rule| rule.end_with?("__WIFI_SWITCH_ACTIVE__") }
RUBY

jq -e '.fallback_profile.candidate_count == 1 and .rewritten_proxy_rules == 2' "${manifest}" >/dev/null
printf '%s\n' "PASS test-builder"
