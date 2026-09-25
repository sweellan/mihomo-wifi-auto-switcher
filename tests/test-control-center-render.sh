#!/usr/bin/env bash

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mihomo-wifi-control-center.XXXXXX")"
trap 'case "${TEMP_DIR}" in "${TMPDIR:-/tmp}"/mihomo-wifi-control-center.*) rm -rf -- "${TEMP_DIR}" ;; esac' EXIT

cp -R "${TEST_DIR}/fixtures/app-data" "${TEMP_DIR}/app-data"
jq \
  --arg app_data "${TEMP_DIR}/app-data" \
  --arg runtime "${TEMP_DIR}/app-data/runtime-output" \
  '.runtime.app_data_dir=$app_data | .runtime.runtime_dir=$runtime | .runtime.core_binary="/usr/bin/true"' \
  "${REPO_DIR}/config/config.example.json" >"${TEMP_DIR}/config.json"

plist="${TEMP_DIR}/control-center.plist"
"${REPO_DIR}/bin/manage-control-center" render --config "${TEMP_DIR}/config.json" --output "${plist}"
plutil -lint "${plist}" >/dev/null

/usr/bin/python3 - "${plist}" "${REPO_DIR}/bin/mihomo-wifi-control" "${TEMP_DIR}/config.json" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    data = plistlib.load(handle)
assert data["RunAtLoad"] is True
assert data["KeepAlive"] is False
assert data["ProgramArguments"][0].endswith("/MihomoWifiControlCenter")
environment = data["EnvironmentVariables"]
assert os.path.realpath(environment["MIHOMO_WIFI_CONTROL_BIN"]) == os.path.realpath(sys.argv[2])
assert os.path.realpath(environment["MIHOMO_WIFI_SWITCHER_CONFIG"]) == os.path.realpath(sys.argv[3])
assert environment["MIHOMO_WIFI_RENDER_RECEIPT"].endswith("/control-center/last-render.json"), environment
assert "resume" not in data["ProgramArguments"]
PY

watchdog_plist="${TEMP_DIR}/control-center-watchdog.plist"
"${REPO_DIR}/bin/manage-control-center" render-watchdog --config "${TEMP_DIR}/config.json" --output "${watchdog_plist}"
plutil -lint "${watchdog_plist}" >/dev/null

/usr/bin/python3 - "${watchdog_plist}" "${REPO_DIR}/bin/control-center-watchdog" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    data = plistlib.load(handle)
assert data["ProgramArguments"][0] == "/bin/bash", data
assert os.path.realpath(data["ProgramArguments"][1]) == os.path.realpath(sys.argv[2]), data
assert data["RunAtLoad"] is True
assert data["StartInterval"] == 60
assert "KeepAlive" not in data
environment = data["EnvironmentVariables"]
assert environment["MIHOMO_WIFI_CONTROL_CENTER_LABEL"] == "io.github.mihomo-wifi-auto-switcher.control-center"
assert environment["MIHOMO_WIFI_RENDER_RECEIPT"].endswith("/control-center/last-render.json"), environment
PY

/usr/bin/swiftc -typecheck -framework AppKit "${REPO_DIR}/ui/MihomoWifiControlCenter.swift"
/usr/bin/swiftc -typecheck -framework AppKit "${REPO_DIR}/ui/MihomoWifiLauncher.swift"
rg -q 'Actual provider:' "${REPO_DIR}/ui/MihomoWifiControlCenter.swift"
rg -q 'Quota preference:' "${REPO_DIR}/ui/MihomoWifiControlCenter.swift"
rg -q 'mihomo-wifi-control-center-render/v1' "${REPO_DIR}/ui/MihomoWifiControlCenter.swift"
plutil -lint "${REPO_DIR}/config/MihomoWifiControlCenter-Info.plist" "${REPO_DIR}/config/MihomoWifiLauncher-Info.plist" >/dev/null
"${REPO_DIR}/bin/mihomo-wifi-control" --help | rg -q 'open only reopens the control center; it never resumes automation'

launcher_app="${TEMP_DIR}/Mihomo Wi-Fi Control Center.app"
MIHOMO_WIFI_LAUNCHER_APP="${launcher_app}" "${REPO_DIR}/bin/manage-control-center" build --config "${TEMP_DIR}/config.json" >/dev/null
control_app="${TEMP_DIR}/app-data/runtime-output/control-center/MihomoWifiControlCenter.app"
/usr/bin/codesign --verify "${control_app}"
/usr/bin/codesign --verify "${launcher_app}"
[[ "$(sed -n '1p' "${launcher_app}/Contents/Resources/control-bin-path")" == "${REPO_DIR}/bin/mihomo-wifi-control" ]]
[[ "$(sed -n '1p' "${launcher_app}/Contents/Resources/config-path")" == "${TEMP_DIR}/config.json" ]]

printf '%s\n' "PASS test-control-center-render"
