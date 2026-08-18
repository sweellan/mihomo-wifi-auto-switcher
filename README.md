# Mihomo Wi-Fi Auto Switcher

**English** | [简体中文](README.zh-CN.md)

Automatically select a Mihomo routing profile and node when your Mac changes Wi-Fi networks. Designed for Clash Verge Rev, controlled entirely through Mihomo's local Unix-socket API—no UI clicking, no fragile screen automation.

The optional second layer is a **local network-access adapter**. It is disabled
by default and is intentionally generic: this repository does not bundle VPN,
TUN, system-proxy, browser, corporate-network, or vendor-specific behavior.
See [the adapter contract](docs/network-access-adapter.md).

The common use case is a laptop that moves between one designated network and other networks:

```text
designated Wi-Fi
  -> primary subscription profile
  -> one pinned node

any other readable Wi-Fi
  -> balance two fallback subscriptions by fresh remaining quota
  -> try regions in order: US, Singapore, then other allowed regions
  -> fastest reachable node within each provider/region branch
```

The repository contains no real Wi-Fi names, subscription data, nodes, endpoints, credentials, or machine-specific paths. All examples and fixtures are synthetic.

## Why this exists

Clash Verge Rev can manage multiple profiles, but a recurring network policy often needs more than “pick a proxy automatically.” You may want a specific profile and a specific node on one network, while preferring a different profile and any healthy node from a region on every other network.

Doing that by clicking profile cards has three problems: it is not restart-safe, it is hard to verify, and it confuses visible UI state with actual routing state. This project builds a small runtime configuration that combines the primary branch with multiple provider/region fallback branches, then switches the active branch through Mihomo's API. The visible profile card in Clash Verge may therefore remain unchanged. The source of truth is the active Mihomo branch, selected node, fresh delay probe, and optional HTTP 204 probe.

## Safety model

- Commands are dry-run or read-only by default.
- Any live Mihomo mutation requires an explicit `--live` flag.
- An empty, redacted, or unreadable SSID fails closed. It is never treated as “other Wi-Fi.”
- The generated runtime YAML is written under Clash Verge Rev's application-data directory with mode `0600`; it is never written into this repository.
- `config/config.json` is ignored by Git because it contains your real local policy.
- Event logs omit raw SSIDs and node names by default.
- The watcher uses a process lock, so a second watcher exits instead of creating competing switch loops.
- `pause` creates a persistent manual hold that has higher priority than the watcher and survives login/restart.
- Route mutations use a separate lock: once `pause` returns, no in-flight or new automation write remains.
- `resume --live` attempts a fresh apply and readback for each configured layer independently. A failed layer returns to manual hold without stopping a layer that already resumed.
- Repeated apply/probe/readback failures open a circuit breaker and enter manual hold instead of retrying forever.
- Mihomo routing and the optional network-access adapter have independent manual/automatic modes, locks, backoff, and circuit breakers. A failure in one does not pause the other.
- A local adapter is never invoked unless it is explicitly enabled and its status contract is readable, actionable, and requires reconciliation.
- `rollback --live` reloads the Clash Verge-generated configuration and restores the pinned primary selection.

See [SECURITY.md](SECURITY.md) before using live mode.

## Requirements

- macOS
- Clash Verge Rev with Mihomo running
- one primary and at least two fallback remote profiles cached by Clash Verge Rev
- `curl`, `jq`, and Ruby
- Python 3 for the LaunchAgent manager and optional adapter runner
- Xcode Command Line Tools (`swiftc`) only for the optional menu-bar control center

Homebrew can provide the non-system dependencies:

```bash
brew install jq ruby python
```

The default Unix socket is `/tmp/verge/verge-mihomo.sock`. If your installation uses another socket or core binary, set it in your private config.

## Quick start

1. Create the private configuration:

   ```bash
   cp config/config.example.json config/config.json
   chmod 600 config/config.json
   ```

