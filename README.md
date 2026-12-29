# dotfiles-termux

Android/Termux console foundation for reaching the Firstmate host (CT110) from a Galaxy Z Fold in DeX and a Xiaomi Pad 8 Pro. The intended route is **outbound** SSH over the existing Twingate path to the **already-running** Herdr session. Exact-instance attachment is implemented in `fm attach` but not yet proven on a device or against the host's installed Herdr. There is no sshd or reverse SSH; local web access uses the managed loopback forwards described below.

## Status

This includes foundation slice A plus source-only web tunnel management, files and photos, exact-instance attachment, explicit device profiles and shortcuts: bootstrap, outbound status, local clipboard fallback, a tracer plan, file push/pull with Android picker/share hooks and screenshot upload, and `fm attach` wired to Herdr's `attach-existing` capability. **Attachment is implemented in source but not proven on any device**, and the Herdr **currently installed on the host (0.9.5) predates the capability**, so `fm attach` refuses attachment even to its running sessions; see the [compatibility refusal rules](docs/interfaces.md#attach-exact-instance). The no-start guarantee takes priority: fm never sends a command that can start or create a session. CI checks scripts against fakes; no device, OSC 52, keyboard, paste, Twingate, file transfer, Termux:Widget, or real Herdr behavior has been verified. The on-device checks in [docs/tracer.md](docs/tracer.md) and [docs/profiles.md](docs/profiles.md) are **NOT RUN**; attach-dependent checks stay blocked until a host Herdr with the capability exists and the tracer runs.

Dictation notes (`fm note`) are delivered as source; real speech recognition and microphone permission are **NOT RUN** on a device. Out of scope for these slices (tracked in the parent plan, not retired): notifications, background synchronization. An unlock-gated device key (`FM_KEY_KEYSTORE_ALIAS`) and an attended boot handoff (`fm boot`) follow the approved [design](docs/design-biometric-boot.md); they are delivered as source, and their device and host steps are **NOT RUN**.

