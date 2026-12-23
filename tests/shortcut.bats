#!/usr/bin/env bats

# fm shortcut: Termux:Widget scripts that run existing fm commands. Tests install
# real scripts into a sandbox ~/.shortcuts and run them as the widget would
# (executing the file directly), against the fake ssh and Termux:API commands.

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # literal text is deliberately unexpanded
load helpers

setup() {
  setup_sandbox
  make_termux
  SC=$HOME/.shortcuts
  ROOT=$SANDBOX/fm-root
  make_root "$ROOT"
  RFM=$ROOT/bin/fm
  write_config
}

teardown() {
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

sc() { run "$RFM" shortcut "$@"; }
ssh_calls() { count_calls '^ssh'; }
tunnel_starts() { count_calls '[|]-L[|]'; }
remove_fm_port() { rm "$ROOT/libexec/fm-port"; }

# widget ID [ARGS...]: run an installed script the way Termux:Widget does.
widget() {
  id=$1
  shift
  run "$SC/fm-$id" "$@"
}

# --- catalogue ------------------------------------------------------------

@test "list shows every shortcut with its capability and install state" {
  remove_fm_port
  sc list
  [ "$status" -eq 0 ]
  for id in status attach clip-show tunnel-list tunnel-add tunnel-delete lavish-open lavish-close note; do
    [[ $output == *"$id "* ]]
  done
  [[ $output == *"tunnel-list"*"needs fm port"* ]]
  [[ $output == *"status"*"missing"*"available"* ]]
  make_root "$SANDBOX/with-port"
  run "$SANDBOX/with-port/bin/fm" shortcut list
  [[ $output == *"tunnel-list"*"available"* && $output != *"needs fm port"* ]]
  [ ! -e "$SC" ]
  [ ! -s "$FAKE_LOG" ]
}

@test "usage mistakes are exit 2 with no effects" {
  sc
  [ "$status" -eq 2 ]
  for args in "frobnicate" "install" "remove" "install nosuch" "install --all status" "install --all" "remove --all" "install status attach" "remove status attach" "install status status" "remove status status" "install -x" "run" "run nosuch" "list extra" "install ../fm-status"; do
    # shellcheck disable=SC2086 # deliberate word split
    sc $args
    [ "$status" -eq 2 ] || { echo "accepted: $args"; return 1; }
  done
  [ ! -e "$SC" ]
  [ ! -s "$FAKE_LOG" ]
}

# --- install and the widget script ----------------------------------------

@test "single-ID installs write owner-only regular scripts for available commands" {
  remove_fm_port
  for id in status attach clip-show; do
    sc install "$id"
    [ "$status" -eq 0 ]
  done
  [[ $output == *"REFRESH"* ]]
  [ "$(stat -c %a "$SC")" = 700 ]
  [ "$(find "$SC" -mindepth 1 | LC_ALL=C sort | tr '\n' ' ')" = "$SC/fm-attach $SC/fm-clip-show $SC/fm-status " ]
  for id in status attach clip-show; do
    [ -f "$SC/fm-$id" ] && [ ! -L "$SC/fm-$id" ]
    [ "$(stat -c %a "$SC/fm-$id")" = 700 ]
    [ "$(sed -n 1p "$SC/fm-$id")" = "#!$PREFIX/bin/sh" ]
    [[ $(sed -n 2p "$SC/fm-$id") == "# dotfiles-termux shortcut: $id "* ]]
  done
  [ -z "$(find "$SC" -name '.*' -type f)" ]
  sc list
  [[ $output == *"status"*"installed"* && $output == *"tunnel-add"*"missing"*"needs fm port"* ]]
}

@test "the status widget script reaches only the dedicated route and reports the session" {
  sc install status
  [ "$status" -eq 0 ]
  widget status
  [ "$status" -eq 0 ]
  [ "$output" = 'session work on ct: running' ]
  [ "$(ssh_calls)" -eq 1 ]
  # Effective OpenSSH view of the call: only the device route, no inherited agent or config.
  grep -qx 'hostname ct110.twingate.test' "$FAKE_STATE/ssh-effective"
  grep -qx 'user device' "$FAKE_STATE/ssh-effective"
  grep -qx "identityfile $HOME/.ssh/device-key" "$FAKE_STATE/ssh-effective"
  grep -qx 'identitiesonly yes' "$FAKE_STATE/ssh-effective"
  grep -qx 'identityagent none' "$FAKE_STATE/ssh-effective"
  [[ $(grep '^ssh' "$FAKE_LOG") == *'|-F|none|'* ]]
  # The only remote word is the read-only list: nothing starts or attaches.
  [ "$(grep -c 'UNEXPECTED' "$FAKE_LOG" || true)" -eq 0 ]
  [[ $(grep '^ssh' "$FAKE_LOG") == *'|herdr|session|list|--json' ]]
}

@test "the status widget script passes fm's refusals and failures through" {
  sc install status
  export FAKE_LIST_SCRIPT=stopped
  widget status
  [ "$status" -eq 3 ]
  [[ $output == *"not running"* ]]
  export FAKE_LIST_SCRIPT=fail255
  widget status
  [ "$status" -eq 4 ]
  unset FAKE_LIST_SCRIPT FM_CONFIG
  widget status
  [ "$status" -eq 2 ]
  [[ $output == *"FM_HOST is not set"* ]]
}

@test "the attach widget script refuses without a terminal before any ssh" {
  sc install attach
  [ "$status" -eq 0 ]
  widget attach
  [ "$status" -eq 2 ]
  [[ $output == *"needs fm's stdin and stdout to be a terminal"* ]]
  [ "$(ssh_calls)" -eq 0 ]
  sc run attach extra
  [ "$status" -eq 2 ]
}

@test "the attach widget delegates exact-instance attach and its refusals" {
  sc install attach
  [ "$status" -eq 0 ]
  # Oracle: docs/interfaces.md's exact-instance contract. The installed public
  # script must preserve discovery refusal and mismatch, never retry or launch.
  FAKE_LIST_SCRIPT=running run script -q -e -c "'$SC/fm-attach'" /dev/null
  [ "$status" -eq 6 ]
  [[ $output == *"publishes no instance id"* ]]
  [ "$(ssh_calls)" -eq 1 ]
  refute grep -q 'attach-existing' "$FAKE_LOG"
  for spec in detach:0 mismatch:3; do
    reset_fakes
    FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=${spec%:*} run script -q -e -c "'$SC/fm-attach'" /dev/null
    [ "$status" -eq "${spec#*:}" ]
    [ "$(ssh_calls)" -eq 2 ]
    [[ $(calls) == *'|herdr|session|list|--json'* ]]
    [[ $(calls) == *'|-tt|'*'|herdr|attach-existing|--session|work|--instance-id|0123456789abcdef0123456789abcdef'* ]]
    refute grep -q 'UNEXPECTED' "$FAKE_LOG"
  done
}

@test "the clipboard widget script prints the Android clipboard through fm clip" {
  sc install clip-show
  [ "$status" -eq 0 ]
  printf 'héllo ✓\nsecond line' | "$RFM" clip set
  reset_fakes
  widget clip-show
  [ "$status" -eq 0 ]
  [ "$output" = $'héllo ✓\nsecond line' ]
  [ "$(count_calls '^termux-clipboard-get$')" -eq 1 ]
  [ "$(count_calls '^termux-clipboard-set')" -eq 0 ]
  [ "$(ssh_calls)" -eq 0 ]
  hide_fixture termux-clipboard-get
  widget clip-show
  [ "$status" -eq 5 ]
  [[ $output == *"Termux:API"* ]]
}

@test "the note widget dictates, keeps the note locally and uploads it through fm note" {
  mkdir -p "$SANDBOX/up"
  printf 'FM_UPLOAD_DIR=%s\n' "$SANDBOX/up" >>"$FM_CONFIG"
  export XDG_DATA_HOME=$HOME/.local/share
  sc install note
  [ "$status" -eq 0 ]
  printf 'call the vet' >"$FAKE_STATE/speech"
  widget note
  [ "$status" -eq 0 ]
  [[ $output == *"saved $XDG_DATA_HOME/fm/notes/note-"* && $output == *"uploaded "* ]]
  [ "$(cat "$SANDBOX"/up/note-*.txt)" = 'call the vet' ]
  [ "$(count_calls '^termux-speech-to-text')" -eq 1 ]
  [ "$(ssh_calls)" -eq 1 ]
  rm "$ROOT/libexec/fm-note"
  reset_fakes
  widget note
  [ "$status" -eq 6 ]
  [[ $output == *"nothing was run"* ]]
  [ "$(count_calls '^termux-speech-to-text')" -eq 0 ]
}

@test "on a terminal a widget waits for Enter so its output stays readable; attach does not" {
  command -v script >/dev/null || skip "script not installed"
  sc install status
  sc install attach
  # Under a pty the prompt follows fm's output; Enter (or EOF) closes it and
  # the shortcut exits with fm's own status.
  run timeout 10 script -q -e -c "$SC/fm-status" /dev/null </dev/null
  [[ $output == *"session work on ct: running"* ]]
  [[ $output == *"[fm shortcut status finished with exit 0; press Enter to close]"* ]]
  run sh -c 'printf "\n" | script -q -e -c "$1" /dev/null' _ "$SC/fm-status"
  [ "$status" -eq 0 ]
  [[ $output == *"press Enter to close"* ]]
  FAKE_LIST_SCRIPT=stopped run sh -c 'printf "\n" | script -q -e -c "$1" /dev/null' _ "$SC/fm-status"
  [ "$status" -eq 3 ]
  [[ $output == *"finished with exit 3"* ]]
  run timeout 10 script -q -e -c "$SC/fm-attach" /dev/null </dev/null
  [[ $output != *"press Enter to close"* ]]
}

# --- tunnel shortcuts: capability gate and composition --------------------

@test "the Lavish shortcuts open and close one real fm port tunnel, 14387 to 4387" {
  sc install lavish-open
  [ "$status" -eq 0 ]
  sc install lavish-close
  [ "$status" -eq 0 ]
  widget lavish-open
  [ "$status" -eq 0 ]
  [ "$output" = 'tunnel lavish: http://127.0.0.1:14387 -> ct loopback:4387 (running, pid 4242)' ]
  [ "$(tunnel_starts)" -eq 1 ]
  grep -qF '|-L|127.0.0.1:14387:127.0.0.1:4387|' "$FAKE_LOG"
  widget lavish-close
  [ "$status" -eq 0 ]
  [ "$output" = 'stopped tunnel lavish: 127.0.0.1:14387 -> ct loopback:4387' ]
  run "$RFM" port list
  [ "$output" = 'no tunnels' ]
}

@test "the Lavish shortcuts are refused while fm port is not installed" {
  remove_fm_port
  for id in lavish-open lavish-close; do
    sc install "$id"
    [ "$status" -eq 6 ]
    sc run "$id"
    [ "$status" -eq 6 ]
    [[ $output == *"nothing was run"* ]]
  done
  [ ! -e "$SC" ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "tunnel shortcuts are refused while fm port is not installed, with nothing run" {
  remove_fm_port
  # A decoy fm-port on PATH must never be what a shortcut falls through to.
  printf '#!/bin/sh\necho "decoy fm-port $*" >>"$FAKE_LOG"\n' >"$FIXTURES/fm-port"
  chmod +x "$FIXTURES/fm-port"
  for id in tunnel-list tunnel-add tunnel-delete; do
    sc install "$id"
    [ "$status" -eq 6 ] || { echo "$id: $status"; return 1; }
    [[ $output == *"no 'fm port' command"* ]]
    sc run "$id" a 1 2
    [ "$status" -eq 6 ]
    [[ $output == *"nothing was run"* ]]
  done
  [ ! -e "$SC" ]
  [ "$(count_calls 'fm-port')" -eq 0 ] || { echo "a shortcut fell through to an fm-port on PATH"; return 1; }
  [ "$(ssh_calls)" -eq 0 ]
}

@test "a shortcut installed earlier refuses once its command is gone" {
  sc install tunnel-list
  [ "$status" -eq 0 ]
  widget tunnel-list
  [ "$status" -eq 0 ]
  [ "$output" = 'no tunnels' ]
  remove_fm_port
  reset_fakes
  widget tunnel-list
  [ "$status" -eq 6 ]
  [[ $output == *"nothing was run"* ]]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "tunnel shortcuts run the real fm port, with arguments kept as single words and its exit status" {
  for id in tunnel-list tunnel-add tunnel-delete; do
    sc install "$id"
    [ "$status" -eq 0 ]
  done
  widget tunnel-list
  [ "$status" -eq 0 ]
  [ "$output" = 'no tunnels' ]
  widget tunnel-add 'two words' 8080 9000
  [ "$status" -eq 2 ]
  [[ $output == *"NAME must be "*", got 'two words'" ]]
  widget tunnel-add board 'ü ✓' 9000
  [ "$status" -eq 2 ]
  [[ $output == *"LOCAL_PORT must be "*", got 'ü ✓'" ]]
  widget tunnel-add board 8080 "it's"
  [ "$status" -eq 2 ]
  [[ $output == *"REMOTE_PORT must be "*", got 'it's'" ]]
  [ "$(ssh_calls)" -eq 0 ]
  FAKE_PORT_START=bindfail widget tunnel-add board 8080 9000
  [ "$status" -eq 4 ]
  widget tunnel-add board 8080 9000
  [ "$status" -eq 0 ]
  [ "$(grep -cF '|-L|127.0.0.1:8080:127.0.0.1:9000|' "$FAKE_LOG")" -eq 2 ]
  widget tunnel-list
  [ "$output" = 'board  127.0.0.1:8080 -> ct loopback:9000  running (pid 4242)' ]
  widget tunnel-delete board
  [ "$status" -eq 0 ]
  [ "$output" = 'stopped tunnel board: 127.0.0.1:8080 -> ct loopback:9000' ]
}

@test "tunnel shortcuts ask on a terminal, and refuse to guess without one" {
  command -v script >/dev/null || skip "script not installed"
  for id in tunnel-add tunnel-delete; do
    sc install "$id"
    [ "$status" -eq 0 ]
  done
  reset_fakes
  run script -q -e -c "$SC/fm-tunnel-add" /dev/null <<<$'lavish\n8080\n9000'
  [ "$status" -eq 0 ]
  [[ $output == *"Tunnel name:"* && $output == *"Local port"* && $output == *"Port on the host:"* ]]
  [[ $output == *"tunnel lavish: http://127.0.0.1:8080 -> ct loopback:9000 (running"* ]]
  run script -q -e -c "$SC/fm-tunnel-delete" /dev/null <<<'lavish'
  [ "$status" -eq 0 ]
  [[ $output == *"stopped tunnel lavish: 127.0.0.1:8080 -> ct loopback:9000"* ]]
  reset_fakes
  # No terminal on stdin and no arguments: usage error, nothing run.
  widget tunnel-add </dev/null
  [ "$status" -eq 2 ]
  [[ $output == *"tunnel-add needs NAME LOCAL_PORT REMOTE_PORT"* ]]
  widget tunnel-delete </dev/null
  [ "$status" -eq 2 ]
  [[ $output == *"tunnel-delete needs NAME"* ]]
  # An empty answer is refused before fm port is called.
  run script -q -e -c "$SC/fm-tunnel-delete" /dev/null <<<''
  [ "$status" -eq 2 ]
  [[ $output == *"tunnel-delete: empty or option-like value refused"* ]]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "option-like, empty or surplus tunnel arguments are refused by the shortcut, before fm port" {
  for args in "tunnel-add -x 1 2" "tunnel-add a -1 2" "tunnel-add a 1 --2" "tunnel-add '' 1 2" "tunnel-add a 1" "tunnel-add a 1 2 3" "tunnel-delete -f" "tunnel-delete a b" "tunnel-list x" "status x" "clip-show x" "lavish-open x" "lavish-close lavish" "note x"; do
    eval "set -- $args"
    sc run "$@"
    [ "$status" -eq 2 ] || { echo "accepted: $args"; return 1; }
    [[ $output == *"empty or option-like value refused" || $output == "fm: usage: fm shortcut run "* || $output == "fm: shortcut "*" takes no arguments" ]] ||
      { echo "not refused by the shortcut itself: $args: $output"; return 1; }
  done
  [ "$(ssh_calls)" -eq 0 ]
}

# --- ownership: only unmodified scripts written by fm are touched ---------

@test "install leaves another user's scripts, folders and links in ~/.shortcuts alone" {
  mkdir -p "$SC/tasks" "$SC/icons"
  printf '#!/bin/sh\necho mine\n' >"$SC/my-script"
  printf 'task\n' >"$SC/tasks/nightly"
  printf 'png\n' >"$SC/icons/my-script.png"
  chmod 750 "$SC"
  before=$(tree_sum "$SC")
  sc install status
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$SC")" = 750 ]
  [ "$(tree_sum "$SC" | grep -v 'fm-')" = "$before" ]
  sc remove status
  [ "$status" -eq 0 ]
  [ "$(tree_sum "$SC")" = "$before" ]
  [ -d "$SC/tasks" ] && [ -d "$SC/icons" ]
}

@test "a file, link or folder of the user's in the way is refused, and nothing is written" {
  mkdir -p "$SC"
  printf 'mine\n' >"$SC/fm-status"
  for case_no in file symlink dir; do
    rm -rf "${SC:?}/fm-status" "${SC:?}/fm-attach" "${SC:?}/fm-clip-show"
    case $case_no in
      file) printf 'mine\n' >"$SC/fm-attach" ;;
      symlink) printf 'x\n' >"$SANDBOX/target"; ln -s "$SANDBOX/target" "$SC/fm-attach" ;;
      dir) mkdir "$SC/fm-attach" ;;
    esac
    before=$(tree_sum "$SC")
    sc install attach
    [ "$status" -eq 7 ] || { echo "$case_no: $status $output"; return 1; }
    [[ $output == *"fm will not replace it"* ]]
    [ "$(tree_sum "$SC")" = "$before" ]
    [ ! -e "$SC/fm-status" ]
    sc remove attach
    [ "$status" -eq 7 ]
    [[ $output == *"will not remove"* ]]
    [ "$(tree_sum "$SC")" = "$before" ]
  done
  [ "$(cat "$SANDBOX/target")" = x ]
}

@test "an edited script is never replaced or removed" {
  sc install status
  [ "$status" -eq 0 ]
  printf 'echo my change\n' >>"$SC/fm-status"
  cp "$SC/fm-status" "$SANDBOX/edited"
  sc install status
  [ "$status" -eq 7 ]
  [[ $output == *"edited"* ]]
  sc remove status
  [ "$status" -eq 7 ]
  cmp "$SC/fm-status" "$SANDBOX/edited"
  sc list
  [[ $output == *"status"*"edited"* ]]
}

@test "reinstalling is idempotent; a moved checkout is reported stale and refreshed" {
  sc install status
  [ "$status" -eq 0 ]
  before=$(stat -c '%i %Y' "$SC/fm-status"; cksum <"$SC/fm-status")
  sc install status
  [ "$status" -eq 0 ]
  [[ $output == *"already installed"* && $output != *"REFRESH"* ]]
  [ "$(stat -c '%i %Y' "$SC/fm-status"; cksum <"$SC/fm-status")" = "$before" ]
  make_root "$SANDBOX/moved"
  run "$SANDBOX/moved/bin/fm" shortcut list
  [[ $output == *"status"*"stale"* ]]
  run "$SANDBOX/moved/bin/fm" shortcut install status
  [ "$status" -eq 0 ]
  [[ $output == *"refreshed fm-status"* ]]
  grep -q "$SANDBOX/moved/bin/fm" "$SC/fm-status"
  widget status
  [ "$status" -eq 0 ]
  [ "$output" = 'session work on ct: running' ]
}

@test "a checkout path with spaces, quotes and Unicode is quoted safely in the script" {
  root="$SANDBOX/fm roo't ✓ \$HOME"
  make_root "$root"
  for id in status tunnel-add; do
    run "$root/bin/fm" shortcut install "$id"
    [ "$status" -eq 0 ]
  done
  widget status
  [ "$status" -eq 0 ]
  widget tunnel-add n 1 2
  [ "$status" -eq 0 ]
  grep -qF '|-L|127.0.0.1:1:127.0.0.1:2|' "$FAKE_LOG"
  run env "$SC/fm-status"
  [ "$status" -eq 0 ]
}

@test "remove deletes only unmodified scripts of ours and is idempotent" {
  sc install status
  [ "$status" -eq 0 ]
  sc install attach
  [ "$status" -eq 0 ]
  sc install tunnel-list
  [ "$status" -eq 0 ]
  remove_fm_port
  for id in tunnel-list status; do
    sc remove "$id"
    [ "$status" -eq 0 ]
  done
  [ ! -e "$SC/fm-status" ] && [ ! -e "$SC/fm-tunnel-list" ]
  [ -e "$SC/fm-attach" ]
  sc remove status
  [ "$status" -eq 0 ]
  [[ $output == *"not installed"* ]]
  sc remove attach
  [ "$status" -eq 0 ]
  [ -z "$(find "$SC" -mindepth 1)" ]
}

# --- environment refusals -------------------------------------------------

@test "install and remove refuse outside Termux, and with an unusable PREFIX or ~/.shortcuts" {
  unset FAKE_ANDROID
  sc install status
  [ "$status" -eq 6 ]
  sc remove status
  [ "$status" -eq 6 ]
  [ ! -e "$SC" ]
  sc list
  [ "$status" -eq 0 ]
  export FAKE_ANDROID=1
  alt="$SANDBOX/a b/com.termux/files/usr"
  mkdir -p "$alt/bin"
  PREFIX=$alt run "$RFM" shortcut install status
  [ "$status" -eq 6 ]
  [[ $output == *"whitespace"* ]]
  [ ! -e "$SC" ]
  mkdir -p "$SANDBOX/elsewhere"
  ln -s "$SANDBOX/elsewhere" "$SC"
  for action in "install status" "remove status"; do
    # shellcheck disable=SC2086 # deliberate word split
    sc $action
    [ "$status" -eq 7 ]
    [[ $output == *"symlink"* ]]
  done
  [ -z "$(find "$SANDBOX/elsewhere" -mindepth 1)" ]
  rm "$SC"
  printf 'file\n' >"$SC"
  sc install status
  [ "$status" -eq 7 ]
  [[ $output == *"not a directory"* ]]
  [ "$(cat "$SC")" = file ]
}

@test "shortcuts never change the device route, key, ssh state or fm config" {
  mkdir -p "$HOME/.config/fm"
  cp "$FM_CONFIG" "$HOME/.config/fm/config"
  printf 'ssh-ed25519 pretend\n' >"$HOME/.ssh/device-key.pub"
  before=$(tree_sum "$HOME" | grep -v '\.shortcuts')
  config_before=$("$RFM" config)
  for id in status attach; do
    sc install "$id"
    [ "$status" -eq 0 ]
    widget "$id"
    sc remove "$id"
    [ "$status" -eq 0 ]
  done
  [ "$(tree_sum "$HOME" | grep -v '\.shortcuts')" = "$before" ]
  [ "$("$RFM" config)" = "$config_before" ]
}

@test "bulk and duplicate shortcut arguments refuse without changing installed files" {
  sc install status
  [ "$status" -eq 0 ]
  before=$(tree_sum "$HOME")
  for args in 'install --all' 'remove --all' 'install status attach' 'remove status attach' 'install status status' 'remove status status'; do
    # shellcheck disable=SC2086 # deliberate word split
    sc $args
    [ "$status" -eq 2 ]
    [ "$(tree_sum "$HOME")" = "$before" ]
  done
  [ ! -s "$FAKE_LOG" ]
}
