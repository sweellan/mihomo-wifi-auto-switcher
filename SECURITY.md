# Security and privacy

This project intentionally keeps private VPN material out of the repository.

## Never commit

- `config/config.json`
- subscription URLs or tokens
- generated Mihomo runtime YAML
- cached Clash Verge profiles
- real Wi-Fi, profile, group, or node names
- proxy server addresses, credentials, or API secrets

The generated runtime YAML necessarily contains local proxy definitions. The
switcher writes it under Clash Verge's application-data directory with mode
`0600`; it does not belong in source control.

## Local attack surface

The watcher can change the active Mihomo configuration through a local Unix
socket. Treat `--live`, LaunchAgent installation, and rollback as privileged
local operations. Review your local `config/config.json` before enabling them.

An optional `network.identity_script` is executed as the current user. Only
configure an absolute path to a script you control and have audited.

## Reporting a vulnerability

Please open a private security advisory in the eventual hosting repository.
Do not include real subscription data, generated runtime files, or proxy
credentials in a public issue.
