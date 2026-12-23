# Device profiles and shortcuts

**Status: source only, NOT RUN on any device.** Source checks (`make check`) prove the commands behave against fakes in a sandbox `HOME`. They do not prove anything about a Galaxy Z Fold, Samsung DeX, a Xiaomi Pad 8 Pro, Android's clipboard, a keyboard, a mouse, a gesture, or Termux:Widget. Every device result below is recorded by hand, and is `NOT RUN` until someone does.

## What this is, and is not

- **Explicit.** You pick a preset with `fm profile apply NAME`. Nothing detects the device, the screen, DeX, a keyboard or a mouse, nothing re-applies a preset by itself, and there is no background process.
- **Settings only.** A preset sets documented `termux.properties` options ([TermuxPropertyConstants](https://github.com/termux/termux-app/blob/master/termux-shared/src/main/java/com/termux/shared/termux/settings/properties/TermuxPropertyConstants.java), [extra keys](https://wiki.termux.com/wiki/Touch_Keyboard)). It promises no font, gesture, pointer or hardware behavior.
- **Starting points.** The presets are modest guesses about each form factor, to be tuned after the device checks below. They are not measured results.
- For the replacement of the backup/restore proposal, see [README status](../README.md#status).

## Presets

| Name | For | Sets |
| --- | --- | --- |
| `fold-cover` | Galaxy Z Fold cover screen or phone use (touch, on-screen keyboard) | two rows of six larger keys; `KEYBOARD` hides the on-screen keyboard; arrow keys carry `PGUP`, `HOME`, `PGDN`, `END` as swipe-up popups |
| `fold` | Galaxy Z Fold, cover or unfolded, keeping Termux's stock two rows | the stock layout with `PASTE` (swipe up for `/`) where `/` was, `DRAWER` (☰, opens the session list) where `PGUP` was, and `KEYBOARD` (shows or hides the on-screen keyboard) where `PGDN` was; `PGUP` moves to a swipe-up popup on `UP` and `PGDN` to one on `END`, both in the top row because you found a swipe up from the bottom-row `DOWN` hard to do (2026-11-18). `DRAWER` exists because the Fold's left-edge back gesture takes the swipe that normally opens the session list; `KEYBOARD` exists because inside Herdr or another program with mouse reporting on, Termux sends a tap on the terminal to the program instead of opening the keyboard. You reported the stock layout fine on the cover screen, unfolded and in DeX (2026-11-18); `fold` changes only these keys (`KEYBOARD` added 2026-11-18 at your request) |
| `fold-dex` | Fold in Samsung DeX with a hardware keyboard and mouse | one compact row of ten keys (same popups); `hide-soft-keyboard-on-startup = true` |
| `tablet` | Xiaomi Pad 8 Pro or another large tablet, optional keyboard and mouse | the stock two rows widened to eight keys with `DRAWER` (opens the session list) and `BKSP` |

The files are `config/profiles/*.properties`; `fm profile show NAME` prints exactly what `apply` writes. Every preset keeps `CTRL` and `ALT` as plain keys and uses no macro, so Ctrl+C, Ctrl+B (the Herdr prefix) and every other control key are one tap after `CTRL` or the keyboard's own key. No preset sets a Termux shortcut, back-key, volume-key, character-input or Ctrl+Space option.

## Commands

```
fm profile list                      names and one-line descriptions
fm profile show NAME                 print the block apply would write (writes nothing)
fm profile status                    inspect the current block and its conflicts
fm profile apply NAME                select a preset
fm profile reset                     remove the block fm wrote (see ownership rules below)
```

`apply` and `reset` only run inside Termux (Android, `PREFIX` under `com.termux`), call `termux-reload-settings` after a change, and print what they did. `status` checks unmanaged conflicts against the current block's options, or against all presets when no block exists; selecting another preset can introduce an additional conflict that `apply` checks before writing. Exit codes are defined in [interfaces.md](interfaces.md#exit-codes).

### Ownership rules

The preset lives in the same marked block `bootstrap.sh` uses in `~/.termux/termux.properties`, headed by `# fm-profile: NAME CHECKSUM`. The checksum covers the block body.

- **Unmanaged settings win.** If you set an option the preset sets (for example `extra-keys`) anywhere outside the block, using supported properties spellings (`=`, `:`, whitespace, continuation lines, `\u` escapes), `apply` refuses and names the lines. Unsafe input is refused as described below. There is no force option. Remove your line, or keep your settings and skip the preset (`fm profile show NAME` prints what you could copy). Other options remain in place, subject to the same unsafe-input checks.
- **Edits inside the block win.** If the body no longer matches its checksum, or a block without a header is not this checkout's default layout, `apply` and `reset` refuse. Move your changes outside the block, or delete the block by hand.
- **File boundaries.** Replacing a block preserves the bytes before and after it, including a suffix without a final newline. Adding a block to a nonempty file appends a newline if needed, then one blank separator line. `reset` removes the block and one immediately preceding empty line, leaving the rest in place; it does not restore an earlier managed layout or remove a final newline added on first apply.
- **Unsafe targets are refused:** a symlinked or non-regular `termux.properties`, unbalanced, misordered or Windows-line-ending markers, standalone carriage returns, [Android whitespace](https://developer.android.com/reference/java/lang/Character#isWhitespace(char)) beyond space/tab/form-feed and line endings, property continuations with empty prefixes or blank/whitespace-only lines, at EOF, or across a block boundary, and a missing `~/.termux/termux.properties` while `~/.config/termux/termux.properties` exists (Termux reads only the first of the two, so creating the first would hide the second). `bootstrap.sh` reuses the same ownership, semantic conflict and unsafe-input checks before changing properties.
- **First-change copies** follow the [README preservation policy](../README.md#install-on-the-device-in-termux). fm has no command that reads them.
- **Reversal:** `fm profile reset` removes the block; Termux uses its defaults for options you have not set elsewhere. For later bootstrap runs, see the [README preservation policy](../README.md#install-on-the-device-in-termux).
- **Device routing is separate.** A preset never reads or writes `~/.config/fm/config`, `~/.ssh` or any key. Each device keeps its own route and key in its own fm config.

## Shortcuts

`fm shortcut install ID` writes small scripts into `~/.shortcuts`, the folder [Termux:Widget](https://github.com/termux/termux-widget) lists. Each runs `fm shortcut run ID` from this checkout, so everything below is ordinary fm behavior.

| ID (script) | Runs | Needs in this checkout |
| --- | --- | --- |
| `status` (`fm-status`) | `fm status` | `fm status` |
| `attach` (`fm-attach`) | `fm attach` | `fm attach` |
| `clip-show` (`fm-clip-show`) | `fm clip get` | `fm clip` (and the Termux:API app, below) |
| `tunnel-list` | `fm port list` | `fm port` |
| `tunnel-add` | `fm port add NAME LOCAL_PORT REMOTE_PORT`, asking for the three values on a terminal | `fm port` |
| `tunnel-delete` | `fm port delete NAME`, asking for the name on a terminal | `fm port` |
| `lavish-open` | `fm port add lavish 14387 4387` (host Lavish at `http://127.0.0.1:14387` in Chrome) | `fm port` |
| `lavish-close` | `fm port delete lavish` | `fm port` |
| `note` (`fm-note`) | `fm note --upload`: dictate, keep locally, upload to `FM_UPLOAD_DIR` | `fm note` (and the Termux:API app) |

- **Capability gate.** A shortcut is available only when its `libexec/fm-<command>` file exists in the checkout (never a `PATH` lookup). `install` refuses an unavailable one, and an already-installed script refuses at run time with exit `6` before anything runs.
- **`attach` delegates to `fm attach`.** It requires a terminal and follows the [exact-instance contract](interfaces.md#attach-exact-instance): read-only discovery, refusal of unsupported hosts (exit `6`), then attachment only to the discovered running instance. A replacement instance is refused without retry or fallback. A shortcut never starts or creates a session, never attaches directly, and never calls `ssh` itself: the underlying fm command follows the [route and tunnel contracts](interfaces.md#rules-every-slice-follows).
- **Tunnels use the landed `fm port` command.** The three tunnel shortcuts follow the [loopback tunnel interface](interfaces.md#fm-port-tunnels) delivered by [pull request 2](https://github.com/HelloWorldSungin/dotfiles-termux/pull/2). Real device behavior remains NOT RUN.
- **No file or photo shortcuts.** Use the [files and photos commands](interfaces.md#files-and-photos-slice-b) directly. The `note` shortcut uploads only the note it just saved.
- **Ownership.** A script is ours only if its second line carries our marker and a checksum of the rest. `install` and `remove` touch only such unmodified scripts. Another file, link or folder named `fm-<id>`, an edited script, and a symlinked `~/.shortcuts` are refused (exit `7`) and left alone. A `PREFIX` containing whitespace is unsupported (exit `6`). Other scripts, `tasks/` and `icons/` are never touched. Re-running `install` after moving the checkout refreshes the path.
- **States** in `fm shortcut list`: `missing` (nothing at the path), `installed` (ours, unedited, and what `install` would write now), `stale` (ours and unedited, but written for another checkout or `PREFIX`), `edited` (carries our marker, but its content changed) and `foreign` (anything else, including a folder or a link). `blocked` means `~/.shortcuts` itself is a link or not a folder. `fm boot status` uses the same states for its one script and its folder.
- **Output stays readable.** Termux:Widget closes its session as soon as a script exits. On a terminal, every shortcut except `attach` (interactive, and over when you detach) therefore ends with `[fm shortcut ID finished with exit N; press Enter to close]` and waits; the exit status is fm's own. Without a terminal it does not wait. Observed on the Galaxy Fold: before this, `fm-status` flashed a blank window.
- Scripts are mode `0700` regular files in the foreground folder (`~/.shortcuts`, not `tasks/`), created with a `#!$PREFIX/bin/sh` line, as the Termux:Widget documentation asks.

## Clipboard: terminal keys and Android actions stay separate

Ctrl+C and Ctrl+V are the terminal's literal keys. The presets and the managed zsh config leave them alone (`stty` still reports `intr = ^C` and `lnext = ^V` after a profile and `~/.zshrc`; source tests check that under a pseudo-terminal). Android clipboard actions are distinct, and none of them is promised on any device:

- Termux's own paste gestures (the long-press menu; with a hardware keyboard, Ctrl+Alt+V as the [Termux wiki](https://wiki.termux.com/wiki/Hardware_Keyboard) documents). Unverified on these devices: see the tracer.
- `fm clip get|set` and the `clip-show` shortcut, through Termux:API (local fallback only).

## Attended prerequisites

Nothing in this repository installs an app or changes an Android setting. By hand:

1. Termux, **Termux:API** (for `fm clip` and `clip-show`) and **Termux:Widget** (for shortcuts), all from the same source (F-Droid or the official GitHub releases). Mixing sources breaks the add-ons because the signing keys differ.
2. Add the Termux:Widget launcher widget on the device, and press its REFRESH button after `fm shortcut install` or `remove`.
3. On Android 10 and later, a terminal shortcut may need Termux to hold "Draw over other apps" to start without you tapping a Termux notification (see the Termux:Widget README). Granting it is your decision.
4. DeX itself, the external keyboard and mouse, and any device settings are yours to set up.
5. The existing README prerequisites (device key, Twingate, the per-device `~/.config/fm/config`) still apply to `status`.

## Per-device manual acceptance: NOT RUN

Run on the real device, one preset at a time; record what you observed (not what is expected). Cells stay `NOT RUN` until then.

| Check | Fold cover | Fold in DeX | Xiaomi Pad 8 Pro |
| --- | --- | --- | --- |
| **P1** `fm profile apply NAME`, then reload or restart Termux: the extra-keys row matches `fm profile show NAME` (key count, order, popups, readability and touch-target size) | NOT RUN | NOT RUN | NOT RUN |
| **P2** `cat -v`: on-screen `CTRL` then `c` interrupts `sleep 60`; the keyboard's Ctrl+C interrupts; Ctrl+V prints `^V` (no paste); Ctrl+B prints `^B`; ESC, TAB and arrows print the usual sequences | NOT RUN | NOT RUN | NOT RUN |
| **P3** swipe-up popups: `UP` gives `PGUP`, `LEFT` gives `HOME`, `DOWN` gives `PGDN`, `RIGHT` gives `END` (`fold-cover`, `fold-dex`); `\|` from `-` | NOT RUN | NOT RUN | NOT RUN |
| **P4** `KEYBOARD` key hides the on-screen keyboard (`fold-cover`); the row fits the width, also after folding and unfolding | NOT RUN | n/a | n/a |
| **P5** with the hardware keyboard attached, the on-screen keyboard stays hidden when Termux starts (`hide-soft-keyboard-on-startup`); single row usable with mouse and keyboard | n/a | NOT RUN | n/a |
| **P6** `DRAWER` and `BKSP` keys present and working (`tablet`) | n/a | n/a | NOT RUN |
| **P8** `fold`: ☰ opens and closes the session list; `PASTE` pastes the Android clipboard; swipe up on `PASTE` gives `/`, on `UP` gives `PGUP`, on `END` gives `PGDN`; `KEYBOARD` shows and hides the on-screen keyboard inside Herdr | PASS for ☰, `PASTE`, `/`, `KEYBOARD` inside Herdr and the `PGDN` swipe on `END` (2026-11-18); `PGUP` swipe not reported | NOT RUN | n/a |
| **P7** reselect another preset, `fm profile reset`, rerun `sh bootstrap.sh`: your own settings (for example `bell-character`) survive each step; profile commands refuse edited blocks and conflicting options; bootstrap preserves nonlegacy blocks | NOT RUN | NOT RUN | NOT RUN |
| **C1** Android paste into the terminal by long-press, Ctrl+Alt+V, Ctrl+Shift+V and mouse right-click: which work, and that none changes what Ctrl+V sends | NOT RUN | NOT RUN | NOT RUN |
| **C2** `fm clip get` and the `clip-show` shortcut (Termux in the foreground, then from the widget) return the Android clipboard text; note any background restriction | NOT RUN | NOT RUN | NOT RUN |
| **S1** after `fm shortcut install ID` for each chosen ID and REFRESH, the widget lists the installed scripts and each opens a Termux session; whether the output stays readable | NOT RUN | NOT RUN | NOT RUN |
| **S2** `fm-status` reports the session over this device's own route; `fm-attach` refuses an unsupported host or attaches only to the exact running instance on a capability host, starting nothing | NOT RUN | NOT RUN | NOT RUN |
| **S3** Draw-over-apps behavior of a widget-started session | NOT RUN | NOT RUN | NOT RUN |
| **S4** tunnel shortcuts using the landed `fm port` command | NOT RUN | NOT RUN | NOT RUN |
| **R1** `fm status` from each device uses that device's own key and alias, not another's | NOT RUN | NOT RUN | NOT RUN |

Source and CI status is separate and lives in the pull request checks. It never fills a cell above.
