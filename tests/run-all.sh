#!/usr/bin/env bash

set -euo pipefail

export MIHOMO_WIFI_SWITCHER_NOW_EPOCH=1786507200

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for test_file in \
  "${TEST_DIR}/test-dry-run.sh" \
  "${TEST_DIR}/test-builder.sh" \
  "${TEST_DIR}/test-quota-balance.sh" \
  "${TEST_DIR}/test-region-failover.sh" \
  "${TEST_DIR}/test-live-api.sh" \
  "${TEST_DIR}/test-operator-control.sh" \
  "${TEST_DIR}/test-layered-authority.sh" \
  "${TEST_DIR}/test-layered-circuit-breaker.sh" \
  "${TEST_DIR}/test-cold-start-watch.sh" \
  "${TEST_DIR}/test-circuit-breaker.sh" \
  "${TEST_DIR}/test-launch-agent-render.sh" \
  "${TEST_DIR}/test-control-center-render.sh" \
  "${TEST_DIR}/test-release-safety.sh"
do
  "${test_file}"
done

printf '%s\n' "PASS all tests"