2. Replace only the placeholders in `config/config.json`:

   - `PRIMARY_WIFI`: the designated SSID.
   - `PRIMARY_PROFILE`: the Clash Verge profile name used for the primary branch.
   - `PRIMARY_SELECTOR_GROUP`: the selector group containing the pinned node.
   - `PRIMARY_NODE`: the exact pinned node name.
   - `FALLBACK_PROFILE_A` and `FALLBACK_PROFILE_B`: the two quota-balanced fallback profiles.
   - Each fallback's stable `id`, unique `node_prefix`, and three generated group names.
   - `regions.patterns`: case-insensitive regular expressions classifying US and Singapore nodes; unmatched allowed nodes enter `other`.
   - `regions.excluded_name_pattern`: nodes that must never enter any generated fallback group.
   - `balance.deadband_gib` and `balance.emergency_reserve_gib`: churn prevention and survival-capacity controls.
   - Leave `network_access.enabled` as `false` unless you have separately audited a local adapter. The optional adapter protocol is documented in [docs/network-access-adapter.md](docs/network-access-adapter.md).

3. Confirm both profiles have already been downloaded by Clash Verge Rev. Then preview both decisions without touching Mihomo:

   ```bash
   ./bin/mihomo-wifi-switcher dry-run --ssid PRIMARY_WIFI
   ./bin/mihomo-wifi-switcher dry-run --ssid PUBLIC_WIFI
   ```

4. Build and validate the local runtime configuration. This writes a private file under the Clash Verge application-data directory but does not load it:

   ```bash
   ./bin/mihomo-wifi-switcher prepare
   ```

5. Perform one live application and verify the actual route:

   ```bash
   ./bin/mihomo-wifi-switcher apply --live
   ./bin/mihomo-wifi-switcher quota
   ./bin/mihomo-wifi-switcher health
   ./bin/mihomo-wifi-switcher status
   ```

6. Install the restart-safe watcher only after the one-shot check passes:

   ```bash
   ./bin/manage-launch-agent render > /tmp/mihomo-wifi-auto-switcher.plist
   plutil -lint /tmp/mihomo-wifi-auto-switcher.plist
   ./bin/manage-launch-agent install --live
   ./bin/manage-launch-agent status
   ```

The installed LaunchAgent uses `RunAtLoad` and `KeepAlive`. It starts at login, remains alive while Clash Verge/Mihomo is still starting, and reconciles as soon as the Unix socket and API become ready.

### Upgrading from the single-fallback configuration

This release uses configuration schema v2 and intentionally does not guess how an old single `profiles.fallback` should map to two providers. Start from the current `config/config.example.json`, migrate the primary fields unchanged, add at least two entries under `profiles.fallbacks`, then configure `balance`, `regions`, and a unique prefix/group set for every provider. Run `dry-run`, `prepare`, and one verified `apply --live` before reinstalling or resuming the watcher.

7. Install the optional, discoverable control center:

   ```bash
   ./bin/manage-control-center render > /tmp/mihomo-wifi-control-center.plist
   plutil -lint /tmp/mihomo-wifi-control-center.plist
   ./bin/manage-control-center install --live
   ./bin/mihomo-wifi-control status
   ```

The menu-bar app is also installed with a Spotlight launcher named **Mihomo Wi-Fi Control Center**. It displays **Mihomo routing** and the optional **network-access adapter** in separate sections, with a takeover guide for each. Quitting the menu pauses both layers and disables the watcher first. Reopening the control center only restores the UI; it does not resume automation.

## Manual takeover and actual runtime truth

The stable operator surface is `bin/mihomo-wifi-control`:

```bash
# Read operator ownership, watcher state, actual Mihomo branch/node,
# system proxy state, active connections, and control-center state.
./bin/mihomo-wifi-control status | jq .

# Global safety stop: revoke both layers' automation permission and disable the watcher.
./bin/mihomo-wifi-control pause

# Reopen the menu UI. This deliberately does not resume automation.
./bin/mihomo-wifi-control open

# Global resume: start the watcher and attempt every configured layer
# independently. A failed apply/readback leaves only that layer in manual hold.
./bin/mihomo-wifi-control resume --live

# Route only: pause it before choosing a profile/node in Clash or Mihomo.
./bin/mihomo-wifi-control pause-route
./bin/mihomo-wifi-control resume-route --live

# Optional adapter only: pause it before operating that adapter or its app.
./bin/mihomo-wifi-control pause-network
./bin/mihomo-wifi-control resume-network --live

# Pause the watcher and hide/exit the menu-bar UI.
./bin/mihomo-wifi-control quit
```

Authority is represented by a private `operator-mode.json` in the runtime directory. It preserves the legacy route mode while adding independent `route_mode` and `network_mode` fields. It is not implemented by merely killing one PID: a restarted watcher reads the same state and remains read-only for whichever layer is paused. The route and adapter locks make pause a synchronization point, so it does not report success while an older live action is still in flight.

