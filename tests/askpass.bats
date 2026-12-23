#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # hostile values are deliberately unexpanded
# shellcheck disable=SC2154 # $stderr is set by bats run --separate-stderr
# Unlock-gated device key: FM_KEY_KEYSTORE_ALIAS and bin/fm-askpass, against a
# fake termux-keystore and fake ssh. No real Keystore, key or host is used.
load helpers
bats_require_minimum_version 1.5.0

setup() {
  setup_sandbox
  ASKPASS=$REPO/bin/fm-askpass
  PROMPT="Enter passphrase for key '$HOME/.ssh/device-key': "
  COOL=$XDG_STATE_HOME/fm/askpass-refused
}

keystore_config() {
  write_config "FM_KEY_KEYSTORE_ALIAS=fm-device
"
}

# The passphrase the derivation must give, computed independently from the
# fake Keystore with the documented formula.
documented_formula_pass() {
  printf 'fm-ssh-passphrase-v1:device-key' | FAKE_LOG=/dev/null termux-keystore sign fm-device SHA256withRSA |
    od -An -v -tx1 | tr -d ' \n' | sha256sum | cut -d ' ' -f 1
}

ssh_lines() { grep '^ssh|' "$FAKE_LOG"; }
keystore_calls() { count_calls '^termux-keystore[|]'; }
fingerprint_calls() { count_calls '^termux-fingerprint[|]'; }

# --- configuration --------------------------------------------------------

@test "the Keystore alias is file-only, validated and shown by fm config" {
  keystore_config
  run "$FM" config
  [ "$status" -eq 0 ]
  [[ $output == *"FM_KEY_KEYSTORE_ALIAS=fm-device"* ]]
  run env FM_KEY_KEYSTORE_ALIAS=other "$FM" status
  [ "$status" -eq 2 ]
  [[ $output == *"must be set in the device config file, not the environment"* ]]
  for bad in '-x' 'a b' 'a;b' '$(id)' '.hidden'; do
    write_config "FM_KEY_KEYSTORE_ALIAS=$bad
"
    run "$FM" status
    [ "$status" -eq 2 ]
    [[ $output == *"FM_KEY_KEYSTORE_ALIAS must be a Keystore alias"* ]]
  done
  [ ! -s "$FAKE_LOG" ]
}

@test "without the alias fm config shows it unset and ssh gets no askpass" {
  write_config
  run "$FM" config
  [[ $output == *"FM_KEY_KEYSTORE_ALIAS=<unset>"* ]]
  run "$FM" status
  [ "$status" -eq 0 ]
  refute grep '^askpass-env' "$FAKE_LOG"
}

# --- route contract -------------------------------------------------------

@test "status sends byte-identical ssh arguments with and without the alias; only the environment differs" {
  write_config
  run "$FM" status
  [ "$status" -eq 0 ]
  plain=$(ssh_lines)
  reset_fakes
  keystore_config
  run "$FM" status
  [ "$status" -eq 0 ]
  [ "$(ssh_lines)" = "$plain" ]
  [ "$(grep -c '^askpass-env' "$FAKE_LOG")" -eq 1 ]
  grep -qxF "askpass-env|$REPO/bin/fm-askpass|force" "$FAKE_LOG"
  [[ $plain == *'|IdentitiesOnly=yes|'* && $plain == *'|IdentityAgent=none|'* && $plain == *'|-F|none|'* ]]
}

@test "tunnel start gets the askpass environment and identical arguments" {
  write_config
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  plain=$(ssh_lines | grep -- '|-f|-N|')
  run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  reset_fakes
  keystore_config
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [ "$(ssh_lines | grep -- '|-f|-N|')" = "$plain" ]
  grep -qxF "askpass-env|$REPO/bin/fm-askpass|force" "$FAKE_LOG"
  run "$FM" port delete lavish
  [ "$status" -eq 0 ]
}

