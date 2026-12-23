# Setting up a new device

This guide takes a fresh Android device to the setup the Galaxy Fold reached on 2026-11-18:
- this repository bootstrapped, with Claude Code running in Termux;
- an unlock-gated device key for CT110;
- widgets, attended boot, and the Herdr client.

The second half, [Agent instructions](#agent-instructions), is a prompt to paste into Claude Code on the new device so it can do the Termux side with you.

The next planned device is the Xiaomi Pad 8 Pro. Device-specific unknowns are listed under [Xiaomi / HyperOS notes](#xiaomi--hyperos-notes).

## 1. Android apps (your hands)

Install every Termux app from **one source**. F-Droid is the source used on the Fold. Add-ons from a different source fail, because their signing keys differ.

| App | Why |
| --- | --- |
| Termux | the terminal (Fold: F-Droid 0.118.3) |
| Termux:API | Keystore, fingerprint, notifications, clipboard (Fold: 0.53.0) |
| Termux:Widget | home-screen shortcuts (`fm shortcut`) |
| Termux:Boot | the attended boot notification (`fm boot`) |
| Twingate | the only route to CT110; sign in before any SSH step |

After installing, do these once:
- Open **Termux:Boot** once. Android sends no boot broadcast to an app that has never been opened (spike S4).
- In Android settings, set battery to **Unrestricted** for Termux, Termux:API and Termux:Boot.
- Keep a **secure lock screen** (PIN, pattern or password) with a fingerprint enrolled. Removing the lock screen destroys the Keystore key.
- Optional: turn off Termux → Settings → Termux → Debugging → Logging → "Plugin Error Notifications". A refused Keystore signature then makes no error notification. Failures become silent, so diagnose them from exit codes.

## 2. Claude Code and this repository

Anthropic ships Claude Code only as glibc Linux binaries, so `npm i -g @anthropic-ai/claude-code` does not work on Termux ([claude-code#50270](https://github.com/anthropics/claude-code/issues/50270)). The Fold runs it through the community launcher package [gtbuchanan/claude-code-termux](https://github.com/gtbuchanan/claude-code-termux): release v2026.11.104, running Claude Code 2.1.326.

The package does the following:
- **The download:** it fetches Anthropic's official `linux-arm64` build, verifies its SHA-256, and points its ELF interpreter at Termux's glibc loader. Anthropic's binary is otherwise unchanged and is not redistributed.
- **Dependencies:** it pulls `glibc-runner`, `patchelf-glibc` and `jq` from Termux's glibc repository. Its installer enables that repository through the `glibc-repo` package.
- **Settings:** it merges two keys into `~/.claude/settings.json`:
  - `env.LD_PRELOAD` re-arms termux-exec for Claude's subprocesses, so `#!/usr/bin/env` scripts run.
  - `autoUpdates: false` stops the built-in updater from replacing the patched binary with one that won't run.

`bootstrap.sh --claude` installs exactly that release. Both the `.deb` and the installer script must match the SHA-256 pins in `bootstrap.sh` before anything runs. So the whole setup starts with the repository:

```sh
pkg update
pkg install git gh
gh auth login --hostname github.com --git-protocol https --web
gh auth setup-git --hostname github.com
gh repo clone HelloWorldSungin/dotfiles-termux ~/dotfiles-termux
cd ~/dotfiles-termux
sh bootstrap.sh --dry-run --dev --herdr --claude   # prints the plan
sh bootstrap.sh --dev --herdr --claude
claude                                             # first run: sign in in the browser
```

Restart Termux after bootstrap.

**Updates:** run `claude-code-termux-update`, never Claude Code's own updater. To pin a version, set `CLAUDE_CODE_VERSION=` in `$PREFIX/etc/claude-code-termux.conf`. Bootstrap leaves an installed package alone.

**Checks after install:**
- `claude --version` prints a version;
- `jq .autoUpdates ~/.claude/settings.json` prints `false`;
- `jq -r .env.LD_PRELOAD ~/.claude/settings.json` names `libtermux-exec-ld-preload.so`.

**Without bootstrap:** the package's own one-line installer tracks the latest release instead of a pin. Read it before you run it:
`curl -fsSL https://raw.githubusercontent.com/gtbuchanan/claude-code-termux/main/install.sh | bash`.

**Known limitations** (from the package README):
- The MCP browser bridge does not work, because `/tmp` is not writable.
- A custom `statusLine.command` must invoke `bash script` explicitly, not rely on a `#!/usr/bin/env` line.

## 3. Finish the repository setup

After bootstrap and the restart:
- **Profile:** apply a key preset (`fm profile list`; the Fold uses `fold`).
- **Shortcuts:** install the ones you want (`fm shortcut list`).
- **Boot notification:** if you want it, run `fm boot install`.
- **Before merging a change:** `PATH="$HOME/.local/bin:$PATH" make check` runs the lint and test checks (about 10 minutes on the Fold). CI also runs two checks that `make check` does not, the trailer check: `make check-trailers RANGE=origin/master..HEAD` (needs `git`), and the new-comment check: `python3 scripts/guidance/check_new_comments.py --base origin/master`.

## 4. Unlock-gated device key (each step needs its own approval)

Every device gets its **own** key and Keystore alias. Never copy a key between devices. The procedure is the Fold's key switch, done fresh rather than as a rotation. The design is in [design-biometric-boot.md](design-biometric-boot.md), and the helper contract is in [interfaces.md](interfaces.md#unlock-gated-device-key).

1. **Keystore key:**
   ```sh
   termux-keystore generate <alias> -a RSA -s 3072 -u 300
   termux-keystore list
   ```
   `list` must show `inside_secure_hardware` and `enforced_by_secure_hardware` both true, and `validity_duration_seconds` 300. If they are not true, stop: the device can't hold the key in hardware.
2. **The fm config:** edit `~/.config/fm/config`. Set the route: `FM_HOST`, `FM_HOSTNAME`, `FM_SSH_USER` and `FM_SESSION`. Also set `FM_KEY_NAME`, a filename under `~/.ssh`, and `FM_KEY_KEYSTORE_ALIAS=<alias>`. `$HOME/.ssh/<FM_KEY_NAME>` must be at most 100 bytes.
3. **Encrypted key:** unlock the device, then within 300 s derive the passphrase through the helper and create the key in one script. The script must never print the passphrase:
   ```sh
   K="$HOME/.ssh/<FM_KEY_NAME>"
   P=$(~/dotfiles-termux/bin/fm-askpass "Enter passphrase for key '$K': ")
   ssh-keygen -q -t ed25519 -C <alias>-key -N "$P" -f "$K" >/dev/null
   ssh-keygen -y -P "$P" -f "$K" >/dev/null && echo opens
   ssh-keygen -y -P '' -f "$K" >/dev/null 2>&1 || echo "not with empty"
   unset P
   ```
   If the Keystore window has closed, the helper shows the fingerprint dialog.
4. **Host change, done from somewhere that already has access** (another device, or Firstmate on CT110): append the new `.pub` line to CT110's `~/.ssh/authorized_keys`.
   - Only append. Keep `umask 077`, and don't add the line twice.
   - Check the line's SHA-256 prefix against `sha256sum <key>.pub` on the new device.
   - The Fold delivered the line as a prompt file, uploaded with `fm push` and run by Firstmate.
5. **Verify:**
   - `fm status`, `fm port add lavish 14387 4387` and the widgets all work.
   - More than 300 s after an unlock, `fm status` shows the fingerprint dialog. A scan connects; a cancel fails with "lock and unlock the phone, then retry".

## 5. Herdr client (optional)

Add a `Host ct110` entry to `~/.ssh/config` yourself. fm and bootstrap never edit that file. Use these fields:
- `HostName`, `User`;
- `IdentityFile ~/.ssh/<FM_KEY_NAME>`, the same key fm uses;
- `IdentitiesOnly yes`, `IdentityAgent none`, `ForwardAgent no`.

Widget script `~/.shortcuts/herdr-ct110`, mode 700, verified on the Fold as spike S7:

```sh
#!/data/data/com.termux/files/usr/bin/sh
export SSH_ASKPASS="$HOME/dotfiles-termux/bin/fm-askpass" SSH_ASKPASS_REQUIRE=force
# Widgets can start without termux-exec; ssh needs it to run the helper's #!/usr/bin/env line.
[ -n "${LD_PRELOAD:-}" ] || [ ! -f "$PREFIX/lib/libtermux-exec-ld-preload.so" ] || export LD_PRELOAD="$PREFIX/lib/libtermux-exec-ld-preload.so"
exec "$HOME/.local/bin/herdr" --remote ct110
```

In zsh you need no widget: the managed zsh config supplies the same askpass helper, which asks for a fingerprint when the unlock window has closed, to `herdr --remote ct110` and to `ct110`, an alias for plain `ssh ct110`. Other `herdr` commands run unchanged.

`herdr --remote` is launch-or-attach. Answer **no** to any install, update, restart or handoff prompt.

## Xiaomi / HyperOS notes

These are untested; check each one on the device:
- **Autostart:** HyperOS blocks boot broadcasts unless an app is allowed to autostart. In Settings → Apps → Termux:Boot, turn on **Autostart**. Do the same for Termux and Termux:API. Also set **Battery saver → No restrictions**.
- **Fingerprint:** a tablet may have no fingerprint sensor. A face unlock is usually not "strong" (class 3), so it may neither open the Keystore window nor satisfy `termux-fingerprint`. In that case `fm-askpass` falls back to "lock and unlock, then retry", and a PIN unlock opens the window.
- **Keystore:** run the `termux-keystore list` check in step 4.1 before creating any key. If the device has no hardware-backed Keystore, leave `FM_KEY_KEYSTORE_ALIAS` unset and decide separately.
- **Termux:API dialogs:** HyperOS may require "Display pop-up windows while running in the background" for Termux:API. Without it, the fingerprint dialog may not appear from widgets.

## Agent instructions

Paste the block below into Claude Code on the new device, once sections 1 and 2 are done (Claude Code runs because of section 2).

```text
Set up this new Android device as a dotfiles-termux workstation, following
~/dotfiles-termux/docs/new-device.md. Read that file, docs/interfaces.md "Unlock-gated
device key" and "Rules every slice follows", and README.md "Install" first.

Rules:
- Every step that installs packages, writes outside ~/dotfiles-termux, creates
  a key, or touches CT110 needs my explicit approval first. Show the exact
  command, then wait.
- Never print, log or commit the host name, user, key material, a derived
  passphrase or a signature. Hash prefixes and byte counts are fine.
- You cannot reach CT110 until this device's key is enrolled. Give me the
  public key line (or a prompt file) to enroll it from another device or from
  Firstmate on CT110. Never edit authorized_keys from here with another
  device's key.
- No reverse SSH, no sshd on this device, listeners loopback-only.
- Termux "Plugin Error Notifications" may be off: diagnose Termux:API failures
  from exit codes and output, not from notifications.
- If grep misbehaves on this device, use awk.
- Report three things separately: automated results, what I should see on the
  device, and steps that need my hands.

Order: confirm sections 1-2 (apps, bootstrap with --claude) are done; the
rest of section 3 (profile, shortcuts, boot); the Xiaomi/HyperOS checks if this is that device; the device key (section
4, starting with the termux-keystore hardware check); verification; then the
optional Herdr client (section 5). Finish with a short docs PR recording what
was observed on this device (model, Android and Termux versions, which checks
passed). PR rules: small focused PRs; run
PATH="$HOME/.local/bin:$PATH" make check, make check-trailers RANGE=origin/master..HEAD and
python3 scripts/guidance/check_new_comments.py --base origin/master before asking
to merge (never two at once); squash-merge only when I say so.
```
