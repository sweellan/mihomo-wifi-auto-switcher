# Security and privacy

This project intentionally keeps private VPN material out of the repository.

## Never commit

- `config/config.json`
- subscription URLs or tokens
- generated Mihomo runtime YAML
- cached Clash Verge profiles
- real Wi-Fi, profile, group, or node names
- proxy server addresses, credentials, or API secrets
- private network-access adapter paths, sources, logs, or screenshots

The generated runtime YAML necessarily contains local proxy definitions. The
switcher writes it under Clash Verge's application-data directory with mode
`0600`; it does not belong in source control.

## Local attack surface

The watcher can change the active Mihomo configuration through a local Unix
socket. Treat `--live`, LaunchAgent installation, and rollback as privileged
local operations. Review your local `config/config.json` before enabling them.

Use `./bin/mihomo-wifi-control pause` before manually managing routes in Clash
Verge. Manual hold is persisted under the private runtime directory and takes
priority over the watcher. Restoring automatic write permission requires
`resume --live`; a failed apply or readback returns to manual hold. Repeated
watcher failures also open a circuit breaker and enter manual hold.

The optional network-access adapter is separate from Mihomo routing. Do not
submit an adapter that contains VPN, system-proxy, browser, corporate-network,
or vendor-specific behavior to this repository. Keep it private, use an
absolute path you control, and review [the adapter contract](docs/network-access-adapter.md)
before enabling it. The controller invokes it without a shell and requires a
fresh valid readback before it grants automatic mode, but the adapter remains
trusted local code.

The menu-bar control center runs as the current user and invokes the repository's
local control scripts. Install it only from a checkout you trust. Its Spotlight
launcher stores the absolute path to that local control script and private config
inside the locally built app bundle; those generated app bundles must not be
committed or redistributed as if they were portable binaries.

Interactive `status`, `health`, and the menu bar intentionally display local
branch/node names so an operator can verify the real route. Treat copied status
JSON and screenshots as private operational material even though event logs omit
node names by default.

An optional `network.identity_script` is executed as the current user. Only
configure an absolute path to a script you control and have audited.

## Reporting a vulnerability

Please open a private security advisory in the eventual hosting repository.
Do not include real subscription data, generated runtime files, or proxy
credentials in a public issue.
