# Interfaces for later slices

Small on purpose: the files and tunnels slices extend the foundation below; later slices (profiles, notifications, ...) add subcommands and config keys on top of this. There is no framework or control plane; background SSH masters are managed as described under `fm port` below.

## Layout

```
bin/fm                 dispatcher: validates the command name, exec's libexec/fm-<name> with sh
libexec/fm-<name>      one file per subcommand (run with `sh`, so no shebang or exec bit)
lib/fm-common.sh       sourced helpers: exit codes, config, validation, fm_ssh, session check
```

A new command is a new `libexec/fm-<name>` file whose name matches `[a-z-]+`. Remote commands start with `. "${FM_ROOT:?run through bin/fm}/lib/fm-common.sh"`, call `fm_load_config` and `fm_require_route`, and reach the host through `fm_ssh` (no terminal) or `fm_ssh_pty` (forced remote PTY for interactive attach); forwarding uses the separate `fm port` contract below. Session commands additionally call `fm_require_target`; file transfers do not require `FM_SESSION`.

## Rules every slice follows

- Status and file-transfer SSH use one route from the parsed device-local fm config: the file's `FM_HOST` alias plus literal `FM_HOSTNAME`, `FM_SSH_USER`, and `FM_KEY_NAME` under `~/.ssh`. `fm_ssh <words...>` passes them through OpenSSH's `-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, and `IdentityAgent=none` options. No general user or system SSH config or agent identity is inherited. Missing values, a mismatched alias, tokens, and wildcard patterns are refused before a connection; a syntactically valid but wrong destination cannot be identified from source alone. `fm_ssh` puts `--` before the alias and sets `ClearAllForwardings=yes`. A slice that needs forwarding must follow `fm port`'s pattern below: its own narrowly scoped, loopback-only `ssh -L` call with its own tests and review.
- Session command words use a fixed character set; transfer paths use the validation and shell quoting in [Files and photos](#files-and-photos-slice-b). Never build a remote command from unvalidated input, and never use `eval`.
- Config is parsed, never sourced. Adding a key means: one line in the `fm_load_config` case, one default, one validation, one line in `fm config`, one line in `config/fm.conf.example`.
- Never start, create, stop or restart a Herdr session or server. `fm_session_check` is read-only status and cannot authorize a launch-or-attach command; the only attach command fm ever sends is `attach-existing` with an explicit session name and instance id (see below). `herdr session attach` and a bare `herdr` launch can both start a session and are never sent by fm.
- No reverse SSH. The only listeners fm ever creates are `fm port`'s explicit loopback forwards (bind `127.0.0.1` only); no other slice adds a listener, and fm owns no daemon beyond the SSH master processes it can positively attribute and stop (see `fm port`).
- Tests extend `tests/fixtures/bin/ssh` (fake) and add a bats file. A slice's tests must run with no network and no real credentials.

## Configuration keys

File: `${XDG_CONFIG_HOME:-~/.config}/fm/config`, or `$FM_CONFIG`. `FM_CONFIG`, `FM_HOST`, `FM_SESSION`, `FM_HERDR_BIN`, and `FM_UPLOAD_DIR` accept environment overrides, including explicit empties. Route destination, login, and key name are file-only. Empty required values are refused before SSH. `pick`, `clip`, and `help` do not load this configuration.

| Key | Required | Default | Rule |
| --- | --- | --- | --- |
| `FM_HOST` | attach, status, transfers, port add | none | One SSH alias: letters, digits, `. _ -`, starts with a letter or digit; an environment value must match the file's alias before SSH connects |
| `FM_HOSTNAME` | attach, status, transfers, port add | none | File-only literal Twingate resource address: letters, digits, `. _ : -`, starts with a letter or digit |
| `FM_SSH_USER` | attach, status, transfers, port add | none | File-only plain host login name: letters, digits, `. _ -`, starts with a letter, digit or underscore |
| `FM_KEY_NAME` | attach, status, transfers, port add | none | File-only existing readable device key filename in `~/.ssh`: letters, digits, `. _ -`, starts with a letter or digit |
| `FM_SESSION` | attach, status | none | existing Herdr session name: letters, digits, `. _ -`, starts with a letter or digit, at most 64 chars; `default` is Herdr's default session |
| `FM_HERDR_BIN` | no | `herdr` | plain command or path on the host: letters, digits, `. _ / ~ + -`, no leading `-` |
| `FM_UPLOAD_DIR` | shot | none | remote directory `fm shot` uploads to when no `REMOTE_DIR` is given; any path characters except control characters; the directory must already exist on the host |

## fm port (tunnels)

`fm port add NAME LOCAL_PORT REMOTE_PORT`, `fm port list` and `fm port delete NAME` manage named SSH local forwards for reaching host loopback dev ports (Lavish) from the device. `add` uses the configured route from the table above; `list` and `delete` do not load configuration. `NAME` is `[a-z0-9][a-z0-9-]{0,31}`; both ports are decimal numbers from 1 to 65535 without leading zeros, and everything is validated before ssh runs.

- **Loopback only, both ends.** The forward is exactly `-L 127.0.0.1:LOCAL:127.0.0.1:REMOTE`. There is no argument to widen the bind or target; `GatewayPorts=no` is set, and no `-R`/`-D`/`-W` is ever passed. The call keeps `-F none`, `HostName`, `-l`, `-i`, `IdentitiesOnly=yes`, `IdentityAgent=none` from the route above, adds `ExitOnForwardFailure=yes` (a refused bind must fail, not silently continue), and sets `ClearAllForwardings=no` because `yes` would clear the `-L` passed on the same command line. The control socket is passed as a separate `-S` argument to preserve spaces without SSH configuration quoting.
- **Ownership.** Each tunnel owns `${XDG_STATE_HOME:-~/.local/state}/fm/ports/<NAME>/` holding `def` (`local=`, `remote=`, `alias=`; parsed, never sourced), `pid` (the master pid as reported by `ssh -O check`) and the ControlMaster socket `c` started with `-o ControlMaster=yes -o ControlPersist=yes`. `fm port list` and `fm port delete` never need the config, route or key: they talk only to fm's own control socket through `ssh -O check` / `ssh -O exit`, with `ProxyCommand=false` on both operations so a failed mux handshake cannot fall back to a network connection.
- **No signals, no scans.** fm never kills by pid (a recorded pid may be reused) and never pgrep/pkill/port-scans. `delete` stops a master only after `ssh -O check` confirmed a live master whose reported pid matches the recorded one; a mismatch, a missing record or an unrecognized answer is refused with nothing touched. A missing socket or an explicit connection-refused response permits stale-state removal. Other failed checks preserve state as uncertain. After an exit request, removal requires a check confirming the master is down. A startup with an unrecognized or unavailable master preserves recovery state; a PID-recording failure stops the just-verified master before removing state, or keeps state if cleanup is uncertain. A local port held by anything else is a reported failure, never a takeover.
- **Conflicts and reconnect.** `add` refuses every existing live tunnel because its complete original route cannot be verified; explicitly `fm port delete NAME` before adding the desired route, even when ports match. It refuses a local port already bound by another live fm tunnel and reconnects over its own confirmed dead state. Add/delete transactions hold an exclusive directory lock at `fm/ports/.lock` from inspection through cleanup; concurrent mutations fail without touching tunnel state. After an interrupted transaction, inspect it before manually removing a leftover lock. New control paths must be at most 90 bytes, leaving room for OpenSSH's dot and 16-character creation suffix within Linux's 107-byte pathname limit; use a shorter `XDG_STATE_HOME` if refused. Resolved state paths containing `%` or `$`, or starting with `~`, are refused by add, list and delete before accessing state or transport because OpenSSH expands control paths. This applies to both `XDG_STATE_HOME` and the fallback under `HOME`. Directory scans ignore entries whose names do not satisfy the tunnel-name grammar.
- **Exit codes.** 0 success; 1 a state conflict (any existing live tunnel, transaction lock conflict, port already tunneled by fm, unowned/unrecognized master, state that cannot be created or recorded); 2 usage, validation, missing config/route, unknown NAME on delete, unreadable state; 4 ssh failed to establish the tunnel (including a bind refused by an existing listener); 5 ssh not installed.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | success |
| 1 | unexpected failure |
| 2 | usage or configuration error |
| 3 | remote precondition failed: session not running, herdr missing, an answer that could not be parsed, or the expected instance no longer behind the session name (replaced or disappeared) |
| 4 | SSH transport failure (ssh exit 255) on discovery, attach, or transfer; an attempted upload's outcome may be unknown |
| 5 | required local command (including jq) or screenshot unavailable, or a Termux:API request timed out |
| 6 | required capability unavailable: exact-instance attach (see discovery and native-unsupported cases below), or native atomic no-replace publication |
| 7 | a destination name already exists; the existing destination was not changed |

Messages go to stderr prefixed `fm:`. `fm status` prints one line on stdout when the session is running.

## Files and photos slice (B)

`fm push FILE... DEST_DIR`, `fm pull REMOTE [LOCAL]`, `fm share REMOTE LOCAL_DIR` and `fm shot [REMOTE_DIR]` transfer one file per SSH stream over the same single validated route as status (`fm_ssh`; no session required). There is no background synchronization, no SFTP app, no remote helper, service or daemon: the remote side uses a POSIX-compatible login shell, standard `cat`, `cksum`, `mktemp`, `rm` and `test`, and an inline Python 3 call to the native publication operation. Python and ctypes must already exist; nothing is deployed or installed. `fm pick save LOCAL_NAME` is a separate local-only request with an explicit later upload.

- Every remote command is ONE argument built by `fm_remote_upload_cmd`/`fm_remote_read_cmd` from paths that were first checked to be non-empty and free of control characters (spaces, Unicode, quotes and shell metacharacters are fine; they travel single-quote-escaped, so they can never split, glob or execute remotely). A path starting with `-` is prefixed `./` so no file utility can parse it as an option.
- Uploads calculate the source's POSIX `cksum` checksum and byte count, then compare them with the staged remote file before publication. A checksum/read failure or incomplete stream prevents publication. Push, explicit uploads of completed picker copies, and all screenshot retry candidates share this boundary.
- The shared pull receive boundary pipes SSH output through a checked local writer and separately captures the SSH result. Both must succeed before publication. Local write failures, including `ENOSPC` and `EDQUOT`, discard only the owned staging file and return exit 1, even if SSH reports remote success. Share downloads use this same boundary and never request the chooser after a failed write.
- Upload transport failure returns exit 4 with an unknown outcome for the exact attempted destination: publication may have completed before its status was lost. Push distinguishes earlier confirmed `pushed` results from the unknown attempt and unattempted later files; screenshots name the attempted suffix and warn to check before retrying. No receipt, retry or persistence mechanism is implied.
- Both directions call native `renameat2` with `RENAME_NOREPLACE`, creating the exact final pathname atomically without replacing a file, directory or symlink. The native `EEXIST` result maps to internal status 10 and public collision exit 7; screenshots retry the suffix only for that result. Internal status 12 maps to public unsupported exit 6, distinct from other publication failure status 11 and public exit 1. An advisory filesystem check never authorizes a write or classifies a late collision.
- `fm pick save LOCAL_NAME` creates a private retained directory beside the named local path, prints its absolute pending file path before API launch, and requests `termux-storage-get` there. Stock `StorageGetAPI` returns after activity launch and copies later; cancellation produces no result, and copy errors are only logged. Status 0 here means only that the request returned, and may accompany an API diagnostic. There is no automatic upload, completion inference or cleanup, even after timeout, launch error or interruption. The user must verify a completed local copy and explicitly invoke the existing `fm push FILE REMOTE_DIR`; unfinished or failed partial copies must not be chosen. Staging is manually removed only once the picker is finished. No route configuration is required for picking.
- `share REMOTE LOCAL_DIR` uses `pull` to retain the original basename and extension inside an explicitly supplied existing local directory. It requests `termux-share -a send` without `-d`, so the chooser is enabled and Termux derives MIME from the preserved extension. The copy's location and manual cleanup requirement are printed before requesting the API. Copies survive success, failure, timeout, interruption and exit. There is no automatic deletion. Status 0 reports only that the share request returned; the API cannot confirm recipient delivery or chooser cancellation. Failed downloads and collisions never request sharing. Unsupported pull publication refuses without opening the chooser.
- `shot` picks the newest `*.png/*.jpg/*.jpeg` (any case) by modification time directly under `~/storage/pictures/Screenshots` or `~/storage/dcim/Screenshots` and needs `FM_UPLOAD_DIR` or an explicit `REMOTE_DIR`. On collision it retries `stem-1.ext` through `stem-99.ext`, then exits 7 if all names are occupied. Run `termux-setup-storage` to expose shared storage; the screenshot directories must already exist. It does not recurse; symlinked directories and symlinks to regular files are followed. Device-specific directory layouts remain unverified; see [the device checklist](tracer.md#i-files-and-photos-push-pull-pick-share-shot).
- Modes and timestamps are not preserved; downloads land with mode 644 and uploads keep the local file untouched. Upload staging checks the POSIX checksum and byte count. Resume and partial-file recovery are not implemented.
- Tests live in `tests/files.bats` against the fake ssh (which executes the command string against sandbox paths), a fake picker and a fake share sheet. No real Android gallery, share sheet, storage grant, SSH or Twingate behavior is claimed from them; the device checklist is in `docs/tracer.md`.

## Native publication contract

`fm_publish_code` supplies one inline program to both the local publisher and the remote upload command. It calls the existing libc `renameat2` symbol with `AT_FDCWD` and `RENAME_NOREPLACE` directly through Python 3 ctypes. It does not deploy a helper, emulate the operation, or fall back to an overwriting rename, hard link, copy or `mv`. A missing Python runtime, missing ctypes/native symbol, unsupported OS, or native `ENOSYS`, `EOPNOTSUPP` or `EINVAL` result refuses with exit 6. Other errors remain failures, not collisions. Both directions stage beside the destination. Downloads clean only their own staging file; uploads create staging with `mktemp` and clean that owned path after the operation returns. A transport interruption can leave remote hidden staging for manual cleanup. Original sources and existing destinations are never removed.

The independent operation contract is [Linux renameat2](https://man7.org/linux/man-pages/man2/rename.2.html): `RENAME_NOREPLACE` rejects an existing destination with `EEXIST`, including a symlink without following it. Its value is defined in the [Linux UAPI](https://github.com/torvalds/linux/blob/master/include/uapi/linux/fs.h), with `AT_FDCWD` defined in [fcntl UAPI](https://github.com/torvalds/linux/blob/master/include/uapi/linux/fcntl.h). The [Android FUSE implementation](https://android.googlesource.com/platform/packages/providers/MediaProvider/+/refs/heads/main/jni/FuseDaemon.cpp) handles `RENAME_NOREPLACE` but omits hard links. Actual device/libc/filesystem support is NOT RUN; the syscall's own unsupported response is the intended refusal, not a reason to install anything or weaken the guarantee.

`tests/files.bats` executes the actual CLI, inline program and native operation on an isolated Linux filesystem. A C fixture intercepts the libc boundary to introduce a destination just before the real call and to return standard unsupported/permission errors. It checks flags against the OS headers. Files, empty directories, symlinks to files/directories and dangling symlinks must remain intact in both directions, while permission and unsupported errors must not trigger suffix retries. A separate pair of concurrent CLI uploads must have exactly one winner. These reject directory-target `ln`, check-then-rename and fallback implementations. Missing Python is also exercised with a restricted executable PATH. The test compiler and artifacts stay in the test sandbox.

## Android boundary oracles

The [official picker API](https://github.com/termux/termux-api/blob/master/app/src/main/java/com/termux/api/apis/StorageGetAPI.java) and [CLI](https://github.com/termux/termux-api-package/blob/master/scripts/termux-storage-get.in) provide only the launch response, with later selection/cancellation/copy events. The fixture records the pending path at launch; a controlled Android-result peer writes a complete copy, writes a failed partial copy, or cancels only after the fm process exits. None of these events may trigger an automatic connection or cleanup. An explicit upload of the complete copy is checked against fixed binary bytes.

Other regression oracles are OpenSSH's pipe EOF semantics, POSIX `cksum`'s checksum and byte count, and the [ShareAPI](https://github.com/termux/termux-api/blob/master/app/src/main/java/com/termux/api/apis/ShareAPI.java) lifecycle: launch returns before the recipient opens the original pathname, with display name and default MIME derived from that path. The share fixture follows the [official CLI](https://github.com/termux/termux-api-package/blob/master/scripts/termux-share.in) option meanings. Tests open the retained JPEG after CLI exit and compare its name, MIME and payload; an extensionless temp, chooser bypass or early deletion fails those assertions. The transfer peer closes a truncated input pipe and lets the actual remote shell finish; publication of that prefix fails the regression. No live device or network acceptance was performed.

The download write-error oracle follows OpenSSH's [output-channel handler](https://github.com/openssh/openssh-portable/blob/master/channels.c) and [remote status return](https://github.com/openssh/openssh-portable/blob/master/clientloop.c): a failed local output write need not change the remote exit status. A native fixture returns short writes followed by `ENOSPC` or `EDQUOT` for local staging files, while a controlled SSH consumer retains the successful remote status. Pull must refuse publication for default, file, directory and occupied destinations, and share must never request its API. A second transport fixture executes real publication before discarding the status and returning 255; tests compare the published bytes and require the unknown-outcome diagnostic and unattempted later files. These are local source checks, not live SSH or Android acceptance.

## Attach (exact-instance)

`fm attach` takes no arguments and needs fm's stdin and stdout to be a terminal; it refuses with exit 2 before any SSH call otherwise. It runs two phases over the same dedicated route:

1. **Read-only discovery**: `herdr session list --json` over `fm_ssh` (`-T`). The entry for `FM_SESSION` must be running and must publish `instance_id`: exactly 32 lowercase hex characters, present only when the running Herdr supports `attach-existing`. The answer must be one complete JSON document in Herdr's published shape (`{"sessions":[{name, default, running, [connection_error], socket_path, session_dir, [instance_id]}]}`), validated whole with the local `jq` before anything is selected: truncated or trailing text, a repeated key, a repeated session name, or an entry of the wrong shape refuses with exit 3, and nothing inside a string is stripped or normalized. A stopped or missing session, or an `instance_id` that is not exactly 32 lowercase hex, also refuses with exit 3; ssh exit 255 is exit 4. A missing local `jq` or `ssh` is exit 5 before any SSH call, and a bad local route (missing key, missing route field, alias mismatch) is exit 2 before any SSH call. Discovery only reads; it is not a lock and authorizes nothing.
2. **Verified attach**: `herdr attach-existing --session <name> --instance-id <id>` over `fm_ssh_pty` (`-tt`, same route options, so the full interface renders and the same no-inheritance rules hold). The connected server itself verifies the expected instance before the client accepts input or draws anything; a replaced server behind the same name is refused by that check, not by fm's discovery snapshot.

Discovery requires lossless UTF-8 decoding and rejects unpaired surrogate escapes in every string and key. Every entry's name must contain 1-64 ASCII letters, digits, `.`, `_`, or `-`, and every present `instance_id` must contain exactly 32 lowercase hex characters, including in neighboring or stopped entries. Valid Unicode paths and paired surrogate escapes are accepted.

The supported native schema contains only string and boolean scalars, with optional fields omitted when unavailable. Any number or null anywhere in the discovery document, including unknown fields and nested metadata in neighboring records, is refused with exit 3. Unknown valid string and boolean metadata remains accepted. Future numeric or null additions are unsupported until the supported schema is explicitly updated.

The instance id is generated per server process from OS entropy; a name, pid, socket path or protocol version can never stand in for it.

fm maps the native exit status onto its own contract rather than copying the numbers:

| native `attach-existing` exit | fm exit | fm report |
| --- | --- | --- |
| 0 (clean detach) | 0 | success; the session keeps running on the host |
| 2 (usage) | 2 | the host herdr rejected the request shape |
| 3 (`target_unavailable`) | 3 | the session stopped or disappeared; fm created nothing |
| 4 (`instance_mismatch`) | 3 | a different server (name reused by a replacement) answered; fm did not attach and does not auto-reconnect |
| 5 (`unsupported`) | 6 | the server cannot verify its identity (predates attach-existing) |
| 6 (`handshake_failed`) | 1 | the verified handshake could not complete |
| 1 (loss after attaching) | 1 | the attach ended without a clean detach |
| ssh 255 | 4 | SSH transport failure or drop; the session may still be running (a host reboot also ends it) |
| anything else | 1 | unexpected failure |

A discovered running session whose Herdr publishes no `instance_id` is refused with exit 6 after discovery, and no attach command is sent: fm never degrades to a launch-or-attach path. See [README status](../README.md#status) for installed-host compatibility. fm never retries an attach, never falls back to another session, a direct-terminal stream, or a replacement instance; a fresh `fm attach` run is the only way to select a new instance, and it is always an explicit user action. The remote words are the validated session name, the validated Herdr path and the 32-hex id, so the space-joined remote command cannot be split or injected.