@test "with the alias set, a missing termux-keystore is exit 5 before ssh" {
  keystore_config
  hide_fixture termux-keystore
  run "$FM" status
  [ "$status" -eq 5 ]
  [[ $output == *"termux-keystore not found"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "a key path longer than the 100 bytes of the ssh prompt is refused before ssh" {
  name=k$(printf '%0100d' 0)
  export FM_CONFIG=$SANDBOX/fm.conf
  printf 'FM_HOST=ct\nFM_HOSTNAME=h.test\nFM_SSH_USER=device\nFM_KEY_NAME=%s\nFM_SESSION=work\nFM_KEY_KEYSTORE_ALIAS=fm-device\n' "$name" >"$FM_CONFIG"
  mkdir -p "$HOME/.ssh"
  : >"$HOME/.ssh/$name"
  run "$FM" status
  [ "$status" -eq 2 ]
  [[ $output == *"longer than the 100 bytes"* ]]
  [ ! -s "$FAKE_LOG" ]
}

# --- end to end through the fake ssh --------------------------------------

@test "ssh asks the helper for the key passphrase and gets the derived one" {
  keystore_config
  export FAKE_ASKPASS=passphrase
  run "$FM" status
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_STATE/askpass-answer")" = "$(documented_formula_pass)" ]
}

@test "an expired unlock window fails the connection with the unlock hint" {
  keystore_config
  export FAKE_ASKPASS=passphrase FAKE_KEYSTORE=expired
  run "$FM" status
  [ "$status" -eq 4 ]
  [[ $output == *"lock and unlock the phone, then retry"* ]]
  [ ! -e "$FAKE_STATE/askpass-answer" ]
}

@test "a host-key confirmation through askpass is refused, so ssh fails" {
  keystore_config
  export FAKE_ASKPASS=hostkey
  run "$FM" status
  [ "$status" -eq 4 ]
  [[ $output == *"refused an ssh prompt"* ]]
  [ ! -e "$FAKE_STATE/askpass-answer" ]
  refute grep '^termux-keystore' "$FAKE_LOG"
}

# --- the helper itself ----------------------------------------------------

@test "the helper prints the deterministic derived passphrase for the exact prompt" {
  keystore_config
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$status" -eq 0 ]
  [[ $output =~ ^[0-9a-f]{64}$ ]]
  first=$output
  [ "$first" = "$(documented_formula_pass)" ]
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$output" = "$first" ]
  grep -qxF 'termux-keystore|sign|fm-device|SHA256withRSA' "$FAKE_LOG"
  [ "$(fingerprint_calls)" -eq 0 ]
}

@test "the helper refuses every other prompt with empty stdout and no Keystore call" {
  keystore_config
  for prompt in \
    "Are you sure you want to continue connecting (yes/no/[fingerprint])? " \
    "Enter passphrase for key '$HOME/.ssh/other-key': " \
    "Enter passphrase for key '$HOME/.ssh/device-key':" \
    "Enter passphrase for key '$HOME/.ssh/device-key'" \
    "device@ct110's password: " \
    "Enter passphrase for \"$HOME/.ssh/device-key\": " \
    ""; do
    run --separate-stderr "$ASKPASS" "$prompt"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ $stderr == *"refused an ssh prompt"* ]]
  done
  run --separate-stderr "$ASKPASS"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  run --separate-stderr "$ASKPASS" "$PROMPT" extra
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  refute grep -E '^termux-(keystore|fingerprint)' "$FAKE_LOG"
}

