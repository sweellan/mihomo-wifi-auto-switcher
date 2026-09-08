#!/usr/bin/env bash

set -euo pipefail

STATE_DIR="${MIHOMO_WIFI_TEST_STATE_DIR:?}"
EVENT_LOG="${MIHOMO_WIFI_TEST_EVENT_LOG:?}"
RENDER_RECEIPT="${MIHOMO_WIFI_RENDER_RECEIPT:?}"
command="${1:-}"
target="${2:-}"

if [[ "${command}" == "kickstart" && "${target}" == "-k" ]]; then
  target="${3:-}"
fi
label="${target##*/}"

case "${command}" in
  print-disabled)
    printf '{\n'
    for file in "${STATE_DIR}"/*.disabled; do
      [[ -e "${file}" ]] || continue
      printf '\t"%s" => disabled\n' "$(basename "${file}" .disabled)"
    done
    printf '}\n'
    ;;
  print)
    [[ -f "${STATE_DIR}/${label}.loaded" ]] || exit 3
    pid="$(cat "${STATE_DIR}/${label}.pid")"
    printf 'service = {\n\tstate = running\n\tpid = %s\n}\n' "${pid}"
    ;;
  kickstart)
    printf '%s %s\n' "${command}" "${target}" >>"${EVENT_LOG}"
    printf '2222\n' >"${STATE_DIR}/${label}.pid"
    printf '{"state":"rendered"}\n' >"${RENDER_RECEIPT}"
    ;;
  *)
    printf 'unsupported fake launchctl command: %s\n' "${command}" >&2
    exit 2
    ;;
esac
