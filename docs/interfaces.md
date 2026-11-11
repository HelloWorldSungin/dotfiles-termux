# Interfaces for later slices

Small on purpose: later slices (files, tunnels, profiles, notifications, ...) add subcommands and config keys on top of this. There is no framework, control plane or daemon.

## Layout

```
bin/fm                 dispatcher: validates the command name, exec's libexec/fm-<name> with sh
libexec/fm-<name>      one file per subcommand (run with `sh`, so no shebang or exec bit)
lib/fm-common.sh       sourced helpers: exit codes, config, validation, fm_ssh, session check
```

A new command is a new `libexec/fm-<name>` file whose name matches `[a-z-]+`. It starts with `. "${FM_ROOT:?run through bin/fm}/lib/fm-common.sh"`, calls `fm_load_config` and `fm_require_target`, and reaches the host only through `fm_ssh`.

## Rules every slice follows

- All SSH goes through `fm_ssh tty|notty <words...>`. It puts `--` before the host and sets `ClearAllForwardings=yes`. A slice that needs forwarding (fm-port, Lavish) must add its own narrowly scoped, loopback-only `ssh -L` call with its own tests and review; it does not weaken `fm_ssh`.
- Remote words are validated against a fixed character set before use. Never build a remote command from unvalidated input, and never use `eval`.
- Config is parsed, never sourced. Adding a key means: one line in the `fm_load_config` case, one default, one validation, one line in `fm config`, one line in `config/fm.conf.example`.
- Never start, create, stop or restart a Herdr session or server. Anything that attaches goes through `fm_session_check` first.
- No reverse SSH, no listeners on the device, no background process owned by fm.
- Tests extend `tests/fixtures/bin/ssh` (fake) and add a bats file. A slice's tests must run with no network and no real credentials.

## Configuration keys (slice A)

File: `${XDG_CONFIG_HOME:-~/.config}/fm/config`, or `$FM_CONFIG`. Environment variables of the same name win.

| Key | Required | Default | Rule |
| --- | --- | --- | --- |
| `FM_HOST` | yes | none | SSH alias or `user@host`: letters, digits, `. _ @ -`, starts with a letter or digit |
| `FM_SESSION` | yes | none | existing Herdr session name: letters, digits, `. _ -`, starts with a letter or digit, at most 64 chars; `default` is Herdr's default session |
| `FM_HERDR_BIN` | no | `herdr` | plain command or path on the host: letters, digits, `. _ / ~ + -`, no leading `-` |
| `FM_CONNECT_TIMEOUT` | no | 10 | 1-120 seconds |
| `FM_KEEPALIVE_INTERVAL` | no | 15 | 1-300 seconds (`ServerAliveInterval`) |
| `FM_KEEPALIVE_COUNT` | no | 3 | 1-20 (`ServerAliveCountMax`) |
| `FM_RECONNECT_ATTEMPTS` | no | 5 | 0-50 consecutive failures before giving up; 0 disables reconnecting |
| `FM_RECONNECT_DELAY` | no | 3 | 1-60 seconds between attempts |

An attach that ran for 60 seconds or more counts as healthy and resets the attempt counter.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | success (also a normal Herdr detach) |
| 1 | unexpected failure, including a non-transport failure of the remote attach |
| 2 | usage or configuration error |
| 3 | remote precondition failed: session not running, herdr missing, or an answer that could not be parsed |
| 4 | SSH transport failure (ssh exit 255) after the reconnect budget |
| 5 | missing local dependency (ssh, Termux:API) |
| 130 and other values above 128 | ssh was killed by a signal; passed through |

Messages go to stderr prefixed `fm:`. `fm status` prints one line on stdout when the session is running.
