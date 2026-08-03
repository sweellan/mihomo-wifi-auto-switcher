# Contributing

Contributions are welcome, especially compatibility fixes for new macOS,
Clash Verge Rev, and Mihomo releases.

Before opening a pull request:

1. Run `./tests/run-all.sh`, including operator-hold, circuit-breaker,
   control-center render/typecheck, and privacy checks.
2. Use only synthetic fixtures and documentation-only IP ranges.
3. Do not attach local profiles, generated runtime YAML, subscription URLs, or
   screenshots containing network/profile/node names.
4. Keep live mutations behind `--live` and preserve fail-closed SSID handling.
5. Include readback tests for branch and node selection when changing routing
   behavior.
6. Preserve `open != resume`: reopening a UI must never silently restore
   continuous route-mutation permission.
