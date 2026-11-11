# One-device tracer: attach and clipboard

**Status: NOT RUN on any device.** Attach-dependent checks are **BLOCKED** until Herdr has a supported atomic attach-only capability and `fm attach` uses it. Everything below is a procedure to execute, not a result. Do not copy a result into the README or a PR description unless you actually observed it, on the device named in the row.

Source CI (`make check`) never counts as a pass for any step here. It runs against fakes and cannot see Android, Termux, a real SSH link or Herdr.

## Gate: what must be authorized first

This procedure touches a real device and a real host. Before starting, you need explicit authority for each of:

- [ ] setting up the device (Termux, Termux:API, Twingate, `bootstrap.sh`);
- [ ] creating a device SSH key and enrolling its public half on the host (host security change);
- [ ] using an existing Herdr session on the host for status and future attach checks.

Starting, stopping or creating Herdr sessions is **not** part of the tracer. If the session you want does not exist, stop and ask the host owner. The current `fm attach` always refuses without SSH, even for a running session.

Pick **one** device for the first pass. Record its name, Android and Termux versions, the keyboard in use, and whether it is on the Fold cover screen, Fold DeX, or the Xiaomi Pad 8 Pro.

## Procedure

Use `cat -v` (shows control bytes as text) as the probe wherever a step says "probe". Write the observed result, not the expected one.

### A. Bootstrap (device only, no host)

- **A1** `sh bootstrap.sh --dry-run`: prints a plan; nothing changes. Expect: no files created.
- **A2** `sh bootstrap.sh`, restart Termux. Expect: login shell is zsh, `command -v fm` finds `bin/fm`, `~/.config/fm/config` exists with mode 600.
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

- **E1** `fm config` shows your host and session. Set up the dedicated `${XDG_CONFIG_HOME:-~/.config}/fm/ssh_config` route from the repository template. With separate host access permission, `fm status` should print `running` for an existing running session.
- **E2** `fm attach` currently exits 6 with an unsupported atomic attach-only message and makes no SSH call. Record this local refusal; it does not prove real host behavior.
- **E3-E5 BLOCKED:** landing in the existing Herdr UI, detach and reattach, network reconnect, and Ctrl+C inside Herdr require an implemented and reviewed atomic attach-only capability. Do not run them with a launch-or-attach workaround.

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

### T6. Refusal and no-creation

- **T6a** With `FM_SESSION=no-such-session`, run `fm attach`. Expect: exit 6 and the same unsupported-capability result as E2; it makes no SSH call, regardless of session name.
- **T6b BLOCKED:** once atomic attach-only is implemented, compare `herdr session list` before and after a missing-session refusal with the host owner. Expect: no new session. Do not stop or start the real session for this test.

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
| E1 status, E2 attach refusal | NOT RUN | NOT RUN | NOT RUN |
| E3-E5 attach, detach, reconnect, remote Ctrl+C | BLOCKED | BLOCKED | BLOCKED |
| F1-F6 OSC 52 and Herdr clipboard | BLOCKED | BLOCKED | BLOCKED |
| G1-G2 paste and Ctrl+V inside Herdr | BLOCKED | BLOCKED | BLOCKED |
| T6a attach refusal | NOT RUN | NOT RUN | NOT RUN |
| T6b no-creation after future attach implementation | BLOCKED | BLOCKED | BLOCKED |

Source and CI status is separate and lives in the pull request checks. It never fills a cell above.

## Honest unknowns this tracer exists to settle

- Whether Termux applies OSC 52 writes from the host to the Android clipboard, and how large a write it accepts.
- Which paste gesture or shortcut works on each device: Ctrl+Alt+V, Ctrl+Shift+V, DeX/Xiaomi right-click and long-press are candidates, none is confirmed.
- Whether DeX mouse selection and copy reach the Android clipboard.
- Whether Termux:API clipboard access works from the background on the Android version in use.
- Whether reconnect after a network change is reliable with the Twingate client in between.
- A biometric protection guarantee is **not** part of this slice and nothing here claims one.