For everyday manual takeover, use the UI guide or this rule of thumb: **pause Mihomo routing before selecting a profile/node in your Mihomo-compatible app; pause network access before operating the configured adapter or its own application.** Layer-specific commands intentionally do not start or stop launchd. Global pause/resume is the lifecycle control.

`status` deliberately separates four things that can disagree:

1. the Wi-Fi policy's expected branch;
2. the profile card visible in Clash Verge;
3. Mihomo's actual active selector branch and node;
4. the system proxy and currently active Mihomo connections.

The visible Clash Verge card is not used as routing evidence. The `truth` object comes from Mihomo's Unix-socket API, with a confidence field and policy-consistency readback. A successful process launch or green UI is not treated as proof that traffic is on the intended route.

## Commands

| Command | Mutation | Purpose |
|---|---:|---|
| `dry-run [--ssid SSID]` | No | Resolve the network class and show the intended profile/node strategy. |
| `identity [--ssid SSID]` | No | Show whether identity is resolved and classified as `primary` or `other`, without printing the SSID. |
| `prepare` | Local file only | Build and validate the private runtime YAML; do not load it. |
| `prepare --live` | Yes | Build, validate, and load the runtime YAML. |
| `status` | No | Read current network class, Mihomo readiness, active branch, and selected nodes. |
| `health` | No | Strictly verify expected branch, node membership, fresh delay, and optional HTTP 204. Returns nonzero on mismatch. |
| `pause [--reason TEXT]` | Operator state only | Persist manual hold for both layers, wait for in-flight actions, and (through the control CLI) stop the watcher. |
| `resume --live` | Yes | Attempt every configured layer after live readback. A direct switcher call returns nonzero with `resume_partial` when a failed layer remains manual while another layer continues automatically. |
| `pause-route [--reason TEXT]` | Operator state only | Pause only Wi-Fi-driven Mihomo profile/node changes; use your Mihomo-compatible app for manual route selection. |
| `resume-route --live` | Yes | Verify one Mihomo reconciliation, then enable only the routing layer. |
| `apply-route-once --live` | Yes | Apply the Wi-Fi route policy once while preserving the routing layer's current auto/manual mode. |
| `pause-network [--reason TEXT]` | Operator state only | Pause only the optional local network-access adapter. |
| `resume-network --live` | Local adapter | Verify the adapter, reconcile it if needed, then enable only the network-access layer. |
| `apply-network-once --live` | Local adapter | Invoke the adapter once with `--live`, require a fresh consistent readback, and preserve its current auto/manual mode. |
| `apply --live` | Yes | Reconcile once and read back the selected branch and node. |
| `watch --live` | Yes | Watch network/runtime changes and continuously reconcile. |
| `rollback --live` | Yes | Reload the Clash Verge-generated config and restore the pinned primary node. |

All commands accept `--config PATH`. `dry-run`, `identity`, `status`, `health`, and `apply` also accept `--ssid SSID` for a controlled test without changing the Mac's Wi-Fi connection. An SSID override tests policy logic only; it is not evidence of a physical network transition.

The LaunchAgent manager supports:

```text
render
install --live
start --live
stop --live
pause
resume --live
status
uninstall --live
rollback --live
```

`pause` persists manual hold, disables the service, boots it out, and reads all three states back. `resume --live` starts the watcher while it is still held, then attempts a verified apply for each configured layer independently. A partial result leaves only the failing layer manual and keeps the watcher available to the layer that resumed. `uninstall --live` moves the plist into a recoverable backup under the private runtime directory. `rollback --live` first enters manual hold and stops the watcher, then reloads the original Clash Verge configuration.

## How it works

```text
macOS network identity
        |
        | unreadable -> fail closed, wait
        v
primary / other classification
        |
        v
persistent operator gate
  manual -> no automation writes
  auto   -> bounded reconciliation
        |
        v
runtime builder --------------------------------+
  primary cached profile as routing base     |
  + two fallback profiles split by region     |
  + excluded-region and non-node filtering    |
  + one primary, six fallback, one active group|
        |                                      |
        v                                      |
Clash Verge application-data SAFE path        |
        |                                      |
        v                                      |
Mihomo Unix-socket API <----------------------+
        |
        +-> select pinned primary node
        |   or order providers by remaining quota
        |   then try US -> Singapore -> other
        |   and concurrently probe nodes in each group
        |
        +-> select logical branch
        +-> read back branch and node
        +-> fresh delay probe
        +-> optional HTTP 204 through the local proxy
```