Descoped: key-free backup and restore (N-08) was dropped from the active v1 requirements on 2026-11-12. It was never approved or started and nothing here implements it. Device profiles and shortcuts replace it in the plan; `fm profile reset` removes only the block fm wrote and the `.dotfiles-termux.bak` first-change copies are not a restore feature.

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
sh bootstrap.sh --dev       # optional: also install the tools `make check` needs
sh bootstrap.sh --herdr     # optional: also install the Herdr client and starship prompt
sh bootstrap.sh --claude    # optional: also install Claude Code (pinned claude-code-termux)
```

Setting up a new device from scratch, including Claude Code and the unlock-gated key: follow [docs/new-device.md](docs/new-device.md). It ends with a prompt you can paste into Claude Code on the new device.

`bootstrap.sh` refuses to run anywhere except Termux (it checks `uname -o` is Android and `$PREFIX` is `.../com.termux/files/usr`), and does so before any change. It is safe to re-run: a second run changes nothing. It never installs Android apps, creates or copies SSH keys, edits `~/.ssh`, touches a host or opens a port. It:

- installs `zsh`, `openssh`, `termux-api`, `jq`, `python` from the stock Termux repositories, only if the package is missing (no update/upgrade commands or repository changes);
- verifies `python3` can execute Python 3 code before shell/config changes, even when the packages were already installed. Termux's [package is named `python`](https://github.com/termux/termux-packages/blob/c967baa883a6819a4dcaff352275d6efdac2bbcc/packages/python/build.sh), not `python3`; a preexisting executable does not bypass the package check. Dry-run only prints the readiness plan and never executes Python;
- sets zsh as the login shell if it is not already;
- adds a marked block to `~/.zshrc` (puts `bin/` on `PATH`) and to `~/.termux/termux.properties` (pins [Termux's stock extra-keys layout](https://github.com/termux/termux-app/blob/master/termux-shared/src/main/java/com/termux/shared/termux/settings/properties/TermuxPropertyConstants.java#L1568-L1573), including the `|` popup on `-`, with terminal controls unchanged). A device profile you choose later with `fm profile apply` lives in that same block, and bootstrap leaves it alone;
- creates `~/.config/fm/config` from [config/fm.conf.example](config/fm.conf.example) only if absent (mode 600);
- only with `--dev`: also installs `shellcheck`, `git`, `make` and `clang` the same way, and [bats-core](https://github.com/bats-core/bats-core) v1.10.0 (the version Ubuntu 24.04 CI uses) into `~/.local`. bats has no Termux package, so `--dev` fetches it from GitHub, as `--herdr` and `--claude` do for their downloads: it clones the `v1.10.0` tag and installs only if it resolves to the pinned commit `f7defb94362f2053a3e73d13086a167448ea9133`. An existing `~/.local/bin/bats` is never replaced. Run the checks afterward with `PATH="$HOME/.local/bin:$PATH" make check`;
- only with `--herdr`: also installs `starship` and `curl` the same way, and the official static [Herdr](https://github.com/herdrdev/herdr) `herdr-linux-aarch64` v0.9.5 client into `~/.local/bin/herdr`. Herdr has no Termux package, so it is downloaded over HTTPS from the pinned release URL and installed only if its SHA-256 matches the pin in `bootstrap.sh`. Other architectures are skipped with a warning, and an existing `~/.local/bin/herdr` is never replaced. It also copies [config/starship.toml](config/starship.toml), a one-line plain-text prompt for narrow screens that needs no special font and uses no module that touches the network, to `~/.config/starship.toml` if no config exists there, and [config/herdr.toml](config/herdr.toml) (sidebar collapses to zero width, or set `sidebar_collapsed_mode` to `"compact"` to keep the narrow status rail; `prefix+z` zooms) to `~/.config/herdr/config.toml` (under `$XDG_CONFIG_HOME` when that is set, or at `$HERDR_CONFIG_PATH`), the path Herdr itself reads, if no Herdr config exists. The managed zsh config adds `~/.local/bin` to `PATH` when it exists and starts starship only when both starship and its config are present; prompt only, with no key bindings or terminal-mode changes.
- only with `--claude`: also installs `curl` and `bash` the same way, then Claude Code through the community package [gtbuchanan/claude-code-termux](https://github.com/gtbuchanan/claude-code-termux), pinned to release v2026.11.104, the one running on the Galaxy Fold (2026-11-19).
  - The earlier v2026.11.85 broke `grep` and `find` in Claude Code's Bash tool (upstream issue #112). To bump the pin, review the new release, then update `CLAUDE_TERMUX_VERSION`, `CLAUDE_DEB_URL`, `CLAUDE_DEB_SHA256`, `CLAUDE_INSTALL_URL` and `CLAUDE_INSTALL_SHA256` together, with the copies `tests/bootstrap.bats` checks them against.
  - Anthropic ships Claude Code only as glibc Linux builds, so `npm i -g @anthropic-ai/claude-code` does not run on Termux. The package downloads Anthropic's `linux-arm64` build and patches its ELF interpreter for Termux's glibc loader.
  - The release `.deb` and the `install.sh` from the release's tag commit must both match their SHA-256 pins in `bootstrap.sh` before anything runs. The installer then runs with `CLAUDE_CODE_DEB` set to the verified `.deb`.
  - **This is the one bootstrap step that changes package sources:** the installer adds Termux's glibc repository (the `glibc-repo` package).
  - The package merges `env.LD_PRELOAD` (termux-exec for Claude's subprocesses) and `autoUpdates: false` into `~/.claude/settings.json`.
  - An installed `claude-code-termux` package is left alone. Update it with `claude-code-termux-update`, never with Claude Code's own updater.
  - Non-aarch64 devices and the Google Play build of Termux are skipped with a warning.

Existing files are preserved: only the marked block is replaced or removed, the first change to a file saves `<file>.dotfiles-termux.bak` (never overwritten later), a symlinked target is skipped with a warning, and damaged markers are left alone. For properties, bootstrap replaces or removes only an intact legacy bootstrap block; other existing blocks are left untouched (see [profile ownership rules](docs/profiles.md#ownership-rules)). An unmanaged `extra-keys` setting prevents adding the bootstrap layout or causes that intact legacy block to be removed. If `~/.termux/termux.properties` does not exist but `~/.config/termux/termux.properties` does, bootstrap skips the properties step with a warning, because Termux reads only the first of the two files and a new first file would hide the second. Restart Termux after the first run so the login shell and properties apply.

If package installation fails or `python3` is missing/unusable afterward, bootstrap exits 1 before shell/config changes. Repair the Termux `python` package or `PATH` and rerun; an installed but broken runtime is not automatically reinstalled or upgraded. No Python version is pinned and no pip command or extra Python dependency is added. This basic readiness check does not establish ctypes, native syscall or filesystem support. Source fixture tests are not physical fresh-F-Droid acceptance; manually installed phone Python 3.13.13 does not prove bootstrap installation. No phone bootstrap rerun or file-transfer acceptance is claimed.

`herdr --remote HOST` attaches the local Herdr client to a host's running server (tested from this phone against CT110's 0.9.5). It reads `~/.ssh/config`, which bootstrap never edits, so add a `Host` entry yourself (HostName, User, IdentityFile, `IdentitiesOnly yes`, `ForwardAgent no`). Unlike `fm attach`, it is launch-or-attach and can offer to install, update, restart or hand off the remote server: answer no. Keep the pinned Herdr version in step with the host's; to bump it, update `HERDR_VERSION`, `HERDR_URL` and `HERDR_SHA256` together after verifying the new release. Herdr cannot paste Android clipboard images (it reads them only through desktop clipboard tools); send images as files with `fm shot` or `fm push` instead.

If Termux `chsh` is missing, fails, or does not persist an executable zsh target, bootstrap finishes the other safe setup steps but exits 1 with a zsh setup warning. Install or repair `termux-tools`, then rerun bootstrap; a successful rerun leaves the completed steps unchanged.

Then edit `${XDG_CONFIG_HOME:-~/.config}/fm/config` (it stays on the device, untracked). Set one `FM_HOST` alias, the literal Twingate resource address in `FM_HOSTNAME`, the host login in `FM_SSH_USER`, the device key filename under `~/.ssh` in `FM_KEY_NAME`, and `FM_SESSION`. Optionally, `FM_KEY_KEYSTORE_ALIAS` names an Android Keystore key that unlocks a passphrase-encrypted device key only shortly after you unlock the phone ([details](docs/interfaces.md#unlock-gated-device-key)); without it nothing changes. Creating that Keystore key and the encrypted device key is a separate, attended step that fm does not do. `fm status` and `fm attach` refuse missing, unreadable, syntactically invalid, or mismatched route values before connecting; the configured key file must exist and be readable. They give these values to OpenSSH with `-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, and `IdentityAgent=none`. General user and system SSH settings and agent identities are not inherited. Source checks cannot establish that a real connection traverses Twingate or authenticates CT110.

