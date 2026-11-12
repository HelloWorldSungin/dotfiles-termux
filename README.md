# dotfiles-termux

Android/Termux console foundation for reaching the Firstmate host (CT110) from a Galaxy Z Fold in DeX and a Xiaomi Pad 8 Pro. The intended route is **outbound** SSH over the existing Twingate path to the **already-running** Herdr session. Exact-instance attachment is implemented in `fm attach` but not yet proven on a device or against the host's installed Herdr. There is no sshd or reverse SSH; local web access uses the managed loopback forwards described below.

## Status

This includes foundation slice A plus source-only web tunnel management, files and photos, and exact-instance attachment: bootstrap, outbound status, local clipboard fallback, a tracer plan, file push/pull with Android picker/share hooks and screenshot upload, and `fm attach` wired to Herdr's `attach-existing` capability. **Attachment is implemented in source but not proven on any device**, and the Herdr **currently installed on the host (0.9.5) predates the capability**, so against today's host `fm attach` still refuses (exit 6) after read-only discovery. The no-start guarantee takes priority: fm never sends a command that can start or create a session. CI checks scripts against fakes; no device, OSC 52, keyboard, paste, Twingate, file transfer, or real Herdr behavior has been verified. The on-device checks in [docs/tracer.md](docs/tracer.md) are **NOT RUN**; attach-dependent checks stay blocked until a host Herdr with the capability exists and the tracer runs.

Out of scope for these slices (tracked in the parent plan, not retired): a boot-time tunnel (pending attended biometric/key semantics), device profiles and shortcuts, biometric key storage, notifications, dictation notes, backup/restore, background synchronization.

## What you must do by hand

The shell bootstrap cannot and does not do these:

1. Install **Termux** and **Termux:API** on the device from the same source (F-Droid or the official GitHub releases). Mixing sources breaks the add-on because the signing keys differ. Android's install, signing-source and permission prompts are yours to answer.
2. Install the Twingate Android app and sign in, so the host is reachable.
3. Get this private repository onto the device (authenticated clone). Authentication is outside this repo.
4. Create a device SSH key and enroll its public half on the host. `bootstrap.sh` never generates, copies or edits keys or `~/.ssh`. Enrollment is a host security change and needs its own authorization.
5. Make sure the Herdr session you want exists on the host before future attach testing. `fm` will not create it.

## Install (on the device, in Termux)

```sh
git clone <this-repo-url> ~/dotfiles-termux
cd ~/dotfiles-termux
sh bootstrap.sh --dry-run   # prints the plan, changes nothing
sh bootstrap.sh
```

`bootstrap.sh` refuses to run anywhere except Termux (it checks `uname -o` is Android and `$PREFIX` is `.../com.termux/files/usr`), and does so before any change. It is safe to re-run: a second run changes nothing. It:

