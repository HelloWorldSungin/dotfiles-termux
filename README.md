# dotfiles-termux

Android/Termux console for reaching the Firstmate host (CT110) from a Galaxy Z Fold in DeX and a Xiaomi Pad 8 Pro. The device opens an **outbound** SSH connection over the existing Twingate path and attaches to the **already-running** Herdr session. Nothing connects into the device: no sshd, no reverse SSH, no listener, no daemon.

## Status

This is foundation slice A: bootstrap, `fm attach`, and a clipboard tracer. It is **source-ready, not device-verified**. CI proves the scripts behave against fakes. It does not prove that Termux receives OSC 52, that Android pastes the way a shortcut suggests, that a key is enrolled, or that a real attach works. Those are the on-device checks in [docs/tracer.md](docs/tracer.md), all currently **NOT RUN**.

Out of scope for this slice (tracked in the parent plan, not retired): file push/pull/picker/share-out, `fm-port` and Lavish dev tunnels, boot-time tunnel, device profiles and shortcuts, biometric key storage, notifications, screenshot upload, dictation notes, backup/restore.

## What you must do by hand

The shell bootstrap cannot and does not do these:

1. Install **Termux** and **Termux:API** on the device from the same source (F-Droid or the official GitHub releases). Mixing sources breaks the add-on because the signing keys differ. Android's install, signing-source and permission prompts are yours to answer.
2. Install the Twingate Android app and sign in, so the host is reachable.
3. Get this private repository onto the device (authenticated clone). Authentication is outside this repo.
4. Create a device SSH key and enroll its public half on the host. `bootstrap.sh` never generates, copies or edits keys or `~/.ssh`. Enrollment is a host security change and needs its own authorization.
5. Make sure the Herdr session you want exists on the host. `fm` will not create it.

## Install (on the device, in Termux)

```sh
git clone <this-repo-url> ~/dotfiles-termux
cd ~/dotfiles-termux
sh bootstrap.sh --dry-run   # prints the plan, changes nothing
sh bootstrap.sh
```

`bootstrap.sh` refuses to run anywhere except Termux (it checks `uname -o` is Android and `$PREFIX` is `.../com.termux/files/usr`), and does so before any change. It is safe to re-run: a second run changes nothing. It:

- installs `zsh`, `openssh`, `termux-api` from the stock Termux repositories, only if missing (no upgrades, no repository changes);
- sets zsh as the login shell if it is not already;
- adds a marked block to `~/.zshrc` (puts `bin/` on `PATH`) and to `~/.termux/termux.properties` (pins the stock extra-keys layout, nothing remapped);
- creates `~/.config/fm/config` from [config/fm.conf.example](config/fm.conf.example) only if absent (mode 600).

Existing files are preserved: only the marked block is replaced, the first change to a file saves `<file>.dotfiles-termux.bak` (never overwritten later), a symlinked target is skipped with a warning, damaged markers are left alone, and an existing unmanaged `extra-keys` setting wins over ours. Restart Termux after the first run so the login shell and properties apply.

Then edit `~/.config/fm/config` (it stays on the device, untracked) and add an alias to `~/.ssh/config` using [config/ssh_config.example](config/ssh_config.example) as a template.

## Using fm

```
fm attach   attach to the existing Herdr session; reconnects after a dropped link
fm status   read-only: is the configured session running?
fm clip     get|set the Android clipboard via Termux:API (local fallback)
fm config   print the resolved configuration (no network)
```