### Files and photos (source only; real device behavior NOT RUN)

The file commands reuse the same single validated SSH route as `fm status`, one file per SSH stream, and never require a running Herdr session. There is no background synchronization, no separate SFTP app, no remote helper or service: the remote side runs the standard `cat`, `cksum`, `mktemp`, `rm` and `test` through a POSIX-compatible login shell, plus an inline native publication operation through an already available Python 3 runtime. No program is copied or installed on the host. Names with spaces, Unicode, quotes or shell metacharacters travel as literal single-quoted paths and cannot split, glob or execute anything remotely; names with control characters (newline, tab) are refused before connecting.

Uploads compare the staged payload's POSIX `cksum` checksum and byte count with the source before attempting publication. A disconnected input pipe reaching EOF cannot publish a truncated upload. Downloads require both a successful SSH result and a successful local staging write before publication, so a full disk or quota error cannot publish or share a partial copy. Sources are only read; downloads use mode 644; modes and timestamps are not preserved and resume is not implemented.

`fm pull REMOTE` without LOCAL saves into `~/storage/downloads/termux-download/` (created if `~/storage/downloads` exists; run `termux-setup-storage` once). `fm push --recent-download [--count N] [DEST_DIR]` uploads the N (default 1, at most 50) newest files directly under `~/storage/downloads` to DEST_DIR or `FM_UPLOAD_DIR`; subdirectories, hidden files and in-progress `*.crdownload`/`*.part`/`*.tmp` downloads are skipped.

