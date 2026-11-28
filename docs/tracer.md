# One-device tracer: attach and clipboard

**Status: NOT RUN on any device.** See [README status](../README.md#status) for source implementation and installed-host compatibility, and the [exact-instance contract](interfaces.md#attach-exact-instance) for attach behavior. Attach-dependent checks below stay **BLOCKED** until a host Herdr with the capability exists and this tracer runs on a device. Everything below is a procedure to execute, not a result. Do not copy a result into the README or a PR description unless you actually observed it, on the device named in the row.

Source CI (`make check`) never counts as a pass for any step here. It runs against fakes and cannot see Android, Termux, a real SSH link or Herdr.

## Gate: what must be authorized first

This procedure touches a real device and a real host. Before starting, you need explicit authority for each of:

- [ ] setting up the device (Termux, Termux:API, Twingate, `bootstrap.sh`);
- [ ] creating a device SSH key and enrolling its public half on the host (host security change);
- [ ] using an existing Herdr session on the host for status and future attach checks.

Starting, stopping or creating Herdr sessions is **not** part of the tracer. If the session you want does not exist, stop and ask the host owner. `fm attach` never starts or creates a session; see E2 for the unsupported-host refusal check.

Pick **one** device for the first pass. Record its name, Android and Termux versions, the keyboard in use, and whether it is on the Fold cover screen, Fold DeX, or the Xiaomi Pad 8 Pro.

## Procedure

Use `cat -v` (shows control bytes as text) as the probe wherever a step says "probe". Write the observed result, not the expected one.

### A. Bootstrap (device only, no host)

- **A1** `sh bootstrap.sh --dry-run`: prints a plan; nothing changes. Expect: no files created.
- **A2** `sh bootstrap.sh`, restart Termux. Expect: Termux package `python` is installed, bootstrap reports `python3 is ready`, login shell is zsh, `command -v fm` finds `bin/fm`, `~/.config/fm/config` exists with mode 600. Basic Python readiness is not native publication/filesystem acceptance; those checks remain separate.
- **A3** Run `sh bootstrap.sh` again. Expect: "up to date" for every file, no package activity.

### B. Terminal controls (local zsh, no host)

- **B1** Ctrl+C: run `sleep 60`, press Ctrl+C with the keyboard, and again with the on-screen CTRL then `c`. Expect: interrupted. Record anything that instead copies.
- **B2** Ctrl+V: run `cat -v`, press Ctrl+V. Expect: `^V` appears (the terminal's literal byte), no paste. If something pastes, record what.
- **B3** Ctrl+B, ESC, TAB, arrows from the extra-keys row and the hardware keyboard: probe each in `cat -v` (`^B`, `^[`, `^I`, `^[[A`...). Herdr's prefix is Ctrl+B, so this decides how you reach it.

### C. Clipboard: Android to terminal (no host)

For each of: long-press menu "Paste", Ctrl+Alt+V, Ctrl+Shift+V, mouse right-click (DeX / Xiaomi), touch fallback. Copy this text in another Android app first:

```
echo one
echo two  café ✓
```

- **C1** In `cat -v`, paste with the method. Record whether it pasted, and whether bracketed-paste markers (`^[[200~`) appeared. Multi-line text must not execute anything inside `cat -v`.
- **C2** In the zsh prompt, paste the same two lines. Expect: nothing runs until you press Enter. Record if line one ran by itself.

### D. Clipboard fallback (no host)

- **D1** `printf 'hello \xe2\x9c\x93\n' | fm clip set`, then paste in an Android app. Needs the Termux:API app; if `fm clip` reports it is missing, install it by hand and retry.
- **D2** Copy text in an Android app, run `fm clip get`. Record whether it works with Termux in the foreground and what happens in the background (Android restricts background clipboard reads).

### E. Status and attach (needs the gate above)

- **E1** `fm config` shows the alias, literal resource address, host user, key filename, and session from the device-local config. With separate host access permission, `fm status` should print `running` for an existing running session.
- **E2** On a host with a running session but no published instance id (see [installed-host compatibility](../README.md#status)), run `fm attach` from a terminal. Expect: exit 6 with "publishes no instance id" after one read-only discovery SSH call; no attach command is sent. Record this refusal. On a host whose Herdr supports `attach-existing`, continue to E3.
- **E3** On a host whose Herdr supports `attach-existing`, `fm attach` from a terminal shows the full interface of the exact running instance. Record that it lands in the expected session (check the session name and workspace contents).
- **E4** Detach with Herdr's detach key. Expect: `fm attach` exits 0 and `fm status` still reports running. Then run `fm attach` again (a fresh explicit selection) and expect it to attach to the same instance again.
- **E5** Network loss and remote Ctrl+C: drop the network (or lock/unlock the device with Twingate reconnecting), record `fm attach`'s exit code and whether a fresh `fm attach` still reaches the session; press Ctrl+C inside Herdr and record whether it reaches the remote program rather than killing the attach. No automatic reconnect is claimed or expected: fm exits and a fresh explicit run is required.

### F. Clipboard: Herdr to Android (BLOCKED until E3-E5 can run)

Each step ends by pasting in a different Android app (Keep, Chrome address bar, a messaging app) and comparing the text exactly.

- **F1** Run in a Herdr pane: `printf '\033]52;c;%s\a' "$(printf 'osc52 test \xe2\x9c\x93' | base64)"`. This is OSC 52 emitted by an application in a pane. Expect: Android clipboard now holds `osc52 test ✓`.
- **F2** Mouse-drag select text in the Herdr pane (touch drag on the Fold cover, mouse in DeX/Xiaomi). Expect: copied via OSC 52 (`ui.copy_on_select` is on by default).
- **F3** Keyboard copy mode: `Ctrl+B [`, select with `v`, `y`. Expect: copied.
- **F4** Large and multi-line text (a screenful), and Unicode/emoji. Record truncation or corruption and the size where it breaks.
- **F5** Security check, read side: in a Herdr pane run `printf '\033]52;c;?\a'`. Expect: the Android clipboard is **not** echoed back into the terminal. Record what appears.
- **F6** If F1 to F3 fail: try Termux's own text selection on the visible screen, then `fm clip set`. Record which fallback works.

### G. Keyboard and paste inside Herdr (BLOCKED until E3-E5 can run)

- **G1** Repeat C1/C2 with the Herdr pane focused (shell pane, then an agent prompt). Record each paste method's result.
- **G2** Repeat B2 in a Herdr pane running `cat -v`: Ctrl+V must show `^V`, not trigger a paste or an image upload.

### H. Web tunnels (needs the gate above, plus the host owner naming the authorized dev port)

`fm port` is source-tested against fakes only. None of this proves Android Chrome, Twingate or a real Lavish listener works; a working desktop Kay tunnel proves nothing about this device. Record every result by hand.

- **H1** `fm port add lavish LOCAL REMOTE` with the host owner's authorized remote port. Expect: one line with `http://127.0.0.1:LOCAL`, `fm port list` shows `running (pid ...)`.
- **H2** Open `http://127.0.0.1:LOCAL` in Android Chrome. Expect: the Lavish page loads through the tunnel. Record load time and any TLS/mixed-content or redirect problem.
- **H3** Bind conflict: with LOCAL already held by a non-fm listener on the device, `fm port add x LOCAL OTHER`. Expect: exit 4, a message that the port is already in use and fm never takes over an existing listener, and the existing listener keeps working. Use only a separately authorized disposable listener for this check.
- **H4** Reconnect: switch Wi-Fi/mobile data (or drop the network) until the master exits. Expect: `fm port list` shows `down`, and `fm port add` with the same definition re-establishes it, and so does `fm port renew` for all down tunnels at once while leaving running ones alone. Record detection latency (ServerAlive 15s x 3).
- **H5** Cleanup while a browser holds the page open: `fm port delete lavish`. Expect: master exits, page stops updating, `fm port list` reports `no tunnels` if this was the only tunnel.
- **H6** After Android kills Termux (recents), the state may be stale. Expect: `fm port list` shows `down`, `fm port add` reconnects, `fm port delete` removes only fm's own state.
- **H7** Second live tunnel on the same local port: `fm port add board LOCAL OTHER` while lavish is live. Expect: refused, first tunnel untouched.

### T6. Refusal and no-creation

- **T6a** With `FM_SESSION=no-such-session`, run `fm attach` from a terminal. Expect: exit 3 (session not found) after one read-only discovery SSH call, on any host, including one whose Herdr predates `attach-existing`. Nothing is created or started. During discovery, exit 6 is reserved for a session that is running but publishes no instance id (see E2); later native exit mappings are in the [attach contract](interfaces.md#attach-exact-instance).
- **T6b BLOCKED until a capability host exists:** with the host owner, compare `herdr session list` before and after a missing-session refusal. Expect: no new session. Do not stop or start the real session for this test. Source tests already prove the fm side never sends a creating command; this row is about the real host's inventory.

### I. Files and photos (push, pull, pick, share, shot)

These need the same gate as section E plus explicit authorization for file reads and writes in a real remote directory that already exists on the host (fm never creates directories). Set `FM_UPLOAD_DIR` in the device config first. Run fm from Termux on the device; use separately authorized read-only host inspection for byte comparisons and the no-stray-writes audit. Requires the Termux:API app for I5-I8 and `termux-setup-storage` for I9-I10. Publishing requires the [native publication capability](interfaces.md#native-publication-contract). If unavailable, expect exit 6 and stop the dependent transfer checks; do not install a dependency or change the guarantee as part of this checklist.

- **I1** `fm push 'café note.txt' <REMOTE_DIR>` over the real Twingate route. Expect: `pushed ...` on stdout, byte-identical file on the host (`cmp` from a host shell), the local file unchanged.
- **I2** `fm pull '<REMOTE_DIR>/café note.txt'` into an empty directory. Expect: byte-identical local file, mode 644, no `.fm-*` files left in the directory.
- **I3** Collision: run I1 again. Expect: exit 7, `already exists ... not overwritten`, the host file's content and mtime unchanged. Then pull onto an existing local file: exit 7, local file unchanged.
- **I4** Interruption: start a large push, then cut the network (airplane mode) mid-stream. Expect: nonzero exit, no partial file under the final name on the host, at most a hidden `.fm-*` temp. Record what is left. The attempted final name may already exist if publication completed before the status was lost. Check that destination before retrying, especially for screenshots, whose retry may create a duplicate suffix. Record a collision separately from a successful new transfer.
- **I5** `fm pick save ./picked.png`, then choose a photo. Expect: fm prints a retained pending pathname before launch and reports completion unconfirmed, with no SSH connection. After the picker finishes, independently inspect the full local copy, explicitly run `fm push <COMPLETED_PENDING_PATH> <REMOTE_DIR>`, and compare every byte on the host. The picked original and local staging remain untouched. Remove staging manually only when no picker copy is pending. NOT RUN.
- **I6** Cancel I5's picker. Expect: no upload, no deletion of the pending directory, no claim that cancellation/completion was observed. It is safe to remove the disclosed directory manually after the picker is finished. NOT RUN.
- **I7** Deny storage permission, then I5, or cause a document-provider copy failure. Expect: diagnostics may come from Android, and a partial local file may remain; fm must never upload automatically or call that copy complete. Verify no remote connection and record the device's actual diagnostic. NOT RUN.
- **I8** `fm share <REMOTE_DIR>/photo.jpg <EXISTING_LOCAL_DIR>`. Expect: the Android chooser offers the photo with its original filename and image MIME; delay choosing an app until after fm exits, then verify the recipient can read every byte. The local copy remains at the disclosed path on success, dismissal, API failure or timeout. CLI status cannot confirm selection, cancellation or delivery. Remove the copy manually only after the recipient finishes using it. NOT RUN; unsupported native publication must refuse before opening the chooser.
- **I9** Take a screenshot, then `fm shot`. Expect: the newest screenshot uploads to `FM_UPLOAD_DIR` under its own name. Record which of `~/storage/pictures/Screenshots` or `~/storage/dcim/Screenshots` the device actually uses.
- **I10** `fm shot` again with the same screenshot still newest. Expect: `name-1.ext` upload, the original remote file unchanged. Run twice more to reach `name-2.ext` (then `name-3.ext`).
- **I11** Permission denial: make the local file unreadable (`chmod 000`), then push it. Expect: exit 2 before any connection. Pull into an unwritable directory: exit 1, nothing written.
- **I12** Verify on the host that no file outside `<REMOTE_DIR>` was created or modified by I1-I10 (including hidden `.fm-*` temps after the successful runs).
- **I13** `fm pull '<REMOTE_DIR>/café note.txt'` with no LOCAL. Expect: the file appears in Android Downloads under `termux-download/`, byte-identical, no `.fm-*` left. Exit 6 means shared storage lacks native no-replace rename; record it. NOT RUN.
- **I14** Download two files in Chrome, then `fm push --recent-download` and `fm push --recent-download --count 2 <REMOTE_DIR>`. Expect: the newest file (then the two newest) arrive under their own names; a still-downloading `.crdownload` is never sent. NOT RUN.

### J. Dictation notes (`fm note`)

J1-J3 need the Termux:API app and microphone permission (granting it is your decision). J4-J5 also need the section I gate and `FM_UPLOAD_DIR`. NOT RUN.

- **J1** `fm note`, speak one sentence that includes punctuation and a non-ASCII word. Expect: the `saved` path is under `~/.local/share/fm/notes`, its text is the recognizer's final result, file mode 600. Record the recognizer language and accuracy.
- **J2** `fm note`, then stay silent or cancel the recognizer. Expect: exit 1 `nothing saved`, no new file.
- **J3** Deny microphone permission, then `fm note`. Record the actual exit code and message; expect no file saved.
- **J4** `fm note --upload` over the real route. Expect: `uploaded ... -> <FM_UPLOAD_DIR>/note-....txt`, byte-identical on the host, local copy kept.
- **J5** Turn on airplane mode, then `fm note --stdin --upload`. Expect: exit 4, message naming the kept local note, nothing under the final name on the host (check before retrying).
- **J6** Install the `note` widget shortcut and run it from the home-screen widget (Termux in the background). Record whether the recognizer appears and whether the upload completes.

## Test matrix

Columns are the three configurations to cover. Fill a cell only with an observation made on that configuration. `NOT RUN` is the correct value until then.

| Check | Fold cover (touch, on-screen keys) | Fold in DeX (keyboard + mouse) | Xiaomi Pad 8 Pro (keyboard + mouse) |
| --- | --- | --- | --- |
| A1-A3 bootstrap and idempotence | NOT RUN | NOT RUN | NOT RUN |
| B1 Ctrl+C interrupts | NOT RUN | NOT RUN | NOT RUN |
| B2 Ctrl+V is the terminal literal | NOT RUN | NOT RUN | NOT RUN |
| B3 Ctrl+B, ESC, TAB, arrows | NOT RUN | NOT RUN | NOT RUN |
| C1-C2 paste: long-press menu | NOT RUN | NOT RUN | NOT RUN |
| C1-C2 paste: Ctrl+Alt+V | NOT RUN | NOT RUN | NOT RUN |
| C1-C2 paste: Ctrl+Shift+V | NOT RUN | NOT RUN | NOT RUN |
| C1-C2 paste: mouse right-click | n/a | NOT RUN | NOT RUN |
| D1-D2 `fm clip` set/get | NOT RUN | NOT RUN | NOT RUN |
| E1 status | NOT RUN | NOT RUN | NOT RUN |
| E2 attach refusal on the installed host | NOT RUN | NOT RUN | NOT RUN |
| E3-E5 attach, detach, reconnect, remote Ctrl+C | BLOCKED | BLOCKED | BLOCKED |
| F1-F6 OSC 52 and Herdr clipboard | BLOCKED | BLOCKED | BLOCKED |
| G1-G2 paste and Ctrl+V inside Herdr | BLOCKED | BLOCKED | BLOCKED |
| H1-H7 fm port tunnels, conflicts, reconnect, cleanup | NOT RUN | NOT RUN | NOT RUN |
| T6a missing-session refusal (exit 3, any host) | NOT RUN | NOT RUN | NOT RUN |
| T6b no-creation on a capability host | BLOCKED | BLOCKED | BLOCKED |
| I1-I4 push/pull, collisions, interruption | NOT RUN | NOT RUN | NOT RUN |
| I5-I7 picker success/cancel/permission | NOT RUN | NOT RUN | NOT RUN |
| I8 share sheet | NOT RUN | NOT RUN | NOT RUN |
| I9-I10 screenshot upload and rename | NOT RUN | NOT RUN | NOT RUN |
| I11-I12 denial and no-stray-writes audit | NOT RUN | NOT RUN | NOT RUN |
| I13-I14 pull into Downloads, recent-download push | NOT RUN | NOT RUN | NOT RUN |
| J1-J3 dictation, silence, mic denial | NOT RUN | NOT RUN | NOT RUN |
| J4-J6 note upload, offline, widget | NOT RUN | NOT RUN | NOT RUN |

Source and CI status is separate and lives in the pull request checks. It never fills a cell above.

Record profile, widget shortcut and per-device route results only in the [profile acceptance checklist](profiles.md#per-device-manual-acceptance-not-run).

## Honest unknowns this tracer exists to settle

- Whether Termux applies OSC 52 writes from the host to the Android clipboard, and how large a write it accepts.
- Which paste gesture or shortcut works on each device: Ctrl+Alt+V, Ctrl+Shift+V, DeX/Xiaomi right-click and long-press are candidates, none is confirmed.
- Whether DeX mouse selection and copy reach the Android clipboard.
- Whether Termux:API clipboard access works from the background on the Android version in use.
- Whether reconnect after a network change is reliable with the Twingate client in between.
- Whether Android Chrome on each device reliably reaches an SSH-forwarded `127.0.0.1` port (H2), how fast a dead tunnel is detected (H4), and whether any Android power saver suspends the Termux master.
- Stock picker success/cancellation cannot be established from the launch result. I5-I7 check retained staging and a separately verified, explicit upload. Sharing cannot observe recipient delivery; I8 must check a delayed recipient and retained payload manually.
- Which screenshot directory each device writes (`Pictures/Screenshots` vs `DCIM/Screenshots`), and whether newest-by-mtime matches what the gallery shows.
- Whether existing Python/ctypes, libc, kernel and each destination filesystem support native `renameat2(RENAME_NOREPLACE)`. Missing support must refuse without weaker fallback. Record a refusal as such; it does not establish Android transfer acceptance.
- A biometric protection guarantee is **not** part of this slice and nothing here claims one.
