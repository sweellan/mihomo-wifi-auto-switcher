#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"

private_path_pattern="/""Users/"
if rg -n --hidden --glob '!.git' --glob '!.git/**' "${private_path_pattern}" "${REPO_DIR}" >/dev/null; then
  printf '%s\n' "absolute user path found" >&2
  exit 1
fi

if rg -n --hidden --glob '!.git' --glob '!.git/**' '(token|secret|password)=[A-Za-z0-9._~-]{8,}' "${REPO_DIR}" >/dev/null; then
  printf '%s\n' "credential-shaped value found" >&2
  exit 1
fi

[[ ! -e "${REPO_DIR}/config/config.json" ]]
[[ ! -e "${REPO_DIR}/runtime-config.yaml" ]]
git -C "${REPO_DIR}" check-ignore -q config/config.json

for placeholder in PRIMARY_WIFI PRIMARY_PROFILE PRIMARY_NODE FALLBACK_PROFILE_A FALLBACK_PROFILE_B A_US_1 B_US_1; do
  rg -q "${placeholder}" "${REPO_DIR}/config/config.example.json" "${REPO_DIR}/tests/fixtures"
done

private_identifier_pattern='Mei''tuan|san''kuai|g''kd|双十''一|US-硅''谷|yang''chao'
if rg -n --hidden --glob '!.git' --glob '!.git/**' "${private_identifier_pattern}" "${REPO_DIR}" >/dev/null; then
  printf '%s\n' "private pilot identifier found" >&2
  exit 1
fi

printf '%s\n' "PASS test-release-safety"
