#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-quota.XXXXXX")"
trap 'case "${TEMP_DIR}" in "${TMPDIR:-/tmp}"/mihomo-wifi-quota.*) rm -rf -- "${TEMP_DIR}" ;; esac' EXIT

make_case() {
  local label="$1"
  cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/${label}"
}

quota() {
  local label="$1"
  local current="${2:-}"
  "${REPO_DIR}/bin/quota-decision.rb" "${TEMP_DIR}/${label}" "${REPO_DIR}/config/config.example.json" "${current}" 1786507200
}

make_case higher
higher="$(quota higher provider_a)"
jq -e '.preferred_provider_id == "provider_b" and .decision_reason == "higher_remaining_outside_deadband" and .provider_order[0:2] == ["provider_b","provider_a"]' <<<"${higher}" >/dev/null

make_case deadband
ruby -ryaml - "${TEMP_DIR}/deadband/profiles.yaml" <<'RUBY'
path = ARGV.fetch(0)
data = YAML.load_file(path)
item = data.fetch("items").find { |entry| entry["name"] == "FALLBACK_PROFILE_B" }
item.fetch("extra")["download"] = 24 * 1024**3
File.write(path, YAML.dump(data))
RUBY
deadband="$(quota deadband provider_a)"
jq -e '.preferred_provider_id == "provider_a" and .decision_reason == "current_within_deadband"' <<<"${deadband}" >/dev/null

make_case reserve
ruby -ryaml - "${TEMP_DIR}/reserve/profiles.yaml" <<'RUBY'
path = ARGV.fetch(0)
data = YAML.load_file(path)
item = data.fetch("items").find { |entry| entry["name"] == "FALLBACK_PROFILE_A" }
item.fetch("extra")["download"] = 88 * 1024**3
File.write(path, YAML.dump(data))
RUBY
reserve="$(quota reserve provider_a)"
jq -e '.preferred_provider_id == "provider_b" and (.providers[] | select(.id == "provider_a") | .normal_eligible == false and .emergency_eligible == true and .eligibility_reason == "below_emergency_reserve")' <<<"${reserve}" >/dev/null

make_case stale
ruby -ryaml - "${TEMP_DIR}/stale/profiles.yaml" <<'RUBY'
path = ARGV.fetch(0)
data = YAML.load_file(path)
data.fetch("items").select { |entry| entry["name"].to_s.start_with?("FALLBACK_PROFILE_") }.each { |entry| entry["updated"] = 1786400000 }
item = data.fetch("items").find { |entry| entry["name"] == "FALLBACK_PROFILE_A" }
item.delete("extra")
File.write(path, YAML.dump(data))
RUBY
stale="$(quota stale)"
jq -e '.decision_reason == "emergency_only" and (.providers[] | select(.id == "provider_a") | .quota.known == false and .normal_eligible == false and .emergency_eligible == true) and (.providers[] | select(.id == "provider_b") | .quota.fresh == false and .normal_eligible == false and .emergency_eligible == true)' <<<"${stale}" >/dev/null

printf '%s\n' "PASS test-quota-balance"
