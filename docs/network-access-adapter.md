# Optional network-access adapter

The switcher's built-in responsibility is **Mihomo routing**: choosing a
profile/branch and node. It deliberately does not bundle VPN, TUN, system
proxy, browser, corporate-network, or vendor-specific logic.

If a separate local network-access policy is useful on your Mac, opt in with
an adapter that you own and audit:

```json
"network_access": {
  "enabled": true,
  "adapter_path": "/absolute/path/to/your-adapter",
  "command_timeout_seconds": 10
}
```

`enabled` defaults to `false`. Enabling the configuration alone does not grant
automation permission: the network-access layer begins as `disabled` until an
explicit `resume-network --live` succeeds.

## Protocol

The adapter must be an absolute executable path owned and reviewed by the
local operator. It receives exactly one of these commands:

```text
your-adapter status
your-adapter apply --live
```

Each successful command must emit one JSON object with this minimum shape:

```json
{
  "schema": "mihomo-wifi-network-adapter/v1",
  "readable": true,
  "actionable": true,
  "consistent": true,
  "state": "your adapter-defined state",
  "summary": "short human-readable local status"
}
```

`state` may instead be a JSON object or array. Do not put credentials, tokens,
or secrets in `state` or `summary`: interactive status can be copied from the
menu bar.

The meanings are intentionally narrow:

| Field | Meaning |
|---|---|
| `readable` | The adapter could safely inspect its current local state. |
| `actionable` | The adapter permits a live `apply` now. |
| `consistent` | Its current state already matches the adapter's own desired policy. |
| `state` | Adapter-defined, structured local state for operator readback. |
| `summary` | Short operator-facing explanation without sensitive data. |

When the layer is automatic, the switcher first calls `status`. It invokes
`apply --live` only when the response is valid, `readable` and `actionable` are
true, and `consistent` is false. It then calls `status` again and requires
`readable: true` and `consistent: true`. An unreadable, invalid, timed-out, or
non-actionable adapter fails closed: no live adapter mutation is attempted.
If it is already consistent, no `apply` is needed, even when `actionable` is
false.

The switcher launches the adapter without a shell and suppresses its stderr so
an accidental diagnostic cannot leak into its logs. The adapter is still
trusted local code; do not point it to downloaded or writable-by-others files.

## Independent control layers

The control center and `bin/mihomo-wifi-control` expose two separate layers:

| Layer | It controls | Manual takeover guide |
|---|---|---|
| **Mihomo routing** | Wi-Fi-driven profile/branch and node selection | Pause it, then select the route in your Mihomo-compatible app. |
| **Network-access adapter** | Only the policy implemented by your local adapter | Pause it, then operate that adapter or its own application directly. |

`pause-route` and `resume-route --live` never call the adapter. `pause-network`
and `resume-network --live` never change a Mihomo selector. Each layer has its
own persisted mode, failure count, backoff, and circuit breaker.

`pause` and `resume --live` remain global safety controls: `pause` affects both
layers and stops the LaunchAgent watcher. `resume --live` starts the watcher
and attempts each configured layer independently; a `resume_partial` result
leaves only the failing layer manual (the direct switcher command exits
nonzero for that partial result). Layer-specific commands intentionally do not
start or stop launchd. If a previous global pause stopped the watcher, either
use global resume or start the LaunchAgent after choosing the desired layer
modes.

## Minimal adapter example

The repository test fixture implements only a synthetic state file and exists
to test the protocol. A real adapter may manage a VPN client, a system setting,
or another local mechanism, but that policy is outside this project. Keep the
adapter in a private location, version it separately, and test `status` before
allowing it to run automatically.
