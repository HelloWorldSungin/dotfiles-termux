#!/usr/bin/env bats

# fm boot: the attended Termux:Boot handoff. Tests install the real script into a
# sandbox ~/.termux/boot, run it the way Termux:Boot does (executing the file),
# then "tap" the notification buttons by running their recorded actions, against
# the fake ssh, termux-notification and termux-fingerprint.

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # literal text is deliberately unexpanded
load helpers

setup() {
  setup_sandbox
  make_termux
  BOOT=$HOME/.termux/boot/fm-boot
  write_config
}

teardown() {
  "$FM" port delete lavish >/dev/null 2>&1 || true
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

note() { cat "$FAKE_STATE/notification-$1"; }

# tap BUTTON: run a notification button's action as Termux would (sh -c).
tap() {
  run sh -c "$(note "$1-action")"
}

# --- install, status, remove, ownership ----------------------------------

@test "nothing creates the boot script implicitly; status reports missing" {
  run "$FM" boot status
  [ "$status" -eq 0 ]
  [[ $output == *"$BOOT: missing"* ]]
  [ ! -e "$HOME/.termux/boot" ]
  [ ! -s "$FAKE_LOG" ]
}

@test "install writes one owned 0700 script that only runs fm boot notify; remove takes it out" {
  run "$FM" boot install
  [ "$status" -eq 0 ]
  [[ $output == *"installed $BOOT"* ]]
  [ -f "$BOOT" ] && [ -x "$BOOT" ]
  [ "$(stat -c %a "$BOOT")" = 700 ]
  [ "$(stat -c %a "$HOME/.termux/boot")" = 700 ]
  [ "$(sed -n 1p "$BOOT")" = "#!$PREFIX/bin/sh" ]
  [[ $(sed -n 2p "$BOOT") == '# dotfiles-termux boot: fm-boot '* ]]
  [ "$(tail -n 1 "$BOOT")" = "PREFIX='$PREFIX' exec '$PREFIX/bin/sh' '$REPO/bin/fm' boot notify" ]
  [ "$(find "$HOME/.termux/boot" -mindepth 1 | wc -l)" -eq 1 ]
  run "$FM" boot status
  [[ $output == *": installed"* ]]
  run "$FM" boot install
  [ "$status" -eq 0 ]
  [[ $output == *"already installed"* ]]
  run "$FM" boot remove
  [ "$status" -eq 0 ]
  [ ! -e "$BOOT" ]
  run "$FM" boot remove
  [ "$status" -eq 0 ]
  [[ $output == *"not installed"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "an edited, foreign or symlinked boot script is refused with exit 7 and left alone" {
  run "$FM" boot install
  printf 'echo mine\n' >>"$BOOT"
  before=$(cat "$BOOT")
  for op in install remove; do
    run "$FM" boot "$op"
    [ "$status" -eq 7 ]
    [[ $output == *"was edited"* ]]
    [ "$(cat "$BOOT")" = "$before" ]
  done
  printf '#!/bin/sh\necho other\n' >"$BOOT"
  for op in install remove; do
    run "$FM" boot "$op"
    [ "$status" -eq 7 ]
    [[ $output == *"was not written by fm boot"* ]]
  done
  rm "$BOOT"
  ln -s /bin/true "$BOOT"
  run "$FM" boot install
  [ "$status" -eq 7 ]
  [ -L "$BOOT" ]
  rm "$BOOT"
  rmdir "$HOME/.termux/boot"
  ln -s "$SANDBOX" "$HOME/.termux/boot"
  run "$FM" boot install
  [ "$status" -eq 7 ]
  [[ $output == *"is a symlink"* ]]
  [ ! -e "$SANDBOX/fm-boot" ]
  run "$FM" boot status
  [[ $output == *": blocked"* ]]
}

@test "a script written for another checkout is refreshed, never duplicated" {
  run "$FM" boot install
  sed "s#$REPO#/old/checkout#" "$BOOT" >"$SANDBOX/old"
  # Re-mark it so it is ours but stale (as an older checkout would have written it).
  body=$(sed 2d "$SANDBOX/old")
  sum=$(printf '%s\n' "$body" | cksum | { read -r c s _; printf '%s %s' "$c" "$s"; })
  { printf '%s\n' "$body" | sed -n 1p; printf '# dotfiles-termux boot: fm-boot %s\n' "$sum"; printf '%s\n' "$body" | sed 1d; } >"$BOOT"
  run "$FM" boot status
  [[ $output == *": stale"* ]]
  run "$FM" boot install
  [ "$status" -eq 0 ]
  [[ $output == *"refreshed"* ]]
  grep -qF "'$REPO/bin/fm' boot notify" "$BOOT"
}

@test "install and remove refuse outside Termux and with a whitespace PREFIX" {
  unset FAKE_ANDROID
  run "$FM" boot install
  [ "$status" -eq 6 ]
  [ ! -e "$HOME/.termux/boot" ]
  export FAKE_ANDROID=1
  mkdir -p "$SANDBOX/a b/com.termux/files/usr/bin"
  run env PREFIX="$SANDBOX/a b/com.termux/files/usr" "$FM" boot install
  [[ $output == *"PREFIX contains whitespace"* ]]
  [ "$status" -eq 6 ]
  [ ! -e "$BOOT" ]
}

@test "usage errors are exit 2" {
  run "$FM" boot
  [ "$status" -eq 2 ]
  run "$FM" boot bogus
  [ "$status" -eq 2 ]
  run "$FM" boot install extra
  [ "$status" -eq 2 ]
  run "$FM" boot help
  [ "$status" -eq 0 ]
  [[ $output == *"fm boot connect"* ]]
  run "$FM" help
  [[ $output == *boot* ]]
}

# --- the boot run: notification only ---------------------------------------

@test "the boot script posts one notification and makes no ssh, Keystore, fingerprint or wake-lock call" {
  run "$FM" boot install
  run "$BOOT"
  [ "$status" -eq 0 ]
  [[ $output == *"nothing was connected"* ]]
  [ "$(wc -l <"$FAKE_LOG")" -eq 1 ]
  [ "$(count_calls '^termux-notification[|]')" -eq 1 ]
  refute grep -E '^(ssh|termux-keystore|termux-fingerprint|termux-wake)' "$FAKE_LOG"
  [ "$(note id)" = fm-boot ]
  [ "$(note button1)" = Connect ]
  [ "$(note button2)" = Dismiss ]
  [ "$(note button1-action)" = "PREFIX='$PREFIX' PATH='$PREFIX/bin':\"\$PATH\" exec '$PREFIX/bin/sh' '$REPO/bin/fm' boot connect" ]
  [ "$(note button2-action)" = "exec '$PREFIX/bin/termux-notification-remove' fm-boot" ]
  [ -z "$(find "$XDG_STATE_HOME" -path '*ports*' -mindepth 1 2>/dev/null)" ]
}

@test "the boot run works with no PREFIX in its environment, and fails cleanly without Termux:API" {
  run "$FM" boot install
  run env -i HOME="$HOME" FAKE_LOG="$FAKE_LOG" FAKE_STATE="$FAKE_STATE" PATH="$SANDBOX/shbin:$FIXTURES:$SANDBOX_SYSTEM_PATH" FAKE_ANDROID=1 "$BOOT"
  [ "$status" -eq 0 ]
  hide_fixture termux-notification
  reset_fakes
  run "$BOOT"
  [ "$status" -eq 5 ]
  [ ! -s "$FAKE_LOG" ]
}

# --- Connect ---------------------------------------------------------------

@test "Connect asks for a fingerprint, runs status, opens Lavish and reports it" {
  run "$FM" boot notify
  reset_fakes
  tap button1
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$FAKE_LOG" | cut -d '|' -f 1)" = termux-fingerprint ]
  grep -qF 'termux-fingerprint|-t|Connect to CT110|' "$FAKE_LOG"
  grep -q '^ssh|.*|herdr|session|list|--json$' "$FAKE_LOG"
  grep -q -- '^ssh|.*|-L|127.0.0.1:14387:127.0.0.1:4387|' "$FAKE_LOG"
  [ "$(note title)" = 'CT110 connected' ]
  [[ $(note content) == *'http://127.0.0.1:14387'* ]]
  [ "$(note button1)" = Dismiss ]
  run "$FM" port list
  [[ $output == *lavish*running* ]]
}

@test "a failed, unknown or malformed fingerprint answer connects nothing" {
  for mode in failure error garbage timeout; do
    reset_fakes
    run env FAKE_FINGERPRINT=$mode "$FM" boot connect
    [ "$status" -ne 0 ]
    refute grep '^ssh' "$FAKE_LOG"
    [ "$(note title)" = 'CT110: not connected' ]
    [ "$(note button1)" = Retry ]
  done
}

@test "no Twingate route is exit 4 with a Retry; Retry connects once the route is back" {
  export FAKE_LIST_SCRIPT=fail255
  run "$FM" boot connect
  [ "$status" -eq 4 ]
  [ "$(note title)" = 'CT110 unreachable' ]
  [[ $(note content) == *Twingate* ]]
  [ "$(note button1)" = Retry ]
  [ "$(count_calls '[|]-L[|]')" -eq 0 ]
  unset FAKE_LIST_SCRIPT
  tap button1
  [ "$status" -eq 0 ]
  [ "$(note title)" = 'CT110 connected' ]
}

@test "an expired unlock window is reported as unlock needed, not as a Twingate problem" {
  write_config "FM_KEY_KEYSTORE_ALIAS=fm-device
"
  export FAKE_ASKPASS=passphrase FAKE_KEYSTORE=expired
  run "$FM" boot connect
  [ "$status" -eq 4 ]
  [ "$(note title)" = 'CT110: unlock needed' ]
  [ "$(note button1)" = Retry ]
  [ "$(count_calls '[|]-L[|]')" -eq 0 ]
  # Unlocking (the Keystore signs again) and tapping Retry once the askpass
  # cooldown has passed connects.
  export FAKE_KEYSTORE=ok
  echo $(($(date +%s) - 11)) >"$XDG_STATE_HOME/fm/askpass-refused"
  tap button1
  [ "$status" -eq 0 ]
  [ "$(note title)" = 'CT110 connected' ]
}

@test "a stopped session is exit 3 and no tunnel is opened" {
  export FAKE_LIST_SCRIPT=stopped
  run "$FM" boot connect
  [ "$status" -eq 3 ]
  [ "$(note title)" = 'CT110: session not running' ]
  [ "$(count_calls '[|]-L[|]')" -eq 0 ]
}

@test "a Lavish failure is reported separately from the successful status" {
  export FAKE_PORT_START=bindfail
  run "$FM" boot connect
  [ "$status" -eq 4 ]
  [ "$(note title)" = 'CT110 running, Lavish not opened' ]
  [[ $(note content) == *'fm port add exited 4'* ]]
  [ "$(note button1)" = Retry ]
}

@test "a checkout without fm port reports the session and opens nothing" {
  ROOT=$SANDBOX/fm-root
  make_root "$ROOT"
  rm "$ROOT/libexec/fm-port"
  run "$ROOT/bin/fm" boot connect
  [ "$status" -eq 0 ]
  [ "$(note title)" = 'CT110 connected' ]
  [[ $(note content) == *'no fm port'* ]]
  [ "$(count_calls '[|]-L[|]')" -eq 0 ]
}

@test "connect needs Termux:API commands and Termux's PREFIX" {
  hide_fixture termux-fingerprint
  run "$FM" boot connect
  [ "$status" -eq 5 ]
  [ ! -s "$FAKE_LOG" ]
  run env PREFIX=/usr "$FM" boot connect
  [ "$status" -eq 6 ]
}