Transfers never replace existing files, directories or symlinks. A collision returns exit 7; screenshots alone retry with a numbered suffix. Unsupported environments refuse with exit 6. Bootstrap installs Termux's `python` package and checks basic `python3` execution locally; the remote host still needs its own existing Python runtime. Bootstrap success does not establish native publication support, and transfers retain all runtime and filesystem refusal checks. See [the native publication contract](docs/interfaces.md#native-publication-contract) for runtime requirements, staging and filesystem support, and [the transfer reference](docs/interfaces.md#files-and-photos-slice-b) for collision handling and failure codes.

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
fm push     upload files (or --recent-download [--count N]) to an existing remote directory (never overwrites)
fm pull     download one remote file, by default into Downloads/termux-download (never overwrites)
fm pick     save to retained picker staging; upload separately after verification
fm share    retain a download in LOCAL_DIR and request the Android share sheet
fm shot     upload the newest device screenshot (renames on collision)
fm note     dictate (or --stdin type) a note, keep it locally; --upload sends it
fm config   print the resolved configuration (no network)
fm port     add|list|renew|delete loopback-only SSH tunnels to host dev ports
fm profile  list|show|status|apply|reset an explicit Termux preset (Fold cover, DeX, tablet)
fm shortcut list|install|remove|run Termux:Widget shortcuts for fm actions
fm boot     status|install|remove the attended boot notification; Connect runs status + Lavish
```

Configuration is `KEY=VALUE` lines, parsed (never sourced). See the [configuration reference](docs/interfaces.md#configuration-keys) for per-command requirements, environment overrides and validation, and the [exit-code reference](docs/interfaces.md#exit-codes) for command outcomes.

### Dictation notes (`fm note`; real device behavior NOT RUN)

`fm note` asks the Android speech recognizer through Termux:API (`termux-speech-to-text`, final result only; needs the Termux:API app and microphone permission) and saves the text as a new private file `${XDG_DATA_HOME:-~/.local/share}/fm/notes/note-YYYYmmdd-HHMMSS.txt` (directory mode 700, file mode 600). `fm note --stdin` saves typed text instead, so the same flow works without a microphone or Termux:API. An empty or blank result, a recognizer failure, or a 120s timeout saves nothing. A same-second name gets `-1` to `-99`; nothing is ever overwritten.

`fm note --upload [REMOTE_DIR]` then uploads that saved file over the same no-replace transfer as `fm push` and `fm shot`, to `REMOTE_DIR` or `FM_UPLOAD_DIR`, retrying a remote name collision with a numbered suffix. The route and directory are validated before you are asked to speak. The local note is kept whatever the upload outcome and the error says where it is. There is no queue, retry later or background sync: a failed upload stays local until you push it yourself. The `note` widget shortcut runs `fm note --upload`. Checklist: section J of [docs/tracer.md](docs/tracer.md).

### Device profiles and shortcuts

`fm profile apply fold|fold-cover|fold-dex|tablet` selects a documented Termux preset on purpose; nothing detects hardware or applies one for you. It writes only the marked block in `~/.termux/termux.properties`, refuses to override an option you set yourself or to discard an edit you made inside the block, and `fm profile reset` takes the block out again. `fm shortcut install ID` writes Termux:Widget scripts that run `fm status`, `fm attach` (exact-instance only, with unsupported hosts refused), `fm clip get`, and the `fm port` tunnel commands; a shortcut whose fm command is missing refuses. Ctrl+C and Ctrl+V stay the terminal's literal keys, and Android clipboard actions are separate. Presets, ownership rules, attended prerequisites and the per-device checklist: [docs/profiles.md](docs/profiles.md).

### Attended boot (`fm boot`; checked on the Fold, 2026-11-18)

`fm boot install` writes one owned Termux:Boot script, `~/.termux/boot/fm-boot`, and nothing else ever creates it. After the phone boots and you unlock it, the script only posts a **Connect / Dismiss** notification. It never connects or uses a credential. Tapping **Connect** asks for your fingerprint (a presence check, not a security boundary), runs `fm status`, then opens the Lavish tunnel (`http://127.0.0.1:14387`). The notification then shows the outcome, with **Retry** on failure, for example when Twingate is not connected yet. Nothing retries by itself and no wake lock is taken. `fm boot remove` takes the script out. Installing Termux:Boot and opening it once (Android sends no boot signal to a never-opened app) are yours to do. On the Fold the notification arrives about 2 minutes after boot. On the lock screen, Connect waits for your unlock before the fingerprint prompt appears. See [the boot reference](docs/interfaces.md#fm-boot).

### Attach safety boundary

`fm attach` discovers the configured running session over the dedicated device route, then requests attachment to that exact instance through Herdr's `attach-existing` capability. See the [exact-instance contract](docs/interfaces.md#attach-exact-instance) for discovery validation, native commands, and exit mappings.