Configuration is `KEY=VALUE` lines, parsed (never sourced), with environment variables of the same name overriding the file. `FM_HOST` (an SSH alias) and `FM_SESSION` (the existing Herdr session; `default` is Herdr's default) are required and have no built-in default. Every value is validated before it can reach `ssh`. See [docs/interfaces.md](docs/interfaces.md) for the full key list, exit codes and the rules later slices follow.

### How attach stays safe

Herdr 0.9.x has no attach that refuses to start a server: `herdr session attach <name>` and bare `herdr` are launch-or-attach, and a stopped named session is created. So `fm attach` does this instead:

1. `ssh -T <alias> herdr session list --json` (read-only: it lists session directories and probes sockets);
2. only if that output shows `"running":true` for exactly the configured session, `ssh -t <alias> herdr session attach <name>`.

A session that is stopped, missing, misspelled, or an answer fm cannot parse is a refusal (exit 3), never a start. These two are the only remote commands fm ever sends; `ClearAllForwardings=yes` keeps a `RemoteForward`/`LocalForward` in your ssh config from turning it into a tunnel. After a dropped connection the check is repeated before every re-attach, so a session that stopped during an outage is not recreated.

**Known residual risk:** the check and the attach are two SSH connections, so a session that stops in the gap between them would be started by the attach. The window is short and only matters if someone stops the session at that moment. Enabling `ControlMaster`/`ControlPersist` for the alias (commented in the ssh example) makes both calls share one connection and shrinks it further. It cannot be closed completely without a Herdr option that attaches only to a running server.

Ctrl+C is not trapped by `fm` while attached: the terminal is raw inside `ssh -t`, so Ctrl+C reaches the remote program as a normal interrupt. While `fm` is waiting to reconnect, Ctrl+C stops it.

## Clipboard model (what is designed, not what is proven)

- **Herdr to Android:** with `ssh -t`, Herdr runs on the host with `SSH_TTY` set, and in that case its source writes copies as OSC 52 (`ESC ] 52 ; c ; <base64> BEL`) to the terminal. Termux is then expected to put that on the Android clipboard. Mouse-drag select (`ui.copy_on_select`, default on) and copy mode (`prefix+[`, `y`) both go through this. Leave `ui.copy_on_select` at its default: turning it off makes Ctrl+C a copy shortcut inside Herdr, which would break the interrupt.
- **Android to Herdr:** ordinary terminal paste into the focused pane. Which gesture or shortcut does this on each device (long-press menu, Ctrl+Alt+V, Ctrl+Shift+V, mouse right-click in DeX) is exactly what the tracer measures; none is promised here. Image paste is not part of this path (it needs a local Herdr client, `herdr --remote`, which is not used).
- **Fallbacks:** Termux's own text selection on the visible screen, and `fm clip set|get` for the local Android clipboard. `fm clip` needs the Termux:API app (manual) and is a local helper only, not something deployed on the host.
- **Terminal controls** are left alone on purpose: no key bindings, no `stty`, no Ctrl+C or Ctrl+V remapping in `config/`. A test fails if that changes.

## Checks

| Layer | Command or doc | Proves | Does not prove |
| --- | --- | --- | --- |
| Source/CI | `make check` (lint, `bats tests` under dash and bash; runs in GitHub Actions) | Bootstrap idempotence and non-Termux refusal, argument/path/config handling, no shell injection, fm only ever issues `session list` then `session attach`, no forwarding, no creation when the session is not running, reconnect budget | Anything about Android, Termux, Herdr, Twingate or the real host |
| Device tracer | [docs/tracer.md](docs/tracer.md), one device first | OSC 52, paste, Ctrl+C/V, attach, reconnect, no-creation on the real host | Not run yet |
| Device matrix | Fold cover, Fold DeX, Xiaomi Pad 8 Pro in [docs/tracer.md](docs/tracer.md#test-matrix) | Per-device results | Not run yet |

`make check` needs `shellcheck`, `bats` and `zsh`. The tests use fake `ssh`, `pkg`, `dpkg`, `chsh`, `uname` and Termux:API commands in a sandboxed `HOME`; they cannot reach a real host, device setting, credential or Herdr process.

## Known limitations

- Not run on any device. Every device-dependent claim above is an expectation until the tracer records a result.
- The `session list --json` format is taken from Herdr 0.9.5 source. If a future Herdr changes it, `fm` fails closed (exit 3) rather than guessing; re-run the tracer after Herdr upgrades.
- The check-then-attach race described above.
- `fm` is POSIX `sh`; zsh is the interactive shell, not the script language.
- Remote `herdr` must be findable by a non-interactive SSH command. If it is not on that `PATH`, set `FM_HERDR_BIN` (for example `~/.local/bin/herdr`).

## Future execution prerequisites

Separate authorization is needed for: installing and configuring the real device, creating and enrolling a device key on the host, any change to the host's sshd/Twingate/Herdr/services, and starting a Herdr session on the host. None is part of this repository's source delivery.
