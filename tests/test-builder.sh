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
expected_active = ["__WIFI_SWITCH_PRIMARY__", "__WIFI_SWITCH_A_US__", "__WIFI_SWITCH_A_SG__", "__WIFI_SWITCH_A_OTHER__", "__WIFI_SWITCH_B_US__", "__WIFI_SWITCH_B_SG__", "__WIFI_SWITCH_B_OTHER__"]
abort "active group missing" unless groups["__WIFI_SWITCH_ACTIVE__"]["proxies"] == expected_active
abort "primary group wrong" unless groups["__WIFI_SWITCH_PRIMARY__"]["proxies"] == ["PRIMARY_NODE"]
abort "A US group wrong" unless groups["__WIFI_SWITCH_A_US__"]["proxies"] == ["WIFI-A::A_US_1", "WIFI-A::A_US_2"]
abort "A SG group wrong" unless groups["__WIFI_SWITCH_A_SG__"]["proxies"] == ["WIFI-A::A_SG_1"]
abort "A other group wrong" unless groups["__WIFI_SWITCH_A_OTHER__"]["proxies"] == ["WIFI-A::A_EU_1"]
abort "B US group wrong" unless groups["__WIFI_SWITCH_B_US__"]["proxies"] == ["WIFI-B::B_US_1"]
abort "B SG group wrong" unless groups["__WIFI_SWITCH_B_SG__"]["proxies"] == ["WIFI-B::B_SG_1"]
abort "B other group wrong" unless groups["__WIFI_SWITCH_B_OTHER__"]["proxies"] == ["WIFI-B::B_JP_1"]
names = Array(data["proxies"]).map { |proxy| proxy["name"].to_s }
abort "excluded region leaked" if names.any? { |name| name.match?(/Hong|_HK_/) }
abort "non-node record leaked" if names.any? { |name| name.include?("QUOTA_INFO") }
proxy = Array(data["proxies"]).find { |entry| entry["name"] == "WIFI-A::A_US_2" }
abort "dialer proxy was not rewritten" unless proxy["dialer-proxy"] == "WIFI-A::A_US_1"
abort "rules were not rewritten" unless Array(data["rules"]).all? { |rule| rule.end_with?("__WIFI_SWITCH_ACTIVE__") }
RUBY

jq -e '.schema == "mihomo-wifi-auto-switcher/runtime-manifest/v2" and (.fallback_profiles|length) == 2 and ([.fallback_profiles[].included_node_count]|add) == 7 and .excluded_regions_enforced == true and .rewritten_proxy_rules == 2' "${manifest}" >/dev/null

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/sparse-app-data"
ruby -ryaml - "${TEMP_DIR}/sparse-app-data/profiles/fallback-b.yaml" <<'RUBY'
path = ARGV.fetch(0)
data = YAML.load_file(path)
data["proxies"] = data.fetch("proxies").reject { |proxy| proxy["name"] == "B_SG_1" }
File.write(path, YAML.dump(data))
RUBY
jq --arg app_data "${TEMP_DIR}/sparse-app-data" --arg runtime "${TEMP_DIR}/sparse-app-data/runtime-output" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true"' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/sparse-config.json"
"${REPO_DIR}/bin/build-runtime-config.rb" --config "${TEMP_DIR}/sparse-config.json" >/dev/null
jq -e '(.fallback_profiles[] | select(.id == "provider_b") | .regions.sg) == 0' \
  "${TEMP_DIR}/sparse-app-data/runtime-output/runtime-manifest.json" >/dev/null
ruby -ryaml - "${TEMP_DIR}/sparse-app-data/runtime-output/runtime-config.yaml" <<'RUBY'
data = YAML.load_file(ARGV.fetch(0))
groups = Array(data["proxy-groups"]).to_h { |group| [group["name"], group] }
abort "empty region group should be omitted" if groups.key?("__WIFI_SWITCH_B_SG__")
abort "active group references omitted region" if groups.fetch("__WIFI_SWITCH_ACTIVE__").fetch("proxies").include?("__WIFI_SWITCH_B_SG__")
RUBY
printf '%s\n' "PASS test-builder"