The connected server verifies the expected instance on that same connection before the client accepts input or draws anything, so a session replaced between discovery and attach is refused. fm never retries, falls back, or reconnects to a replacement by itself. `herdr session attach` and a bare `herdr` launch (both launch-or-attach) are never sent. See [Status](#status) for the installed host's capability limit.

`fm attach` needs fm's stdin and stdout to be a terminal and refuses with exit 2 before any SSH call otherwise. `fm status` uses the same `ssh -T <alias> herdr session list --json` read-only status check as before, and is never treated as authorization for a launch-or-attach command. `ClearAllForwardings=yes` prevents an SSH config forwarding rule from creating a tunnel on either call.

Reconnect after a network drop and remote Ctrl+C behavior are not claimed until attachment is tested on a device: a fresh `fm attach` run re-reads the instance id and only ever attaches to the exact instance that is running then.

### Web tunnels (`fm port`)

`fm port add NAME LOCAL_PORT REMOTE_PORT` starts one SSH local forward from this device's loopback to the configured host's loopback, for opening a host dev port (Lavish) in Android Chrome as `http://127.0.0.1:LOCAL_PORT`. `fm port list` and `fm port delete NAME` manage it, and `fm port renew` reconnects every tunnel that is down (after sleep or a network change) from its saved definition. The forward is exactly `-L 127.0.0.1:LOCAL:127.0.0.1:REMOTE`: there is no way to ask fm for a public, LAN, wildcard or reverse forward, and `ExitOnForwardFailure=yes` makes a refused bind fail loudly. The tunnel ssh call uses the same file-only route values as `fm status` (`-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, `IdentityAgent=none`); no general SSH config or agent identity is inherited, and no forwarding is inherited or silently cleared.

To change or restart a live tunnel, explicitly `fm port delete NAME` before adding the desired route. `list` and `delete` work even if the config or key is gone. See the [tunnel reference](docs/interfaces.md#fm-port-tunnels) for state, ownership checks, conflicts, failure recovery and path limits. The device checklist is section H of [docs/tracer.md](docs/tracer.md), currently **NOT RUN**.

## Clipboard model (what is designed, not what is proven)

- **Herdr to Android, pending device verification:** the implemented attach path requests a remote PTY for Herdr to emit OSC 52 (`ESC ] 52 ; c ; <base64> BEL`) to Termux. Whether Termux transfers that to Android is unverified. Mouse-drag select and copy mode are planned tracer checks.
- **Android to Herdr, pending device verification:** ordinary terminal paste into a focused pane. Which gesture or shortcut works on each device (long-press menu, Ctrl+Alt+V, Ctrl+Shift+V, mouse right-click in DeX) is unverified. Image paste is not part of this path.
- **Fallbacks:** Termux's own text selection on the visible screen, and `fm clip set|get` for the local Android clipboard. `fm clip` needs the Termux:API app (manual) and is a local helper only, not something deployed on the host.
- **Terminal controls:** the managed zsh configuration is expected to preserve Ctrl+C and Ctrl+V. Source tests check its effect on terminal settings and zsh key bindings; actual hardware and on-screen behavior still needs device testing.

## Checks

| Layer | Command or doc | Proves | Does not prove |
| --- | --- | --- | --- |
| Source/CI | `make check` (lint, the comment check's own tests, `bats tests` under dash and bash; runs in GitHub Actions) | Bootstrap idempotence and non-Termux refusal, argument/path/config handling, read-only status SSH, attach discovery/exit mapping and refusal against fakes, local clipboard behavior, file push/pull/pick/share/shot against fake transport, picker and share peers, loopback tunnel add/list/delete against a fake transport including conflicts, stale state, ownership refusal and exact-owned cleanup, profile apply/reselect/reset/refusal against a Termux settings model, shortcut install/ownership/capability refusal | Anything about Android, Termux, Termux:Widget, Herdr, Twingate or the real host |
| Device tracer | [docs/tracer.md](docs/tracer.md), one device first | Intended to test OSC 52, paste, Ctrl+C/V, attach, reconnect, no-creation on the real host once attachment is supported | Not run; attach-dependent steps blocked |
| Device matrix | Fold cover, Fold DeX, Xiaomi Pad 8 Pro in [docs/tracer.md](docs/tracer.md#test-matrix) and [docs/profiles.md](docs/profiles.md#per-device-manual-acceptance-not-run) | Per-device results | Not run yet |

`make check` needs `shellcheck`, `bats`, `git`, `zsh`, `script`, `python3`, `jq`, OpenSSH, and a C compiler (`cc`) for the native publication fault and signal fixtures (`sh bootstrap.sh --dev` installs the missing ones on a device). The tests use fake connection and device commands in a sandboxed `HOME`; local `ssh -G -F none` inspects the explicit route options without connecting. They cannot reach a real host, device setting, credential or Herdr process.

CI also runs the base branch's copy of `scripts/check-no-ai-coauthor`, so a change cannot pass by editing the script. It fails when a new commit carries a `Co-authored-by` trailer naming a recognized AI tool, by name or vendor or bot address (people who merely share a name word pass). It reads only the new commits, never older history; `make check` does not run it, because the range depends on where your commits will land. Run it locally with the range your branch adds, for example `make check-trailers RANGE=origin/master..HEAD`. It counts only trailers in the commit's final trailer block, and an unreadable range is an error, not a pass. When a new AI tool starts adding itself, extend `ai_names` or `ai_addrs` in that script; CI judges with the longer list from the next change on.

CI also runs `scripts/guidance/check_new_comments.py`, which fails when a change adds a comment or a Python docstring over three lines, and says what to do instead. A comment that was there before passes until its words change. Run it on your commits with `python3 scripts/guidance/check_new_comments.py --base origin/master`; it reads commits, not unsaved work, and needs Python 3.11 or later. Paths it skips are in [comment_rules.json](scripts/guidance/comment_rules.json). It does not read Markdown, JSON, a comment inside a quoted `awk`, `jq` or `sed` program, or text a script prints or writes to a file of unknown type. A heredoc is the exception to that printed-text rule. Its body is read as code when the checker recognizes any one of three things, and one is enough: the command it feeds, which is `psql`, a shell (`sh`, `bash`, `zsh` or `ksh`) or a Python interpreter that reads standard input (it names no script or command, or names `-s` for a shell or `-` for Python; Bash given `-s` with `-c` runs the command it is given, so its body is data, while `sh` still reads it), or any of those after `ssh`; the file it is written to, when that file has a known code extension such as `.sh` or `.py`; or its first line, which is a shebang naming a shell, Python, Node, Deno or Bun, or a `# shellcheck shell=` marker. A body sent to `:` is read as comments. A heredoc sent to `cat` with none of these is printed text and is not read.

The suite also runs inside Termux. There the sandbox adds Termux's tools from `$PREFIX/bin` after the fakes, leaving out every faked name and any command that reaches a host, a package manager, Android APIs or Herdr (`ssh`, `pkg`, `termux-*`, ...), and preloads only Termux's `termux-exec` and the guard that stops a test from signaling real processes. A green run on a phone does not prove Ubuntu CI passed, and the reverse.

## Known limitations

- Not run on any device. Every device-dependent claim above is an expectation until the tracer records a result.
- The `session list --json` format is taken from Herdr 0.9.5 source (plus the `instance_id` field of the exact-instance capability). `fm attach` rejects discovery answers outside the [supported shape](docs/interfaces.md#attach-exact-instance) with exit 3; re-run the tracer after Herdr upgrades. See [Status](#status) for current host compatibility.
- `fm port` tunnels are verified only against fake transports in CI. Real bind conflicts, reconnect latency, Termux restarts and Android Chrome reachability are unverified (tracer section H, NOT RUN); a working desktop Kay tunnel proves nothing about this device.
- `fm` is POSIX `sh`; zsh is the interactive shell, not the script language.
- Remote `herdr` must be findable by a non-interactive SSH command. If it is not on that `PATH`, set `FM_HERDR_BIN` (for example `~/.local/bin/herdr`).
- Transfers require native Linux no-replace rename support and an existing Python 3 runtime with ctypes on the publishing side. Unsupported systems refuse without falling back. Android shared storage is not assumed to support the operation until the device checklist records it. A disconnected upload can leave a hidden `.fm-*` temp; no partial final name is published. Cleanup errors can report failure after publication.
- The stock picker has no authoritative completion channel; `fm pick save` only stages a request, and the user must verify a completed local copy before a separate upload. `fm share` cannot observe selection, cancellation or recipient delivery after activity launch. The screenshot directory layout (`Pictures/Screenshots` vs `DCIM/Screenshots`) is assumed from stock Android, Samsung and Xiaomi conventions and is not device-verified.

## Future execution prerequisites

Separate authorization is needed for: installing and configuring the real device, creating and enrolling a device key on the host, any change to the host's sshd/Twingate/Herdr/services, and starting a Herdr session on the host. None is part of this repository's source delivery.