- installs `zsh`, `openssh`, `termux-api`, `jq` from the stock Termux repositories, only if missing (no upgrades, no repository changes);
- sets zsh as the login shell if it is not already;
- adds a marked block to `~/.zshrc` (puts `bin/` on `PATH`) and to `~/.termux/termux.properties` (pins [Termux's stock extra-keys layout](https://github.com/termux/termux-app/blob/master/termux-shared/src/main/java/com/termux/shared/termux/settings/properties/TermuxPropertyConstants.java#L1568-L1573), including the `|` popup on `-`, with terminal controls unchanged);
- creates `~/.config/fm/config` from [config/fm.conf.example](config/fm.conf.example) only if absent (mode 600).

Existing files are preserved: only the marked block is replaced or removed, the first change to a file saves `<file>.dotfiles-termux.bak` (never overwritten later), a symlinked target is skipped with a warning, and damaged markers are left alone. An unmanaged `extra-keys` setting wins even if added after the first run; bootstrap removes its own block and leaves unmanaged settings untouched. Restart Termux after the first run so the login shell and properties apply.

If Termux `chsh` is missing, fails, or does not persist an executable zsh target, bootstrap finishes the other safe setup steps but exits 1 with a zsh setup warning. Install or repair `termux-tools`, then rerun bootstrap; a successful rerun leaves the completed steps unchanged.

Then edit `${XDG_CONFIG_HOME:-~/.config}/fm/config` (it stays on the device, untracked). Set one `FM_HOST` alias, the literal Twingate resource address in `FM_HOSTNAME`, the host login in `FM_SSH_USER`, the device key filename under `~/.ssh` in `FM_KEY_NAME`, and `FM_SESSION`. `fm status` refuses missing, unreadable, syntactically invalid, or mismatched route values before connecting; the configured key file must exist and be readable. It gives these values to OpenSSH with `-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, and `IdentityAgent=none`. General user and system SSH settings and agent identities are not inherited. Source checks cannot establish that a real connection traverses Twingate or authenticates CT110.

### Files and photos (source only; real device behavior NOT RUN)

The file commands reuse the same single validated SSH route as `fm status`, one file per SSH stream, and never require a running Herdr session. There is no background synchronization, no separate SFTP app, no remote helper or service: the remote side runs the standard `cat`, `cksum`, `mktemp`, `rm` and `test` through a POSIX-compatible login shell, plus an inline native publication operation through an already available Python 3 runtime. No program is copied or installed on the host. Names with spaces, Unicode, quotes or shell metacharacters travel as literal single-quoted paths and cannot split, glob or execute anything remotely; names with control characters (newline, tab) are refused before connecting.

Uploads compare the staged payload's POSIX `cksum` checksum and byte count with the source before attempting publication. A disconnected input pipe reaching EOF cannot publish a truncated upload. Downloads require both a successful SSH result and a successful local staging write before publication, so a full disk or quota error cannot publish or share a partial copy. Sources are only read; downloads use mode 644; modes and timestamps are not preserved and resume is not implemented.

Transfers never replace existing files, directories or symlinks. A collision returns exit 7; screenshots alone retry with a numbered suffix. Unsupported environments refuse with exit 6, and bootstrap does not install the required Python runtime. See [the native publication contract](docs/interfaces.md#native-publication-contract) for runtime requirements, staging and filesystem support, and [the transfer reference](docs/interfaces.md#files-and-photos-slice-b) for collision handling and failure codes.

If an upload loses its SSH status, the attempted destination may already contain the complete file. Push identifies that destination, confirms only earlier `pushed` results, and leaves later files unattempted. Screenshots identify the exact attempted name, including its suffix. Check the destination before retrying; a screenshot retry can create a duplicate under a new suffix.

`fm pick save LOCAL_NAME` requests the Android document picker and prints an absolute pending path inside a new private `fm-pick-*` directory beside `LOCAL_NAME`. It uses the basename you provide, such as `photo.jpg`, because the API does not expose the original document name. The directory stays after CLI exit, cancellation, launch error, timeout, interruption or a failed partial copy. A launch return does not establish selection, copy completion, or cancellation, and fm never uploads automatically. After the picker finishes, inspect the local copy and explicitly choose a completed file for `fm push FILE REMOTE_DIR`. Do not upload a still-pending or failed partial copy. Remove the disclosed staging directory manually only after the picker is finished. No SSH configuration is needed for the local picker request.

`fm share REMOTE LOCAL_DIR` downloads through `fm pull` into an existing directory you explicitly choose, retaining the remote basename and extension for Android's display name and MIME detection. It requests `termux-share -a send` with the chooser enabled. The local copy is retained on success, API failure, timeout, interruption, and CLI exit; fm prints its location and never automatically deletes it. Remove it manually only after recipients finish using it. A successful CLI return confirms only that the request returned, not recipient delivery or share-sheet selection. Download collisions and failures never open the sheet; unsupported publication refuses before the share request.

`fm shot` picks the newest image directly under `~/storage/pictures/Screenshots` or `~/storage/dcim/Screenshots` (run `termux-setup-storage` once) and needs `FM_UPLOAD_DIR` in the config or an explicit `REMOTE_DIR`; the remote directory must already exist, fm never creates directories on the host.

Source tests exercise native publication on an isolated Linux filesystem, controlled failure injection, asynchronous picker events and retained share recipients. Real gallery, share-sheet, storage-picker, SSH-over-Twingate and screenshot-directory behavior on the actual devices is **NOT RUN**; the checklist lives in [docs/tracer.md](docs/tracer.md).

## Using fm

```
fm attach   attach the full interface to the exact running instance (interactive)
fm status   read-only: is the configured session running?
fm clip     get|set the Android clipboard via Termux:API (local fallback)
fm push     upload files to an existing remote directory (never overwrites)
fm pull     download one remote file (never overwrites)
fm pick     save to retained picker staging; upload separately after verification
fm share    retain a download in LOCAL_DIR and request the Android share sheet
fm shot     upload the newest device screenshot (renames on collision)
fm config   print the resolved configuration (no network)
fm port     add|list|delete loopback-only SSH tunnels to host dev ports
```

Configuration is `KEY=VALUE` lines, parsed (never sourced). See the [configuration reference](docs/interfaces.md#configuration-keys) for per-command requirements, environment overrides and validation, and the [exit-code reference](docs/interfaces.md#exit-codes) for command outcomes.

### Attach safety boundary

`fm attach` implements exact-instance attachment against Herdr's `attach-existing` capability, in two phases over the one dedicated device route: a read-only `herdr session list --json` lookup that must find `FM_SESSION` running **and** publishing a 32-hex `instance_id`, then a single interactive `herdr attach-existing --session <name> --instance-id <id>` call on a forced remote PTY. The instance id is generated per server process from OS entropy; a name, pid, socket path or protocol version can never stand in for it.

The safety boundary is structural, not a precheck race: the connected server verifies the expected instance on that same connection before the client accepts input or draws anything, so a session replaced between discovery and attach is refused (`instance_mismatch`), and fm never retries, falls back, or reconnects to a replacement by itself. `herdr session attach` and a bare `herdr` launch (both launch-or-attach) are never sent. A host whose Herdr predates the capability publishes no instance id; `fm attach` refuses it with exit 6 and sends no attach command - this is today's installed 0.9.5 host. Native exit statuses are mapped onto fm's contract (see [docs/interfaces.md](docs/interfaces.md)): mismatch and unavailable are exit 3, an unverifiable server is exit 6, loss without detach is exit 1, an SSH drop is exit 4.

`fm attach` needs fm's stdin and stdout to be a terminal and refuses with exit 2 before any SSH call otherwise. `fm status` uses the same `ssh -T <alias> herdr session list --json` read-only status check as before, and is never treated as authorization for a launch-or-attach command. `ClearAllForwardings=yes` prevents an SSH config forwarding rule from creating a tunnel on either call.

Reconnect after a network drop and remote Ctrl+C behavior are not claimed until attachment is tested on a device: a fresh `fm attach` run re-reads the instance id and only ever attaches to the exact instance that is running then.

### Web tunnels (`fm port`)

`fm port add NAME LOCAL_PORT REMOTE_PORT` starts one SSH local forward from this device's loopback to the configured host's loopback, for opening a host dev port (Lavish) in Android Chrome as `http://127.0.0.1:LOCAL_PORT`. `fm port list` and `fm port delete NAME` manage it. The forward is exactly `-L 127.0.0.1:LOCAL:127.0.0.1:REMOTE`: there is no way to ask fm for a public, LAN, wildcard or reverse forward, and `ExitOnForwardFailure=yes` makes a refused bind fail loudly. The tunnel ssh call uses the same file-only route values as `fm status` (`-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, `IdentityAgent=none`); no general SSH config or agent identity is inherited, and no forwarding is inherited or silently cleared.

To change or restart a live tunnel, explicitly `fm port delete NAME` before adding the desired route. `list` and `delete` work even if the config or key is gone. See the [tunnel reference](docs/interfaces.md#fm-port-tunnels) for state, ownership checks, conflicts, failure recovery and path limits. The device checklist is section H of [docs/tracer.md](docs/tracer.md), currently **NOT RUN**.

## Clipboard model (what is designed, not what is proven)

- **Herdr to Android, pending attachment:** a future attach path with a TTY would allow Herdr to emit OSC 52 (`ESC ] 52 ; c ; <base64> BEL`) to Termux. Whether Termux transfers that to Android is unverified. Mouse-drag select and copy mode are planned tracer checks.
- **Android to Herdr, pending attachment:** ordinary terminal paste into a focused pane. Which gesture or shortcut works on each device (long-press menu, Ctrl+Alt+V, Ctrl+Shift+V, mouse right-click in DeX) is unverified. Image paste is not part of this path.
- **Fallbacks:** Termux's own text selection on the visible screen, and `fm clip set|get` for the local Android clipboard. `fm clip` needs the Termux:API app (manual) and is a local helper only, not something deployed on the host.
- **Terminal controls:** the managed zsh configuration is expected to preserve Ctrl+C and Ctrl+V. Source tests check its effect on terminal settings and zsh key bindings; actual hardware and on-screen behavior still needs device testing.

## Checks

| Layer | Command or doc | Proves | Does not prove |
| --- | --- | --- | --- |
| Source/CI | `make check` (lint, `bats tests` under dash and bash; runs in GitHub Actions) | Bootstrap idempotence and non-Termux refusal, argument/path/config handling, read-only status SSH, attach discovery/exit mapping and refusal against fakes, local clipboard behavior, file push/pull/pick/share/shot against fake transport, picker and share peers, loopback tunnel add/list/delete against a fake transport including conflicts, stale state, ownership refusal and exact-owned cleanup | Anything about Android, Termux, Herdr, Twingate or the real host |
| Device tracer | [docs/tracer.md](docs/tracer.md), one device first | Intended to test OSC 52, paste, Ctrl+C/V, attach, reconnect, no-creation on the real host once attachment is supported | Not run; attach-dependent steps blocked |
| Device matrix | Fold cover, Fold DeX, Xiaomi Pad 8 Pro in [docs/tracer.md](docs/tracer.md#test-matrix) | Per-device results | Not run yet |

`make check` needs `shellcheck`, `bats`, `zsh`, `script`, `python3`, `jq`, OpenSSH, and a C compiler (`cc`) for the native publication fault fixture. The tests use fake connection and device commands in a sandboxed `HOME`; local `ssh -G -F none` inspects the explicit route options without connecting. They cannot reach a real host, device setting, credential or Herdr process.

## Known limitations

- Not run on any device. Every device-dependent claim above is an expectation until the tracer records a result.
- The `session list --json` format is taken from Herdr 0.9.5 source (plus the `instance_id` field of the exact-instance capability). If a future Herdr changes it, `fm` fails closed (exit 3) rather than guessing; re-run the tracer after Herdr upgrades.
- Exact-instance attach is implemented in source only. The Herdr installed on the host today (0.9.5) predates the capability, so on the current host `fm attach` refuses with exit 6 after read-only discovery; attaching for real needs a host Herdr that supports `attach-existing`, plus device testing that has not happened.
- `fm port` tunnels are verified only against fake transports in CI. Real bind conflicts, reconnect latency, Termux restarts and Android Chrome reachability are unverified (tracer section H, NOT RUN); a working desktop Kay tunnel proves nothing about this device.
- `fm` is POSIX `sh`; zsh is the interactive shell, not the script language.
- Remote `herdr` must be findable by a non-interactive SSH command. If it is not on that `PATH`, set `FM_HERDR_BIN` (for example `~/.local/bin/herdr`).
- Transfers require native Linux no-replace rename support and an existing Python 3 runtime with ctypes on the publishing side. Unsupported systems refuse without falling back. Android shared storage is not assumed to support the operation until the device checklist records it. A disconnected upload can leave a hidden `.fm-*` temp; no partial final name is published. Cleanup errors can report failure after publication.
- The stock picker has no authoritative completion channel; `fm pick save` only stages a request, and the user must verify a completed local copy before a separate upload. `fm share` cannot observe selection, cancellation or recipient delivery after activity launch. The screenshot directory layout (`Pictures/Screenshots` vs `DCIM/Screenshots`) is assumed from stock Android, Samsung and Xiaomi conventions and is not device-verified.

## Future execution prerequisites

Separate authorization is needed for: installing and configuring the real device, creating and enrolling a device key on the host, any change to the host's sshd/Twingate/Herdr/services, and starting a Herdr session on the host. None is part of this repository's source delivery.
