#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-launch-agent.XXXXXX")"
trap 'case "${TEMP_DIR}" in "${TMPDIR:-/tmp}"/mihomo-wifi-launch-agent.*) rm -rf -- "${TEMP_DIR}" ;; esac' EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${TEMP_DIR}/app-data/runtime-output" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true"' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

plist="${TEMP_DIR}/switcher.plist"
"${REPO_DIR}/bin/manage-launch-agent" render --config "${TEMP_DIR}/config.json" --output "${plist}"
plutil -lint "${plist}" >/dev/null

/usr/bin/python3 - "${plist}" "${REPO_DIR}/bin/mihomo-wifi-switcher" "${TEMP_DIR}/config.json" <<'PY'
import plistlib
import os
import sys

with open(sys.argv[1], "rb") as handle:
    data = plistlib.load(handle)
arguments = data["ProgramArguments"]
assert os.path.realpath(arguments[0]) == os.path.realpath(sys.argv[2]), arguments
assert arguments[1:4] == ["watch", "--live", "--config"], arguments
assert os.path.realpath(arguments[4]) == os.path.realpath(sys.argv[3]), arguments
assert data["RunAtLoad"] is True
assert data["KeepAlive"] is True
assert not data["ProgramArguments"][0].startswith("~")
PY

printf '%s\n' "PASS test-launch-agent-render"