The builder uses the cached primary profile as the routing base, copies inline proxy definitions from each configured fallback profile, classifies them into region groups, excludes configured names before runtime, and rewrites proxy-bound rules to the generated active group. It does not copy subscription URLs into the runtime config.

Generated group names are configurable, but the defaults are intentionally unlikely to collide:

```text
__WIFI_SWITCH_ACTIVE__
__WIFI_SWITCH_PRIMARY__
__WIFI_SWITCH_A_US__ / __WIFI_SWITCH_A_SG__ / __WIFI_SWITCH_A_OTHER__
__WIFI_SWITCH_B_US__ / __WIFI_SWITCH_B_SG__ / __WIFI_SWITCH_B_OTHER__
```

## Cold-start behavior

Launch order is inherently nondeterministic: macOS may start the watcher before Clash Verge has created the Mihomo socket or loaded its first configuration. The watcher therefore does not exit after one short readiness timeout. It remains in-process, retries the socket/API with a bounded interval, waits for the network to settle, and applies a cooldown after failed reconciliation. If routing is manual but the optional adapter is automatic, it continues reconciling the adapter without waiting for the Mihomo socket.

Cooldown is not the final safety boundary. The watcher persists its consecutive-failure count. After `watch.max_consecutive_failures` failed apply/probe/readback cycles (default: `3`), it opens a circuit breaker, writes persistent manual hold, and stops reconciling. Recovery is an explicit `resume --live`, which resets the breaker only after a successful readback.

It also reconciles when:

- the physical Wi-Fi identity changes;
- the runtime wrapper is no longer loaded;
- the active branch drifts from the expected branch;
- the pinned primary node drifts;
- a selected fallback node disappears from its group; or
- cached source profiles become newer than the generated runtime manifest;
- quota metadata changes; or
- the periodic end-to-end health check fails.

This separation matters: “the process started” is not the same as “traffic is on the expected route.” Use `health` for the latter.

## Network identity and macOS privacy

By default, the switcher asks `networksetup` for the current SSID. Some macOS versions or privacy settings return an empty or redacted value. The switcher deliberately refuses to guess in that case.

If you already have a trusted local identity mechanism, set `network.identity_script` to an absolute executable path. The script may print either a plain SSID on one line or JSON such as:

```json
{"ssid":"PRIMARY_WIFI"}
```

The script runs as your user. Audit it before enabling it. Do not point this option at a downloaded or writable-by-others script.

## Configuration notes

- `runtime.app_data_dir` defaults to Clash Verge Rev's standard macOS application-data directory.
- `runtime.runtime_dir` must remain inside `app_data_dir`; this is required by Mihomo's safe-path checks.
- `runtime.core_binary` can be set if automatic discovery does not find `verge-mihomo`.
- `probe.require_http_204` adds an end-to-end request through `mixed-port`. Set it to `false` only if the probe endpoint is unavailable in your environment.
- `watch.failure_cooldown_seconds` controls the minimum delay before another failed identity may be retried.
- `watch.failure_backoff_seconds` may define escalating retry delays, for example `30`, `120`, then `300` seconds.
- `watch.max_consecutive_failures` controls when repeated failure opens the circuit breaker and enters manual hold.
- `network_access.enabled` defaults to `false`. When set to `true`, `network_access.adapter_path` must be an absolute executable path and the adapter must implement [the documented status/apply contract](docs/network-access-adapter.md). Enabling it still requires explicit `resume-network --live` before any automatic adapter call.
- `network_access.command_timeout_seconds` bounds each local adapter invocation (default `10`). Timeout, malformed JSON, or unreadable state fails closed. A non-actionable adapter also fails closed when it needs reconciliation; an already-consistent adapter needs no mutation.
- `balance.metric` is currently `remaining`: total bytes minus upload and download bytes.
- `balance.deadband_gib` keeps the current provider when its remaining quota is within the configured gap of the leader, avoiding small-change oscillation.
- `balance.emergency_reserve_gib` removes a low-reserve provider from normal balancing while retaining it for real-probe emergency rescue until exhausted or expired.
- `profiles.fallbacks[].quota_cycle.next_reset_at` is an optional operator-provided anchor, not a claim that the provider reported an exact reset timestamp. When `balance.reset_aware.enabled` is true, ordinary days still use remaining-quota balance; inside `deadband_reference_days` of either reset, the switcher prioritizes `(remaining - emergency reserve) / days until reset` so quota that will reset sooner is not unnecessarily stranded.
- Standard `subscription-userinfo` usually exposes only upload, download, total, and expiry—not reset time. The switcher therefore persists fresh usage snapshots. A sufficiently large counter drop on a newer profile snapshot is recorded as `usage_drop_observed`, and the next monthly reset is projected from that observation. This is bounded to the first refresh date after reset, not second-level billing truth.
- Quota metadata comes from Clash Verge's cached `profiles.yaml` fields `extra.upload`, `extra.download`, `extra.total`, `extra.expire`, and `updated`. The switcher never scrapes a provider dashboard.
- Unknown or stale quota is fail-closed for normal balancing, but the provider may remain emergency-only if its cached profile exists and a node passes a real delay probe.
- `regions.order` defines the region tiers. Provider order is evaluated inside each tier, so the default is preferred-provider US, alternate-provider US, preferred-provider Singapore, and so on.
- `regions.excluded_name_pattern` is enforced by the builder. The example excludes Hong Kong as a demonstration; customize it for regions your applications cannot use.
- `logging.include_node_names` defaults to `false`. Interactive `status` and `health` still show local node readback because that is necessary to verify actual routing.
- The fallback matcher currently supports inline `proxies`. Proxy-provider-only profiles are not yet imported.

