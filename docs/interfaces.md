# Interfaces for later slices

Small on purpose: later slices (files, tunnels, profiles, notifications, ...) add subcommands and config keys on top of this. There is no framework, control plane or daemon.

## Layout

```
bin/fm                 dispatcher: validates the command name, exec's libexec/fm-<name> with sh
libexec/fm-<name>      one file per subcommand (run with `sh`, so no shebang or exec bit)
lib/fm-common.sh       sourced helpers: exit codes, config, validation, fm_ssh, session check
```

A new command is a new `libexec/fm-<name>` file whose name matches `[a-z-]+`. Remote commands start with `. "${FM_ROOT:?run through bin/fm}/lib/fm-common.sh"`, call `fm_load_config` and `fm_require_target`, and reach the host only through `fm_ssh`.

## Rules every slice follows

- Read-only status SSH uses one route from the parsed device-local fm config: the file's `FM_HOST` alias plus literal `FM_HOSTNAME`, `FM_SSH_USER`, and `FM_KEY_NAME` under `~/.ssh`. `fm_ssh <words...>` passes them through OpenSSH's `-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, and `IdentityAgent=none` options. No general user or system SSH config or agent identity is inherited. Missing values, a mismatched alias, tokens, and wildcard patterns are refused before a connection; a syntactically valid but wrong destination cannot be identified from source alone. `fm_ssh` puts `--` before the alias and sets `ClearAllForwardings=yes`. A slice that needs forwarding (fm-port, Lavish) must add its own narrowly scoped, loopback-only `ssh -L` call with its own tests and review.
- Remote words are validated against a fixed character set before use. Never build a remote command from unvalidated input, and never use `eval`.
- Config is parsed, never sourced. Adding a key means: one line in the `fm_load_config` case, one default, one validation, one line in `fm config`, one line in `config/fm.conf.example`.
- Never start, create, stop or restart a Herdr session or server. `fm_session_check` is read-only status and cannot authorize a later launch-or-attach command. Attachment requires a supported atomic attach-only capability; until then `fm attach` exits 6 without SSH.
- No reverse SSH, no listeners on the device, no background process owned by fm.
- Tests extend `tests/fixtures/bin/ssh` (fake) and add a bats file. A slice's tests must run with no network and no real credentials.

## Configuration keys (slice A)

File: `${XDG_CONFIG_HOME:-~/.config}/fm/config`, or `$FM_CONFIG`. `FM_CONFIG`, `FM_HOST`, `FM_SESSION`, and `FM_HERDR_BIN` accept environment overrides, including explicit empties. Route destination, login, and key name are file-only. Empty required values are refused before SSH.

| Key | Required | Default | Rule |
| --- | --- | --- | --- |
| `FM_HOST` | yes | none | One SSH alias: letters, digits, `. _ -`, starts with a letter or digit; an environment value must match the file's alias before status connects |
| `FM_HOSTNAME` | status | none | File-only literal Twingate resource address: letters, digits, `. _ : -`, starts with a letter or digit |
| `FM_SSH_USER` | status | none | File-only plain host login name: letters, digits, `. _ -`, starts with a letter, digit or underscore |
| `FM_KEY_NAME` | status | none | File-only existing readable device key filename in `~/.ssh`: letters, digits, `. _ -`, starts with a letter or digit |
| `FM_SESSION` | yes | none | existing Herdr session name: letters, digits, `. _ -`, starts with a letter or digit, at most 64 chars; `default` is Herdr's default session |
| `FM_HERDR_BIN` | no | `herdr` | plain command or path on the host: letters, digits, `. _ / ~ + -`, no leading `-` |

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | success |
| 1 | unexpected failure |
| 2 | usage or configuration error |
| 3 | remote precondition failed: session not running, herdr missing, or an answer that could not be parsed |
| 4 | SSH transport failure (ssh exit 255) on a status check |
| 5 | missing local dependency (ssh, Termux:API) |
| 6 | attach-only capability unavailable; no SSH call made |

Messages go to stderr prefixed `fm:`. `fm status` prints one line on stdout when the session is running.
