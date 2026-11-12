# Device profiles and shortcuts

**Status: source only, NOT RUN on any device.** Source checks (`make check`) prove the commands behave against fakes in a sandbox `HOME`. They do not prove anything about a Galaxy Z Fold, Samsung DeX, a Xiaomi Pad 8 Pro, Android's clipboard, a keyboard, a mouse, a gesture, or Termux:Widget. Every device result below is recorded by hand, and is `NOT RUN` until someone does.

## What this is, and is not

- **Explicit.** You pick a preset with `fm profile apply NAME`. Nothing detects the device, the screen, DeX, a keyboard or a mouse, nothing re-applies a preset by itself, and there is no background process.
- **Settings only.** A preset sets documented `termux.properties` options ([TermuxPropertyConstants](https://github.com/termux/termux-app/blob/master/termux-shared/src/main/java/com/termux/shared/termux/settings/properties/TermuxPropertyConstants.java), [extra keys](https://wiki.termux.com/wiki/Touch_Keyboard)). It promises no font, gesture, pointer or hardware behavior.
- **Starting points.** The presets are modest guesses about each form factor, to be tuned after the device checks below. They are not measured results.
- **Not backup/restore.** The key-free backup and restore feature was dropped from the active v1 requirements on 2026-11-12 (never approved or started). Nothing here snapshots or restores settings. `fm profile reset` removes only the block fm wrote.

## Presets

| Name | For | Sets |
| --- | --- | --- |
| `fold-cover` | Galaxy Z Fold cover screen or phone use (touch, on-screen keyboard) | two rows of six larger keys; `KEYBOARD` hides the on-screen keyboard; arrow keys carry `PGUP`, `HOME`, `PGDN`, `END` as swipe-up popups |
| `fold-dex` | Fold in Samsung DeX with a hardware keyboard and mouse | one compact row of ten keys (same popups); `hide-soft-keyboard-on-startup = true` |
| `tablet` | Xiaomi Pad 8 Pro or another large tablet, optional keyboard and mouse | the stock two rows widened to eight keys with `DEL` and `BKSP` |

The files are `config/profiles/*.properties`; `fm profile show NAME` prints exactly what `apply` writes. Every preset keeps `CTRL` and `ALT` as plain keys and uses no macro, so Ctrl+C, Ctrl+B (the Herdr prefix) and every other control key are one tap after `CTRL` or the keyboard's own key. No preset sets a Termux shortcut, back-key, volume-key, character-input or Ctrl+Space option.

## Commands

```
fm profile list                      names and one-line descriptions
fm profile show NAME                 print the block apply would write (writes nothing)
fm profile status                    which profile is applied, and whether anything blocks changing it
fm profile apply NAME                select a preset
fm profile reset                     remove the block fm wrote; Termux uses its own defaults again
```

`apply` and `reset` only run inside Termux (Android, `PREFIX` under `com.termux`), call `termux-reload-settings` after a change, and print what they did. Exit codes: `0` ok, `2` usage, `6` not Termux, `7` refused (nothing changed), `1` write failure.

### Ownership rules

The preset lives in the same marked block `bootstrap.sh` uses in `~/.termux/termux.properties`, headed by `# fm-profile: NAME CHECKSUM`. The checksum covers the block body.

- **Unmanaged settings win.** If you set an option the preset sets (for example `extra-keys`) anywhere outside the block, in any properties spelling (`=`, `:`, whitespace, continuation lines, `\u` escapes), `apply` refuses and names the lines. There is no force option. Remove your line, or keep your settings and skip the preset (`fm profile show NAME` prints what you could copy). Options a preset does not set are never checked.
- **Edits inside the block win.** If the body no longer matches its checksum, or a block without a header is not this checkout's default layout, `apply` and `reset` refuse. Move your changes outside the block, or delete the block by hand.
- **Nothing else is touched.** Every other byte of the file is kept. `reset` restores the file to what it was before the first `apply` (byte for byte when it ended with a newline).
- **Unsafe targets are refused:** a symlinked or non-regular `termux.properties`, unbalanced, misordered or Windows-line-ending markers, standalone carriage returns, [Android whitespace](https://developer.android.com/reference/java/lang/Character#isWhitespace(char)) beyond space/tab/form-feed and line endings, property continuations with empty prefixes or blank/whitespace-only lines, at EOF, or across a block boundary, and a missing `~/.termux/termux.properties` while `~/.config/termux/termux.properties` exists (Termux reads only the first of the two, so creating the first would hide the second). `bootstrap.sh` skips that last case the same way.
- **First change keeps a copy**, `termux.properties.dotfiles-termux.bak`, exactly as `bootstrap.sh` does, and never overwrites it later. It is a courtesy copy of what you had, not a restore feature: fm has no command that reads it.
- **Reversal:** `fm profile reset` removes the block (Termux's built-in layout is the same stock one). A later `sh bootstrap.sh` preserves every existing properties block except the intact legacy bootstrap layout, including profiles whose headers were edited or displaced. It writes its default when there is no block.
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

- **Capability gate.** A shortcut is available only when its `libexec/fm-<command>` file exists in the checkout (never a `PATH` lookup). `install` refuses an unavailable one, and an already-installed script refuses at run time with exit `6` before anything runs.
- **`fm attach` still refuses** (exit `6`, no SSH) until Herdr has a supported atomic attach-only command. The `attach` shortcut shows that refusal and will start working only when `fm attach` does. A shortcut never starts or creates a session, never attaches directly, and never calls `ssh` itself: host access is whatever `fm status` already does over the dedicated per-device route (`-F none`, the device's own key, no inherited SSH configuration or agent).
- **Tunnels depend on a separate change.** `fm port` is delivered by the web-tunnels source change ([pull request 2](https://github.com/HelloWorldSungin/dotfiles-termux/pull/2)), unmerged when this was written. The three tunnel shortcuts follow the interface that change documents and are not usable until that code is in your checkout. If its interface changes before it merges, update `fm-shortcut`.
- **No file or photo shortcuts.** The files and photos interface is not in this checkout, so nothing here composes it.
- **Ownership.** A script is ours only if its second line carries our marker and a checksum of the rest. `install` and `remove` touch only such unmodified scripts. Another file, link or folder named `fm-<id>` and an edited script are refused (exit `7`) and left alone; so are a symlinked `~/.shortcuts` and a `PREFIX` containing whitespace. Other scripts, `tasks/` and `icons/` are never touched. Re-running `install` after moving the checkout refreshes the path.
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
| **P6** `DEL` and `BKSP` keys present and working (`tablet`) | n/a | n/a | NOT RUN |
| **P7** reselect another preset, `fm profile reset`, rerun `sh bootstrap.sh`: your own settings (for example `bell-character`) survive each step; an edited block and a conflicting `extra-keys` line are refused | NOT RUN | NOT RUN | NOT RUN |
| **C1** Android paste into the terminal by long-press, Ctrl+Alt+V, Ctrl+Shift+V and mouse right-click: which work, and that none changes what Ctrl+V sends | NOT RUN | NOT RUN | NOT RUN |
| **C2** `fm clip get` and the `clip-show` shortcut (Termux in the foreground, then from the widget) return the Android clipboard text; note any background restriction | NOT RUN | NOT RUN | NOT RUN |
| **S1** after `fm shortcut install ID` for each chosen ID and REFRESH, the widget lists the installed scripts and each opens a Termux session; whether the output stays readable | NOT RUN | NOT RUN | NOT RUN |
| **S2** `fm-status` reports the session over this device's own route; `fm-attach` shows the unsupported refusal and starts nothing | NOT RUN | NOT RUN | NOT RUN |
| **S3** Draw-over-apps behavior of a widget-started session | NOT RUN | NOT RUN | NOT RUN |
| **S4** tunnel shortcuts, after `fm port` is merged and installed | BLOCKED | BLOCKED | BLOCKED |
| **R1** `fm status` from each device uses that device's own key and alias, not another's | NOT RUN | NOT RUN | NOT RUN |

Source and CI status is separate and lives in the pull request checks. It never fills a cell above.