@test "Keystore refusals, failures, truncation and timeouts give the unlock hint and no passphrase" {
  keystore_config
  for mode in expired fail short; do
    rm -f "$COOL"
    run --separate-stderr env FAKE_KEYSTORE=$mode "$ASKPASS" "$PROMPT"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ $stderr == *"lock and unlock the phone, then retry"* ]]
  done
  rm -f "$COOL"
  run --separate-stderr env FAKE_TIMEOUT=1 "$ASKPASS" "$PROMPT"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "after a Keystore refusal the helper waits out a 10 s cooldown before asking again" {
  keystore_config
  run --separate-stderr env FAKE_KEYSTORE=expired FAKE_FINGERPRINT=failure "$ASKPASS" "$PROMPT"
  [ "$status" -eq 1 ]
  [ "$(keystore_calls)" -eq 1 ]
  [[ $(cat "$COOL") =~ ^[0-9]+$ ]]
  [ "$(stat -c %a "$COOL")" = 600 ]
  [ "$(stat -c %a "${COOL%/*}")" = 700 ]
  # A burst of retries inside the cooldown never reaches the Keystore, so
  # Termux:API posts no further error notifications.
  for _ in 1 2 3; do
    run --separate-stderr "$ASKPASS" "$PROMPT"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ $stderr == *"refused "*"s ago"* && $stderr == *"lock and unlock the phone"* ]]
  done
  [ "$(keystore_calls)" -eq 1 ] || { echo "a retry inside the cooldown asked the Keystore, so Termux:API posts another error notification"; return 1; }
  [ "$(fingerprint_calls)" -eq 1 ]
  # Once the cooldown has passed, the Keystore is asked again; success clears it.
  echo $(($(date +%s) - 11)) >"$COOL"
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$(documented_formula_pass)" ]
  [ ! -e "$COOL" ]
}

@test "the cooldown ignores garbage and future times, never follows a symlink, and prompt refusals do not start it" {
  keystore_config
  run --separate-stderr "$ASKPASS" "Are you sure you want to continue connecting (yes/no/[fingerprint])? "
  [ "$status" -eq 1 ]
  [ ! -e "$COOL" ]
  mkdir -p "${COOL%/*}"
  for junk in 'abc' '' "$(($(date +%s) + 3600))"; do
    printf '%s\n' "$junk" >"$COOL"
    reset_fakes
    run --separate-stderr "$ASKPASS" "$PROMPT"
    [ "$status" -eq 0 ]
    [ "$(keystore_calls)" -eq 1 ]
  done
  printf 'mine\n' >"$SANDBOX/target"
  ln -s "$SANDBOX/target" "$COOL"
  run --separate-stderr env FAKE_KEYSTORE=expired "$ASKPASS" "$PROMPT"
  [ "$status" -eq 1 ]
  [ "$(cat "$SANDBOX/target")" = mine ]
  [ -L "$COOL" ]
}

@test "the helper refuses without the alias, with a missing Keystore command, and on a terminal" {
  write_config
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ $stderr == *"FM_KEY_KEYSTORE_ALIAS is not set"* ]]
  keystore_config
  run --separate-stderr env FM_KEY_KEYSTORE_ALIAS=x "$ASKPASS" "$PROMPT"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  export FM_PROMPT=$PROMPT
  run script -q -e -c "'$ASKPASS' \"\$FM_PROMPT\"" /dev/null </dev/null
  [ "$status" -eq 2 ]
  [[ $output == *"refuses to write to a terminal"* ]]
  [[ ! $output =~ [0-9a-f]{64} ]]
  hide_fixture termux-keystore
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$status" -eq 5 ]
  [ -z "$output" ]
  refute grep '^termux-keystore' "$FAKE_LOG"
}

@test "the helper writes nothing secret: no files on success, only the cooldown timestamp after a refusal" {
  keystore_config
  before=$(home_listing; find "$TMPDIR" "$XDG_STATE_HOME" -mindepth 1 2>/dev/null | sort)
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$status" -eq 0 ]
  [ "$(home_listing; find "$TMPDIR" "$XDG_STATE_HOME" -mindepth 1 2>/dev/null | sort)" = "$before" ]
  run --separate-stderr env FAKE_KEYSTORE=expired "$ASKPASS" "$PROMPT"
  [ "$(home_listing; find "$TMPDIR" -mindepth 1 | sort)" = "$(printf '%s\n' "$before" | grep -v "^$XDG_STATE_HOME" || true)" ]
  [ "$(find "$XDG_STATE_HOME" -type f)" = "$COOL" ]
  [[ $(cat "$COOL") =~ ^[0-9]+$ ]]
}

# --- fingerprint retry ----------------------------------------------------

@test "a closed window is reopened by a fingerprint scan: one dialog, a second signature, the passphrase" {
  keystore_config
  run --separate-stderr env FAKE_KEYSTORE=locked "$ASKPASS" "$PROMPT"
  [ "$status" -eq 0 ]
  # Counted before documented_formula_pass, which asks the fake Keystore itself.
  [ "$(keystore_calls)" -eq 2 ]
  [ "$(fingerprint_calls)" -eq 1 ]
  grep -qF 'termux-fingerprint|-t|fm: unlock the device key|' "$FAKE_LOG"
  [ ! -e "$COOL" ]
  [ "$output" = "$(documented_formula_pass)" ]
}

@test "fm status through the fake ssh connects after the fingerprint retry" {
  keystore_config
  export FAKE_ASKPASS=passphrase FAKE_KEYSTORE=locked
  run "$FM" status
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_STATE/askpass-answer")" = "$(documented_formula_pass)" ]
  [ "$(fingerprint_calls)" -eq 1 ]
}

@test "a failed, unknown, malformed or timed-out scan keeps the refusal and starts the cooldown" {
  keystore_config
  for fp in failure error garbage timeout; do
    rm -f "$COOL"
    reset_fakes
    run --separate-stderr env FAKE_KEYSTORE=locked FAKE_FINGERPRINT=$fp "$ASKPASS" "$PROMPT"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ $stderr == *"fingerprint not confirmed"* && $stderr == *"lock and unlock the phone, then retry"* ]]
    [ "$(keystore_calls)" -eq 1 ]
    [ -s "$COOL" ]
  done
  # Inside the cooldown neither the Keystore nor the dialog is asked again.
  reset_fakes
  run --separate-stderr env FAKE_KEYSTORE=locked "$ASKPASS" "$PROMPT"
  [ "$status" -eq 1 ]
  [ "$(keystore_calls)" -eq 0 ]
  [ "$(fingerprint_calls)" -eq 0 ]
}

@test "an accepted scan the Keystore still refuses gives the unlock hint" {
  keystore_config
  run --separate-stderr env FAKE_KEYSTORE=expired "$ASKPASS" "$PROMPT"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ $stderr == *"still did not sign"* && $stderr == *"lock and unlock the phone, then retry"* ]]
  [ "$(keystore_calls)" -eq 2 ]
  [ -s "$COOL" ]
}

@test "without termux-fingerprint the helper refuses as before, with one Keystore call" {
  keystore_config
  hide_fixture termux-fingerprint
  run --separate-stderr env FAKE_KEYSTORE=locked "$ASKPASS" "$PROMPT"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ $stderr == *"lock and unlock the phone, then retry"* && $stderr != *fingerprint* ]]
  [ "$(keystore_calls)" -eq 1 ]
  [ -s "$COOL" ]
}

# --- fresh environments (notification actions) ----------------------------

# install_termux_exec_stand_in: a real shared library that is safe to preload here, placed
# where termux-exec lives under a sandbox PREFIX.
install_termux_exec_stand_in() {
  lib=${SANDBOX_LD_PRELOAD%%:*}
  [ -n "$lib" ] || lib=$(ldd "$(command -v sh)" 2>/dev/null | awk '/libc[.]so/{print $3; exit}')
  [ -f "$lib" ] || skip "no shared library to stand in for termux-exec"
  mkdir -p "$SANDBOX/prefix/lib"
  cp "$lib" "$SANDBOX/prefix/lib/libtermux-exec-ld-preload.so"
}

@test "without /usr/bin/env and LD_PRELOAD, ssh gets termux-exec so it can start the helper" {
  install_termux_exec_stand_in
  keystore_config
  export FAKE_ASKPASS=passphrase
  run env -u LD_PRELOAD PREFIX="$SANDBOX/prefix" FM_TEST_ENV_BIN="$SANDBOX/no-env" sh "$FM" status
  [ "$status" -eq 0 ]
  grep -qxF "askpass-preload|$SANDBOX/prefix/lib/libtermux-exec-ld-preload.so" "$FAKE_LOG"
  [ "$(cat "$FAKE_STATE/askpass-answer")" = "$(documented_formula_pass)" ]
}

@test "an existing LD_PRELOAD is kept, and nothing is added without the alias" {
  install_termux_exec_stand_in
  mine=$SANDBOX/prefix/lib/libtermux-exec-ld-preload.so
  keystore_config
  run env LD_PRELOAD="$mine" PREFIX="$SANDBOX/prefix" FM_TEST_ENV_BIN="$SANDBOX/no-env" sh "$FM" status
  [ "$status" -eq 0 ]
  grep -qxF "askpass-preload|$mine" "$FAKE_LOG"
  reset_fakes
  write_config
  run env -u LD_PRELOAD PREFIX="$SANDBOX/prefix" FM_TEST_ENV_BIN="$SANDBOX/no-env" sh "$FM" status
  [ "$status" -eq 0 ]
  refute grep '^askpass-' "$FAKE_LOG"
}

@test "a real ssh-keygen key encrypted with the derived passphrase opens with it, and only with it" {
  keygen=${REAL_SSH_BIN%/*}/ssh-keygen
  [ -x "$keygen" ] || skip "ssh-keygen is not installed next to ssh"
  keystore_config
  run --separate-stderr "$ASKPASS" "$PROMPT"
  [ "$status" -eq 0 ]
  pass=$output
  rm -f "$HOME/.ssh/device-key"
  "$keygen" -q -t ed25519 -N "$pass" -C throwaway -f "$HOME/.ssh/device-key"
  "$keygen" -y -P "$pass" -f "$HOME/.ssh/device-key" >/dev/null
  refute "$keygen" -y -P '' -f "$HOME/.ssh/device-key"
  refute "$keygen" -y -P "x$pass" -f "$HOME/.ssh/device-key"
}