## Selection timing and known limitations

- The watcher polls on the configured interval, but it does not benchmark nodes on every poll. It applies on network-identity change or detected runtime/policy drift.
- For other Wi-Fi, the switcher normally orders providers by remaining quota with a deadband. Inside the configured pre-reset window it uses reset pressure while preserving an emergency reserve, then tries each configured region tier and provider in order. Within a branch it probes candidates concurrently and uses the fastest reachable node.
- Node stickiness retains the current node when it is within both the configured absolute delay and ratio of the fastest result. This limits needless selector churn.
- If every candidate in every allowed region times out, the apply fails and restores the selector snapshot. It never enters an excluded region.
- A timeout is node-health evidence, not quota evidence. Quota and node reachability remain separate signals.
- The circuit breaker limits repeated automation damage, but it cannot make an unavailable subscription usable. It deliberately hands control back to the operator.
- The runtime builder currently imports inline fallback `proxies`; proxy-provider-only profiles remain unsupported.

## Updating subscriptions

The watcher detects newer profile cache files and rebuilds the wrapper. Run the strict health check after profile changes:

```bash
./bin/mihomo-wifi-switcher health
```

If a profile schema changed or the pinned node disappeared, the rebuild fails without silently switching to an unintended branch. Update the private config, run `prepare`, then apply once with `--live`.

## Rollback and removal

Emergency rollback while keeping the installation files:

```bash
./bin/manage-launch-agent rollback --live
```

Remove automatic startup while preserving a backup of the plist:

```bash
./bin/manage-launch-agent uninstall --live
./bin/manage-control-center uninstall --live
```

You can also run the switcher rollback directly if no LaunchAgent is active:

```bash
./bin/mihomo-wifi-switcher rollback --live
```

## Testing

The tests use only synthetic profiles and documentation-only IP ranges:

```bash
./tests/run-all.sh
```

They cover dry-run policy and fail-closed behavior, multi-provider runtime construction, excluded-region filtering, remaining-quota balance and deadband behavior, US/Singapore/other failover, all-timeout rollback, live API readback, independent layered manual takeover, adapter fail-closed behavior, per-layer circuit breakers, LaunchAgent/control-center rendering, Swift type checking, and release-safety checks. They do not claim compatibility with every subscription schema or replace a physical Wi-Fi transition test on your Mac.

## Privacy checklist before publishing a fork

1. Keep `config/config.json` ignored.
2. Never add generated runtime YAML, manifests, logs, cached profiles, or screenshots.
3. Search the full Git history for real SSIDs, profile/group/node names, URLs, tokens, endpoints, and absolute user paths.
4. Run `./tests/run-all.sh` from a clean checkout.
5. Inspect `git diff --cached` before every release.

## License

MIT. See [LICENSE](LICENSE).
