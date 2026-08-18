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
7. Keep network-access adapters generic and opt-in. Never add VPN, TUN, system
   proxy, browser, corporate-network, or vendor-specific policy to the public
   repository; test the documented adapter contract with synthetic fixtures.
8. Preserve independence: route failures/circuit breakers must not change the
   adapter layer, and adapter failures/circuit breakers must not change Mihomo
   routing.
