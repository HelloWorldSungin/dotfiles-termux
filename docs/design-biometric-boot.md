# Design proposal: unlock-gated device key and attended boot tunnel

**Status: APPROVED 2026-11-18. Source implemented, device steps NOT RUN.** The unlock-gated key is in PR #14 and the attended boot handoff in PR #15. Your decisions are recorded under [decisions](#decisions). Every device and host action in the [approval checklist](#approval-checklist) still needs its own approval. This document designs the two remaining v1 requirements together because they depend on each other:

1. **Unlock-gated key storage:** the phone's SSH identity for CT110 is usable only shortly after you unlock the phone (fingerprint or PIN), instead of sitting usable on disk.
2. **Attended boot-time tunnel:** after the phone boots, the CT110 route (and optionally the Lavish tunnel) can come up, but only when you act. Nothing uses a credential unattended at boot.

No implementation PR, key generation, key import, `authorized_keys` change, `~/.termux/boot` script or Android setting change happens until you approve this design and the individual actions in the [approval checklist](#approval-checklist).

## Facts this design rests on

Everything here was read from source or checked with read-only commands on the Galaxy Fold (SM-F971U1, Android 17, Termux F-Droid 0.118.3) on 2026-11-17. Nothing comes from memory.

### On this phone (read-only checks)

| Check | Result |
| --- | --- |
| Current device key (`FM_KEY_NAME`) | ED25519, mode 600, **no passphrase** (`ssh-keygen -y -P ''` succeeds; output discarded). Any process running as the Termux user can use it today. |
| `termux-keystore list` | `[]`, the Android Keystore holds no Termux:API keys |
| `~/.termux/boot` | does not exist |
| OpenSSH | 10.6p2, with `ssh-agent`, `ssh-pkcs11-helper` and `ssh-sk-helper` |
| `okc-agents` package | 0.1.2 available, not installed |
| libfido2 | no package |
| Termux:API CLI | `termux-api` package 0.60.0; its `termux-keystore` and `termux-fingerprint` scripts match upstream master |

### Upstream source

Termux:API app master [`fc26ce17`](https://github.com/termux/termux-api/tree/fc26ce17) (2026-09-17). Its keystore and fingerprint classes are unchanged since 2022 and identical in the latest release, v0.53.0.

- **[KeystoreAPI.java](https://github.com/termux/termux-api/blob/master/app/src/main/java/com/termux/api/apis/KeystoreAPI.java):**
  - Commands are only `list`, `generate`, `delete`, `sign` and `verify` (L51-67).
  - There is no encrypt/decrypt, no symmetric (AES) key, no import and no export. Keys live in `AndroidKeyStore` and private keys are never extractable.
  - `generate` (L197-231) makes RSA with PKCS#1 v1.5 signature padding, or EC P-256/384/521. The CLI always passes purposes SIGN+VERIFY.
  - The only authentication control is `setUserAuthenticationValidityDurationSeconds(n)`, applied when `n > 0`: the key works for *n* seconds after **any** device unlock.
  - There is no per-use authentication, no biometric-only class (`setUserAuthenticationParameters` is never called) and no StrongBox request.
  - `list` reports `inside_secure_hardware` and `user_authentication.enforced_by_secure_hardware`.
  - `sign` (L247-266) reads stdin, calls `Signature.initSign` with no BiometricPrompt, and returns the signature. When the unlock window has expired it fails with `UserNotAuthenticatedException` and shows no prompt.
- **[FingerprintAPI.java](https://github.com/termux/termux-api/blob/master/app/src/main/java/com/termux/api/apis/FingerprintAPI.java):**
  - Uses `androidx.biometric.BiometricPrompt` **without a CryptoObject** (`authenticate(builder.build())`, L203).
  - Returns `{"errors":[...],"failed_attempts":N,"auth_result":"AUTH_RESULT_SUCCESS|FAILURE|UNKNOWN"}`.
  - Has a 10 s timeout and no device-credential fallback.
  - Nothing cryptographic depends on the result: it is a boolean reported to whoever called it.
- **[NotificationAPI.java](https://github.com/termux/termux-api/blob/master/app/src/main/java/com/termux/api/apis/NotificationAPI.java):** `--action`/`--buttonN-action` become a PendingIntent that runs `sh -c ACTION` in the background through TermuxService (L292-309, L417-438). There is no terminal. Lock-screen visibility is not set, so what a tap does on the lock screen is **unverified**.
- **[Termux:Boot](https://github.com/termux/termux-boot) v0.8.1:**
  - Reacts only to `BOOT_COMPLETED`, which Android delivers after the first unlock since boot. There is no `LOCKED_BOOT_COMPLETED` and the app is not direct-boot aware.
  - Runs each file in `~/.termux/boot` as a background TermuxService job. It takes no wake lock itself.
- **SSH bridges:**
  - [tergent](https://github.com/aeolwyr/tergent) (`pkg install tergent`) is a PKCS#11 library over the same Keystore. Upstream has been quiet since 2022, and its open issues (tergent#22, #23, 2026-08) report RSA and `C_Sign failed` errors on new phones.
  - [OkcAgent](https://github.com/DDoSolitary/OkcAgent) bridges OpenKeychain through an agent. It has had no release since 2020 and has open Android 14 failures.
  - FIDO2 `-sk` keys need libfido2, which Termux does not package ([termux-packages#4942](https://github.com/termux/termux-packages/issues/4942), open), and a phone fingerprint sensor cannot act as an SSH security key.

## What "biometric" can honestly mean here

Through Termux:API, the strongest property available is **"the phone was unlocked within the last N seconds"**, enforced by the phone's secure hardware for a non-exportable key. A fingerprint unlock counts, and so does a PIN or pattern unlock. "A fingerprint was presented for this exact signature" would need an upstream Termux:API change (a CryptoObject-bound BiometricPrompt and `setUserAuthenticationParameters(..., AUTH_BIOMETRIC_STRONG)`). That is out of scope, and this design does not claim it.

`termux-fingerprint` alone is a **presence confirmation**, not a security boundary. Any process running as the Termux user can skip the call or ignore its answer.

A successful scan does have one real effect (spike S8): like a screen unlock, it sends the Keystore an authentication token from the fingerprint hardware, so it reopens the key's unlock window. `fm-askpass` uses this: when the window has closed, it shows a fingerprint dialog and signs once more (see [the askpass helper](#the-askpass-helper-bin-fm-askpass)). The security property stays the same, "a strong biometric or an unlock within the last N seconds", and the hardware enforces it, not the dialog's answer.

## Threat model

Termux and Termux:API share one Android user id, so anything running in Termux can ask Termux:API to sign.

**Covered by the recommendation (option A):**

- A copy of `~/.ssh` taken off the phone is useless. This covers file exfiltration, a backup, or a disk image. The key file is passphrase-encrypted, and the passphrase can be derived only by the phone's hardware-held Keystore key.
- The key cannot be used while the phone has been locked for longer than N seconds. A process that wakes up later, or a stolen locked phone, gets `UserNotAuthenticatedException`, not a connection.
- Boot never uses the credential on its own: the boot script never calls ssh or the Keystore ([attended boot](#attended-boot)).

**Not covered:**

- Code already running as the Termux user while the phone is unlocked or within N seconds of an unlock can derive the passphrase and use or copy the key.
- An unlocked phone in someone else's hands, or a coerced unlock.
- Memory inspection of a running ssh process: the decrypted private key is in ssh's memory while it authenticates.
- A compromised CT110, Twingate or anything on the host side.
- Losing the Keystore key, which happens if Termux:API data is cleared, the app is reinstalled, or the secure lock screen is removed. This is a **denial of service** for this key; recovery is re-enrollment ([rotation](#enrollment-rotation-and-rollback)).

## Options compared

| Option | What protects the key | Route contract impact | Maintenance risk | Verdict |
| --- | --- | --- | --- | --- |
| **A. Passphrase derived from a Keystore signature, supplied by an fm askpass helper** | OpenSSH key file encrypted (`ssh-keygen -p`/`-N`); passphrase = SHA-256 of a deterministic RSA Keystore signature over a fixed, versioned challenge; Keystore key generated with `-u N` | None to SSH options: `-F none`, `IdentitiesOnly=yes`, `IdentityAgent=none`, `-i` unchanged. Adds `SSH_ASKPASS`/`SSH_ASKPASS_REQUIRE=force` to the environment of fm's own ssh calls, only when a new file-only key is set | Low: maintained Termux:API commands and standard OpenSSH askpass only | **Recommended** |
| B. `ssh-agent` loaded with `ssh-add -t` after `termux-fingerprint` succeeds | Nothing cryptographic: the fingerprint is a skippable UI check, and the key on disk or in the agent socket is open to the whole Termux user | Breaks `IdentityAgent=none`; needs an agent socket path in the route | Low | Rejected: weaker than A and wider contract change |
| C1. tergent PKCS#11 | Private key never leaves the Keystore; every signature checks the unlock window | `-o PKCS11Provider=$PREFIX/lib/libtergent.so` plus `-i` on the public key; `IdentityAgent=none` stays | High: unmaintained native library with open 2026 signing failures | Optional spike only (S6); would be strictly stronger at rest if it works |
| C2. OkcAgent / OpenKeychain | Key held by OpenKeychain | Needs an agent: breaks `IdentityAgent=none` | High: no release since 2020 | Rejected |
| C3. FIDO2 `ed25519-sk` | Hardware security key | `-i` on the sk stub key | Not possible: no libfido2 in Termux | Rejected |
| D. Per-use biometric Keystore signing | Fingerprint per signature | Same as C1 | Needs an upstream Termux:API change | Out of scope; noted for the future |

Why A over C1: both rely on the same Keystore unlock window. C1 additionally keeps the private key out of ssh's memory. But it depends on a library with live failure reports on new phones, and a failure there is a lockout. A uses only components already installed and exercised, and keeps every route option byte-for-byte. If spike S6 shows tergent working reliably on this phone, C1 can replace A later without changing the boot design.

## Option A in detail

### Passphrase derivation

```
challenge  = "fm-ssh-passphrase-v1:" + FM_KEY_NAME
signature  = termux-keystore sign FM_KEY_KEYSTORE_ALIAS SHA256withRSA   < challenge
passphrase = hex( SHA-256( lowercase-hex( signature ) ) )   # one line, never written to disk
```

- **RSA only.** RSA PKCS#1 v1.5 signatures are deterministic, so the same key and challenge always give the same passphrase. ECDSA uses a random nonce and would give a different passphrase every time, so EC keys are refused. Spike S1 must confirm determinism on this phone's Keystore before anything depends on it.
- **The challenge is versioned** (`v1`). A future derivation change uses a new version and a re-encryption step, never a silent change.
- The Keystore key is generated with `termux-keystore generate ALIAS -a RSA -s 3072 -u N`. N is **300 seconds** (decided).

### The askpass helper (`bin/fm-askpass`)

OpenSSH runs `$SSH_ASKPASS PROMPT` when `SSH_ASKPASS_REQUIRE=force`. In that mode it also routes **host-key confirmation** and other prompts through askpass, so the helper must be narrow:

- It answers only `Enter passphrase for key '<exactly $HOME/.ssh/$FM_KEY_NAME>':`. It prints the derived passphrase on stdout and nothing else. OpenSSH truncates the path in this prompt to 100 bytes (`%.100s`), so fm refuses a key path that long instead of matching a prefix. The implementation PR pins the prompt text against this phone's OpenSSH 10.6p2 source.
- It **refuses every other prompt**, including host-key `yes/no`, a different key path and keyboard-interactive or password prompts. It exits nonzero with no output, so ssh fails rather than accepting a new host key or sending anything.
- It writes nothing to disk. The signature is piped directly into the hash, uses no temp files, and is never logged.
- When the unlock window has expired (`UserNotAuthenticatedException`), or Termux:API is missing or times out, it prints `fm: unlock the phone, then retry` to stderr and exits nonzero. ssh then fails authentication, and fm keeps its existing exit mapping.
- **Fingerprint retry (added after spike S8):** before giving up on a refused signature, it shows one `termux-fingerprint` dialog (60 s) and, on `AUTH_RESULT_SUCCESS`, signs once more. A cancelled, failed or timed-out scan keeps the refusal and starts the cooldown, so a retry burst shows one dialog. Without `termux-fingerprint` or `jq`, it refuses as before.

### Where it plugs in

- `fm_ssh_with` (`lib/fm-common.sh`) and `fm_port_ssh_start` (`libexec/fm-port`) gain the two environment variables when `FM_KEY_KEYSTORE_ALIAS` is set. No `-o` option changes.
- `fm port` tunnels authenticate once when the ControlMaster starts. `list` and `delete` never touch the key.
- New config key `FM_KEY_KEYSTORE_ALIAS`:
  - It is **file-only**, like the other route values.
  - It follows the same character rule as `FM_KEY_NAME`.
  - When it is unset, fm behaves exactly as today. That is the rollback.
  - When it is set, `fm_require_route` also requires local `termux-keystore` (exit 5 if missing).
  - It is added the usual way: the parser case, validation, `fm config` and `config/fm.conf.example`.
- `SSH_ASKPASS` must name one executable file, so the helper is the standalone executable `bin/fm-askpass`. It is deliberately not an `fm` subcommand, so `fm askpass` cannot print the passphrase, and it refuses to write to a terminal.
- **Herdr wrapper (decided: include).** Your personal `herdr --remote ct110` reads `~/.ssh/config` and is not fm. The implementation PR documents a wrapper for your `herdr-ct110` widget script:

  ```sh
  SSH_ASKPASS="$HOME/dotfiles-termux/bin/fm-askpass" SSH_ASKPASS_REQUIRE=force \
    exec "$HOME/.local/bin/herdr" --remote ct110
  ```

  The helper answers only for the key named by `FM_KEY_NAME`, so your `ct110` entry's `IdentityFile` must point at that same key (with `IdentitiesOnly yes`, as the README already asks). Its host key must already be in `known_hosts`, because the helper refuses host-key prompts. Whether Herdr passes its environment through to the `ssh` it spawns is **unverified** (spike S7). fm never edits `~/.ssh/config` or your widget script; applying the wrapper is yours.

### Interaction with the route contract

The [rules every slice follows](interfaces.md#rules-every-slice-follows) stay as written. One sentence is added: fm may set `SSH_ASKPASS`/`SSH_ASKPASS_REQUIRE` to its own helper for the configured key, and nothing else in ssh's environment.

## Attended boot

### Shape

- **`fm boot install|remove|status`** writes or removes exactly one owned script, `~/.termux/boot/fm-boot`. It uses the same ownership rules as `fm shortcut`: marker plus checksum, refuse on an edited or foreign file (exit 7), refuse a symlinked directory, refuse outside Termux (exit 6), mode 0700. Nothing installs it implicitly. Bootstrap never creates `~/.termux/boot`.
- **The boot script does one thing:** it posts a single notification with a fixed id: "CT110: tap Connect when you're ready", with buttons **Connect** and **Dismiss**. It never calls `ssh`, `termux-keystore`, `termux-fingerprint` or `termux-wake-lock`, and starts no tunnel and no loop.
- **Connect** runs `fm boot connect` in the background:
  1. `termux-fingerprint -t "Connect to CT110"` as a presence confirmation (decided: included). Anything other than `AUTH_RESULT_SUCCESS` stops here and updates the notification. This is UX against a stray tap, not security.
  2. `fm status`, then `fm port add lavish 14387 4387` (decided: both), the same as the `lavish-open` shortcut. A Lavish failure is reported separately from a successful status.
  3. It replaces the notification with the outcome:
     - "connected" (and the Lavish URL, if opened);
     - "CT110 unreachable: is Twingate connected?" with **Retry** (exit 4);
     - "unlock the phone, then Retry" (askpass refusal);
     - "session not running" (exit 3).
- **Dismiss** removes the notification and does nothing else.

### Why this is attended

`BOOT_COMPLETED` only arrives after you unlock the phone, so at the moment the boot script runs the Keystore window *would* be open. The attendance guarantee therefore cannot come from the Keystore. It comes from the boot script structurally making zero credential or network calls, and tests enforce that. The credential is used only after you tap Connect. If you tap more than N seconds after the last unlock, the askpass refusal path asks you to unlock and retry.

### Failure, retry, battery, cancel

- **Open connections outlive the window.** The key is used only while a connection authenticates. An open `fm attach`, `herdr --remote` session or `fm port` tunnel keeps working after the 300 s window closes.
- **Reconnecting after the window.** If Termux is closed by mistake, or the network drops, its ssh processes end. A new connection needs the key again. The window counts from your **last unlock**, not from how long the screen has been on. More than 300 s after the last unlock, lock and unlock the phone (power button, then fingerprint), then reconnect. The askpass refusal message says exactly this. Whether a `termux-fingerprint` success also reopens the window is unverified (spike S2); the design does not rely on it.

- **No Twingate:** `fm status` exits 4. The notification says so and offers Retry. Nothing retries by itself: no backoff loop, no job scheduler, no background polling.
- **Retry** is the same Connect action, run only when you tap it.
- **Wake lock:** none by default. Android Doze may suspend or kill a long-lived tunnel master. `fm port list` then shows `down`, and Retry or `lavish-open` brings it back. Holding `termux-wake-lock` while a tunnel is open is a possible later option. It costs battery and needs your decision.
- **Cancel or disable:** Dismiss the notification. `fm boot remove` deletes the script, or you can delete it by hand or disable the Termux:Boot app. A connected tunnel closes with `fm port delete lavish` or the `lavish-close` shortcut, as today.
- **Lock screen (spikes S3 and S5, observed):** a notification button's action runs straight from the lock screen without an unlock. Connect still cannot connect from there, because its first step, the fingerprint prompt, does not appear over the lock screen. It appears only after you unlock, and nothing connects before it succeeds. Unlocking slower than its 10 s timeout gives "not connected" with Retry. After the key switch, the 300 s Keystore window is a second gate.

## Enrollment, rotation and rollback

The current key has been unencrypted on disk. The recommendation is to **rotate** to a new key rather than re-encrypt the old one in place. You decide.

1. Generate the Keystore key (`-a RSA -s 3072 -u N`) under a new alias. Run spike S1 checks on it first.
2. Generate a **new** ED25519 key file next to the current one, encrypted with the derived passphrase. The current key and config stay untouched.
3. **Host change, needs its own approval:** append the new `.pub` to CT110's `authorized_keys`. Leave the old line in place.
4. Verify with a temporary config copy (`FM_CONFIG=...`) pointing at the new key and alias: `fm status`, `lavish-open`/`lavish-close`, and a refusal after the window expires.
5. Switch `~/.config/fm/config` to the new `FM_KEY_NAME` and `FM_KEY_KEYSTORE_ALIAS`. Update your own `~/.ssh/config` `ct110` entry if you want Herdr on the new key.
6. **Host change, needs its own approval:** remove the old key's line from `authorized_keys`, then delete the old key file on the phone.

**Rollback:**
- Until step 6, setting `FM_KEY_NAME` back and removing `FM_KEY_KEYSTORE_ALIAS` restores today's behavior exactly.
- After step 6, losing the Keystore key means re-enrolling from another trusted machine with CT110 access. Before step 6, confirm you have such access.

Re-encrypting in place (`ssh-keygen -p`) avoids the host change, but the old unencrypted bytes may already exist in copies, and there is no rollback copy unless one is kept, which would defeat the purpose.

## Test plan

### Source tests (bats, fakes only; no network, no real credentials)

- **Fake `termux-keystore`** in `tests/fixtures/bin`:
  - deterministic `sign` (a hash of alias and stdin);
  - an "unlock expired" mode that fails like `UserNotAuthenticatedException`;
  - a timeout mode;
  - the missing case.
- **Fake ssh** extended to call `$SSH_ASKPASS` with a passphrase prompt for the configured key, a different key path, a host-key `yes/no` prompt and a password prompt, and to record what it got.
- **Assertions:**
  - The ssh argument vector is byte-identical with and without `FM_KEY_KEYSTORE_ALIAS`, for `fm status`, transfers and `fm port add`. Only the environment differs.
  - The helper answers only the exact passphrase prompt and refuses everything else with empty stdout.
  - Expired, timed-out and missing Keystore cases give the unlock message and fm's existing exit codes.
  - Nothing new appears under the sandbox `HOME` after a run, so there are no temp files.
  - **Real `ssh-keygen`** in the sandbox creates a throwaway key encrypted with the fake-derived passphrase, and `ssh-keygen -y -P "$(helper output)"` decrypts it, with the helper fed the exact prompt the fake ssh sends. This proves the derivation and the prompt format end to end without a real Keystore.
  - Config: the new key is file-only (an environment value is refused), validated, and printed by `fm config`.
- **`fm boot`:**
  - install, remove and status follow the ownership rules (edited, foreign, symlinked, outside Termux);
  - the installed script, run against fakes, makes **zero** `ssh`, `termux-keystore`, `termux-fingerprint` or `termux-wake-lock` calls and exactly one `termux-notification` call with the expected id and actions;
  - `fm boot connect` maps exits 0, 3, 4 and askpass refusal to the right notification text, and stops when the fingerprint check fails.

### Device spikes (your hands; each needs its own approval)

| ID | Action | What it settles |
| --- | --- | --- |
| S1 (**passed**) | `termux-keystore generate fm-spike -a RSA -s 3072 -u 60`; `list`; sign the same challenge twice and compare hashes only; lock 60+ s and sign again; `delete fm-spike` | Hardware enforcement on this phone, RSA determinism, expiry behavior and error text |
| S2 (**passed**) | With the spike key, unlock by fingerprint (not PIN) and sign | A fingerprint unlock opens the window |
| S3 (**passed**) | Post a harmless notification whose action runs `termux-toast ok`; tap it from the lock screen | Lock-screen action behavior |
| S4 (**passed**) | Install a harmless boot script that only posts a notification; reboot; remove it | Termux:Boot delivery on Android 17 |
| S5 (**passed**) | Twingate disconnected, tap Connect | Exit 4 path and notification text |
| S6 (optional) | `pkg install tergent` and a throwaway keystore key; `ssh-keygen -D` | Whether option C1 is viable here |
| S7 (**passed**) | After the real key switch, run the Herdr wrapper | Herdr's ssh inherits `SSH_ASKPASS` and connects |
| S8 (**passed**) | With the real `-u 300` key and the window closed: sign, `termux-fingerprint`, sign | Whether a fingerprint scan reopens the window without a lock and unlock |

Then rerun the existing device checks that use the route (tracer E1, H1-H5; profiles S1, S2, S4) with the new key. The checks rerun so far are listed under [Key switch results](#key-switch-results-2026-11-18-and-19).

### Spike results (observed on the Galaxy Fold SM-F971U1, Android 17, Termux:API 0.53.0, 2026-11-18)

**S1 and S2 passed.** The throwaway key `fm-spike` was created and then deleted; `termux-keystore list` is `[]` again. Only signature sizes and hash prefixes were recorded, never a signature.

- **Hardware enforcement:** `list` reported `inside_secure_hardware: true` and `user_authentication.enforced_by_secure_hardware: true`, with `validity_duration_seconds: 60`.
- **Closed window:** with the last unlock older than 60 s, `sign` printed nothing on stdout and nothing on stderr, and exited 0. Termux:API posted a "Termux:API Error / Error in ResultReturner" notification carrying `android.security.keystore.UserNotAuthenticatedException: User not authenticated`. `fm-askpass` treats exactly that empty result as "unlock needed".
- **Fingerprint unlock (S2):** after a lock and a **fingerprint** unlock, signing worked at once.
- **Determinism:** every signature inside the window was identical (384 bytes, one SHA-256 across 18 signatures over about 60 s). The v1 derivation is reproducible.
- **Expiry:** signing was refused again 61 s after the first success, with the screen still on and the phone in use. The window counts from the unlock, not from screen activity.

**S3 passed.** A test notification's button, tapped on the **locked** phone, ran its action (a toast and a timestamp) with no unlock.

**S4 passed, with a delay.** With `fm boot install` in place, Termux:Boot was opened once and the phone rebooted. A first reboot right after installing did nothing, because Termux:Boot had never been opened: Android keeps a never-opened app in its stopped state and sends it no boot broadcast. After that, Termux:Boot ran `fm-boot` on its own, with no app opened, about 2 minutes after boot. In the logs, boot was at about 22:38:58, `com.termux.boot` started at 22:41:01, and the notification was posted at 22:41:03. On an earlier boot, Termux was opened about 1 minute after boot and Termux:Boot ran 12 s later. Whether opening Termux makes it run sooner is unknown. Samsung delays `BOOT_COMPLETED` for third-party apps, so expect the notification a minute or two after you unlock. There is still only one notification (id `fm-boot`), which changes from "Tap Connect" to the outcome.

**S5 passed, including Connect tapped from the lock screen.** With Twingate off, Connect was tapped on the locked phone. The fingerprint prompt did not appear until after the unlock. After the fingerprint, the notification said CT110 is unreachable and asked whether Twingate is connected, and offered Retry. With Twingate on, Retry plus the fingerprint gave "CT110 connected" and opened Lavish (`fm port list`: `lavish ... running`).

**Finding: refused signatures post error notifications.** Each refused `sign` makes Termux:API post the error notification above. A connection attempted outside the window therefore shows one such notification. Something that retries, like the 3 s spike loop or a reconnecting Herdr, piles them up. The mitigations, decided 2026-11-18:
1. You turn off **Termux → Settings → Termux → Debugging → Logging → "Plugin Error Notifications"**. Termux:API checks this Termux preference (`plugin_error_notifications_enabled`, default on) before posting. Errors are still logged. It silences error notifications from every Termux plugin, not only the keystore.
2. `fm-askpass` gets a short cooldown: right after a refusal it refuses again without calling the Keystore, so a burst of retries makes at most one request.

**S8 passed: a fingerprint scan reopens the window.** With the real key `fm-ct110` (`-u 300`) and the phone left unlocked and idle for more than 300 s, a sign returned 0 bytes. Then `termux-fingerprint` returned `AUTH_RESULT_SUCCESS`, and a sign 1 s later returned the full 384 bytes. No lock or unlock happened in between. One caveat: a first attempt started from a detached background job never showed its dialog and timed out after 60 s. Run from a foreground terminal, the dialog appeared. fm commands, widgets and boot Connect (S5) run where the dialog shows. `fm-askpass` now uses this: on a refused signature it shows the fingerprint dialog once and retries the signature (#20).

**S7 passed.** The `herdr-ct110` widget exports `SSH_ASKPASS` and `SSH_ASKPASS_REQUIRE=force`, and Herdr's ssh inherited them: it attached to CT110's Herdr session with the new key. The widget also needs termux-exec's `LD_PRELOAD` (see below); the script is in [new-device.md](new-device.md#5-herdr-client-optional).

### Key switch results (2026-11-18 and 19)

The switch followed [Enrollment, rotation and rollback](#enrollment-rotation-and-rollback). Only hash prefixes, sizes and exit codes were recorded.

1. **Keystore key:** alias `fm-ct110`, RSA 3072, `-u 300`; `list` showed `inside_secure_hardware` and `enforced_by_secure_hardware` both true.
2. **New device key:** ED25519, encrypted with the v1-derived passphrase, comment `fm-ct110-ks`, mode 600. It opens with the derived passphrase and not with an empty one. The passphrase was never printed or stored.
3. **CT110 append:** done by Firstmate on CT110 from a prompt file uploaded with `fm push`. `authorized_keys` went from 6 to 7 lines; the new line appears once and its hash prefix matched the phone's `.pub`.
4. **Temporary config:** `fm status` and `fm port add lavish 14387 4387` (HTTP 200) worked with the new key. More than 300 s after an unlock, `fm status` showed the fingerprint dialog, and a scan connected.
5. **Real config:** switched to the new key and alias. The `fm-status`, `fm-lavish-open` and `fm-lavish-close` widgets and boot Connect's status step all worked.
6. **Herdr:** S7 above.
7. **Retire the old key:** Firstmate removed the old line (7 to 6 lines). With the old key, CT110 now answers `Permission denied (publickey,password)`; with the new key, `fm status` connected after a fingerprint scan. The old key files were then deleted on the phone. Recovery from now on is through Proxmox or Terminus, which has its own key.

**Finding: notification actions and widgets can run without termux-exec.** Boot Connect first failed with "Permission denied": ssh could not start `fm-askpass`, whose `#!/usr/bin/env sh` line needs termux-exec's `LD_PRELOAD`, and the notification action's environment did not have it. `fm_ssh_run` now adds the preload when `/usr/bin/env` is missing and `LD_PRELOAD` is empty (#20). Personal scripts such as `herdr-ct110` need the same one-line guard.

**Known gap:** boot Connect reports "Lavish not opened" when a Lavish tunnel is already running, because `fm port add` refuses a duplicate name. The tunnel itself is fine. Not fixed yet.

**Not yet rerun with the new key:** tracer H1-H5 as a set, and profiles S1, S2 and S4.

## Approval checklist

Each line is a separate approval, in this order. None is part of the docs PR.

- [x] Answer the [decisions](#decisions) (2026-11-18).
- [x] Approve this design (option A, boot shape), 2026-11-18.
- [x] Implementation PR 1: `fm-askpass` and `FM_KEY_KEYSTORE_ALIAS` plus tests (#14). Source only.
- [x] Implementation PR 2: `fm boot` plus tests (#15). Source only.
- [x] Device spike S1-S2: generate and then **delete** a throwaway Keystore key (2026-11-18, [results](#spike-results-observed-on-the-galaxy-fold-sm-f971u1-android-17-termuxapi-0530-2026-11-18)).
- [x] Device spike S3-S4 (2026-11-18): one harmless notification, and one harmless `~/.termux/boot` script installed then removed (with a reboot).
- [x] Generate the real Keystore key and the new encrypted device key on the phone (2026-11-18).
- [x] **CT110:** append the new public key to `authorized_keys`, keeping the old line (2026-11-18).
- [x] Switch the fm config; optionally update your `~/.ssh/config` for Herdr (both 2026-11-18).
- [x] `fm boot install` (activates the boot script), 2026-11-18; kept installed.
- [x] **CT110:** remove the old key's line, then delete the old key file on the phone (after confirming another way into CT110), 2026-11-19.

## Decisions

Recorded on 2026-11-18, from your answers:

1. **Mechanism:** option A, the Keystore-derived passphrase with the fm askpass helper. tergent stays an optional, unscheduled spike (S6).
2. **Unlock window N:** 300 seconds. Open connections outlive it; a reconnect after it needs a lock and unlock first. Since #20, a fingerprint scan in the dialog `fm-askpass` shows does the same (S8).
3. **Key:** rotate to a new key (two separately approved CT110 `authorized_keys` changes), not re-encrypt in place.
4. **Boot scope:** Connect runs `fm status` and then opens the Lavish tunnel.
5. **Presence confirmation:** yes, a `termux-fingerprint` prompt before Connect (UX only, not security).
6. **Herdr:** yes, the implementation documents the wrapper above for your `herdr-ct110` script.
