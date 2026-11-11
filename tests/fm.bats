#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # hostile and literal test strings are deliberately unexpanded
load helpers

setup() {
  setup_sandbox
}

# --- dispatcher ---------------------------------------------------------

@test "no arguments prints usage and exits 2" {
  run "$FM"
  [ "$status" -eq 2 ]
  [[ $output == *"usage: fm"* ]]
}

@test "help lists the commands and exits 0" {
  run "$FM" help
  [ "$status" -eq 0 ]
  [[ $output == *attach* && $output == *status* && $output == *clip* && $output == *config* ]]
}

@test "unknown and malformed commands are refused without running anything" {
  for bad in nosuch ../bootstrap 'a/b' -x 'Attach' '' 'a b'; do
    run "$FM" "$bad"
    [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
  done
  [ ! -s "$FAKE_LOG" ]
}

@test "works through a symlink on PATH" {
  mkdir -p "$SANDBOX/linkbin"
  ln -s "$FM" "$SANDBOX/linkbin/fm"
  run "$SANDBOX/linkbin/fm" help
  [ "$status" -eq 0 ]
  [[ $output == *"usage: fm"* ]]
}

# --- configuration ------------------------------------------------------

@test "config without a file shows defaults and does not touch the network" {
  export FM_CONFIG=$SANDBOX/missing.conf
  run "$FM" config
  [ "$status" -eq 0 ]
  [[ $output == *"not found"* && $output == *"FM_HOST=<unset>"* && $output == *"FM_RECONNECT_ATTEMPTS=5"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "attach and status without host or session fail with exit 2 and a pointer" {
  export FM_CONFIG=$SANDBOX/missing.conf
  for sub in attach status; do
    run "$FM" "$sub"
    [ "$status" -eq 2 ]
    [[ $output == *FM_HOST* ]]
  done
  printf 'FM_HOST=ct\n' >"$SANDBOX/c"
  FM_CONFIG=$SANDBOX/c run "$FM" attach
  [ "$status" -eq 2 ]
  [[ $output == *FM_SESSION* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "config file: comments, blanks, spaces, quotes; env wins over file" {
  export FM_CONFIG=$SANDBOX/fm.conf
  cat >"$FM_CONFIG" <<'CFG'
# a comment

  FM_HOST = "my-host"
FM_SESSION='Work.1'
FM_RECONNECT_ATTEMPTS=7
CFG
  run "$FM" config
  [ "$status" -eq 0 ]
  [[ $output == *"FM_HOST=my-host"* && $output == *"FM_SESSION=Work.1"* && $output == *"FM_RECONNECT_ATTEMPTS=7"* ]]
  FM_HOST=other run "$FM" config
  [[ $output == *"FM_HOST=other"* ]]
}

@test "config file without trailing newline is read completely" {
  export FM_CONFIG=$SANDBOX/fm.conf
  printf 'FM_HOST=ct\nFM_SESSION=last' >"$FM_CONFIG"
  run "$FM" config
  [[ $output == *"FM_SESSION=last"* ]]
}

@test "config path may contain spaces and unicode" {
  dir="$SANDBOX/dir with space/caf"$'\xc3\xa9'
  mkdir -p "$dir"
  export FM_CONFIG=$dir/fm.conf
  printf 'FM_HOST=ct\nFM_SESSION=work\n' >"$FM_CONFIG"
  run "$FM" config
  [ "$status" -eq 0 ]
  [[ $output == *"FM_HOST=ct"* ]]
}

@test "default config path follows XDG_CONFIG_HOME then HOME" {
  mkdir -p "$HOME/.config/fm"
  printf 'FM_HOST=fromhome\nFM_SESSION=w\n' >"$HOME/.config/fm/config"
  run "$FM" config
  [[ $output == *"FM_HOST=fromhome"* ]]
  mkdir -p "$SANDBOX/xdg/fm"
  printf 'FM_HOST=fromxdg\nFM_SESSION=w\n' >"$SANDBOX/xdg/fm/config"
  XDG_CONFIG_HOME=$SANDBOX/xdg run "$FM" config
  [[ $output == *"FM_HOST=fromxdg"* ]]
}

@test "unknown key, missing equals and a directory as config are exit 2" {
  export FM_CONFIG=$SANDBOX/fm.conf
  printf 'FM_HOST=ct\nFM_HOTS=x\n' >"$FM_CONFIG"
  run "$FM" config
  [ "$status" -eq 2 ]
  [[ $output == *"unknown key 'FM_HOTS'"* && $output == *":2:"* ]]
  printf 'FM_HOST ct\n' >"$FM_CONFIG"
  run "$FM" config
  [ "$status" -eq 2 ]
  [[ $output == *"expected KEY=VALUE"* ]]
  mkdir "$SANDBOX/adir"
  FM_CONFIG=$SANDBOX/adir run "$FM" config
  [ "$status" -eq 2 ]
}

@test "hostile values are rejected, never executed, and never reach ssh" {
  export FM_CONFIG=$SANDBOX/fm.conf
  for host in '-oProxyCommand=touch$IFS'"$SANDBOX"/pwned 'ct;touch pwned' '$(touch '"$SANDBOX"'/pwned)' 'a b' '`touch x`' 'ct|x' 'ct&' '.hidden' ''; do
    printf 'FM_HOST=%s\nFM_SESSION=work\n' "$host" >"$FM_CONFIG"
    run "$FM" attach
    [ "$status" -eq 2 ] || { echo "accepted host: $host"; return 1; }
  done
  for sess in 'a b' 'x;y' '$(id)' '-x' '.x' '../x' 'a/b' "$(printf 'a%.0s' $(seq 65))"; do
    printf 'FM_HOST=ct\nFM_SESSION=%s\n' "$sess" >"$FM_CONFIG"
    run "$FM" attach
    [ "$status" -eq 2 ] || { echo "accepted session: $sess"; return 1; }
  done
  for bin in 'herdr;id' '-x' 'a b' '$(id)'; do
    printf 'FM_HOST=ct\nFM_SESSION=work\nFM_HERDR_BIN=%s\n' "$bin" >"$FM_CONFIG"
    run "$FM" attach
    [ "$status" -eq 2 ] || { echo "accepted herdr bin: $bin"; return 1; }
  done
  [ ! -e "$SANDBOX/pwned" ] && [ ! -e pwned ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "numeric settings are range checked" {
  write_config
  for pair in FM_CONNECT_TIMEOUT=0 FM_CONNECT_TIMEOUT=121 FM_KEEPALIVE_COUNT=x FM_RECONNECT_ATTEMPTS=-1 FM_RECONNECT_ATTEMPTS=51 FM_RECONNECT_DELAY=0 FM_KEEPALIVE_INTERVAL=1e3 FM_RECONNECT_DELAY=99999; do
    run env "$pair" "$FM" config
    [ "$status" -eq 2 ] || { echo "accepted: $pair"; return 1; }
  done
  run env FM_RECONNECT_ATTEMPTS=0 "$FM" config
  [ "$status" -eq 0 ]
}

# --- status / attach: Herdr safety contract -------------------------------

@test "status reports a running session using only the read-only list call" {
  write_config
  run "$FM" status
  [ "$status" -eq 0 ]
  [[ $output == *"session work on ct: running"* ]]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ "$(count_calls ATTACH)" -eq 0 ]
  grep -q -F '|-T|' "$FAKE_LOG"
  grep -q -F '|herdr|session|list|--json' "$FAKE_LOG"
}

@test "attach issues exactly one list then one attach, with safe ssh options" {
  write_config
  run "$FM" attach
  [ "$status" -eq 0 ]
  [ "$(count_calls '^ssh[|]')" -eq 2 ]
  list=$(grep '^ssh' "$FAKE_LOG" | sed -n 1p)
  attach=$(grep '^ssh' "$FAKE_LOG" | sed -n 2p)
  [[ $list == *'|-T|'* && $list == *'|--|ct|herdr|session|list|--json' ]]
  [[ $attach == *'|-t|'* && $attach == *'|--|ct|herdr|session|attach|work' ]]
  for line in "$list" "$attach"; do
    [[ $line == *'|ClearAllForwardings=yes|'* ]]
    [[ $line == *'ConnectTimeout=10'* && $line == *'ServerAliveInterval=15'* && $line == *'ServerAliveCountMax=3'* ]]
  done
  # list strictly precedes attach
  [ "$(grep -n '^ssh' "$FAKE_LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n ATTACH "$FAKE_LOG" | cut -d: -f1)" ]
}

@test "attach never opens tunnels, listeners, or reverse SSH" {
  write_config
  run "$FM" attach
  [ "$status" -eq 0 ]
  refute grep -E '[|]-(R|L|D|W|N|f|g|M|O)([|]|[0-9A-Za-z])' "$FAKE_LOG"
  refute grep -Ei 'RemoteForward|LocalForward|DynamicForward|sshd|ProxyCommand' "$FAKE_LOG"
}

@test "attach refuses a stopped session and sends no attach" {
  write_config
  export FAKE_LIST_SCRIPT=stopped
  run "$FM" attach
  [ "$status" -eq 3 ]
  [[ $output == *'"work"'* && $output == *"not running"* && $output == *"never starts"* ]]
  [ "$(count_calls ATTACH)" -eq 0 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ "$(count_calls sleep)" -eq 0 ]
}

@test "attach refuses an unparseable or empty list answer (fail closed)" {
  write_config
  for mode in garbage empty; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode run "$FM" attach
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status"; return 1; }
    [ "$(count_calls ATTACH)" -eq 0 ]
  done
}

@test "a different running session with a similar name does not count" {
  write_config
  FAKE_LIST_SCRIPT=other run "$FM" status
  [ "$status" -eq 3 ]
  # '.' in a name is literal, not a regex wildcard
  printf 'FM_HOST=ct\nFM_SESSION=w.rk\n' >"$FM_CONFIG"
  run "$FM" status
  [ "$status" -eq 3 ]
  [ "$(count_calls ATTACH)" -eq 0 ]
}

@test "herdr missing on the host is a refusal, not a retry" {
  write_config 'FM_RECONNECT_ATTEMPTS=3
'
  FAKE_LIST_SCRIPT=fail127 run "$FM" attach
  [ "$status" -eq 3 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ "$(count_calls sleep)" -eq 0 ]
}

@test "FM_HERDR_BIN is used verbatim for both remote commands" {
  write_config 'FM_HERDR_BIN=~/.local/bin/herdr
'
  run "$FM" attach
  [ "$status" -eq 0 ]
  grep -q -F '|--|ct|~/.local/bin/herdr|session|list|--json' "$FAKE_LOG"
  grep -q -F '|--|ct|~/.local/bin/herdr|session|attach|work' "$FAKE_LOG"
}

@test "the default session is attached by name like any other" {
  printf 'FM_HOST=ct\nFM_SESSION=default\n' >"$SANDBOX/d.conf"
  FM_CONFIG=$SANDBOX/d.conf FAKE_SESSION=default run "$FM" attach
  [ "$status" -eq 0 ]
  grep -q -F '|--|ct|herdr|session|attach|default' "$FAKE_LOG"
}

# --- reconnect ------------------------------------------------------------

@test "unreachable host with no retry budget exits 4 after one try" {
  write_config 'FM_RECONNECT_ATTEMPTS=0
'
  FAKE_LIST_SCRIPT=fail255 run "$FM" attach
  [ "$status" -eq 4 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ "$(count_calls sleep)" -eq 0 ]
}

@test "unreachable host retries within budget then exits 4 without ever attaching" {
  write_config 'FM_RECONNECT_ATTEMPTS=2
FM_RECONNECT_DELAY=7
'
  FAKE_LIST_SCRIPT=fail255 run "$FM" attach
  [ "$status" -eq 4 ]
  [ "$(count_calls '^ssh[|]')" -eq 3 ]
  [ "$(count_calls 'sleep 7')" -eq 2 ]
  [ "$(count_calls ATTACH)" -eq 0 ]
  [[ $output == *"reconnecting"* ]]
}

@test "a dropped attach reconnects, re-checks the session, and re-attaches" {
  write_config
  FAKE_ATTACH_SCRIPT="255 0" run "$FM" attach
  [ "$status" -eq 0 ]
  [ "$(count_calls ATTACH)" -eq 2 ]
  [ "$(count_calls '^ssh.*list')" -eq 2 ]
  [ "$(count_calls 'sleep 3')" -eq 1 ]
}

@test "a session that stopped during the outage is not recreated" {
  write_config
  FAKE_LIST_SCRIPT="running stopped" FAKE_ATTACH_SCRIPT="255" run "$FM" attach
  [ "$status" -eq 3 ]
  [ "$(count_calls ATTACH)" -eq 1 ]
  [[ $output == *"not running"* ]]
}

@test "a clean detach (exit 0) ends fm without retrying" {
  write_config
  FAKE_ATTACH_SCRIPT="0 255" run "$FM" attach
  [ "$status" -eq 0 ]
  [ "$(count_calls ATTACH)" -eq 1 ]
  [ "$(count_calls sleep)" -eq 0 ]
}

@test "a non-transport attach failure is reported once and not retried" {
  write_config
  FAKE_ATTACH_SCRIPT="7" run "$FM" attach
  [ "$status" -eq 1 ]
  [[ $output == *"status 7"* ]]
  [ "$(count_calls ATTACH)" -eq 1 ]
  [ "$(count_calls sleep)" -eq 0 ]
}

@test "a signal exit from ssh is propagated, not retried" {
  write_config
  FAKE_ATTACH_SCRIPT="130" run "$FM" attach
  [ "$status" -eq 130 ]
  [ "$(count_calls sleep)" -eq 0 ]
}

@test "the retry budget counts consecutive failures: a long healthy attach resets it" {
  write_config 'FM_RECONNECT_ATTEMPTS=1
'
  # attach 1: 0s->1s lost (budget used); attach 2: 1s->200s healthy then lost
  # (budget reset); attach 3 succeeds. Without the reset, attach 2's loss
  # would exhaust the budget.
  FAKE_ATTACH_SCRIPT="255 255 0" FAKE_DATE_SCRIPT="0 1 1 200 200 201" run "$FM" attach
  [ "$status" -eq 0 ]
  [ "$(count_calls ATTACH)" -eq 3 ]
}

@test "without a healthy attach the same sequence exhausts the budget" {
  write_config 'FM_RECONNECT_ATTEMPTS=1
'
  FAKE_ATTACH_SCRIPT="255 255 0" FAKE_DATE_SCRIPT="0 1 1 2 2 3" run "$FM" attach
  [ "$status" -eq 4 ]
  [ "$(count_calls ATTACH)" -eq 2 ]
}

@test "extra arguments to attach, status, config are usage errors" {
  write_config
  for sub in attach status config; do
    run "$FM" "$sub" extra
    [ "$status" -eq 2 ]
  done
  [ ! -s "$FAKE_LOG" ]
}

@test "missing ssh binary is exit 5" {
  run sh -c '. "$1/lib/fm-common.sh"; fm_require_cmd definitely-not-a-command "install it"' sh "$REPO"
  [ "$status" -eq 5 ]
  [[ $output == *"definitely-not-a-command not found. install it"* ]]
}

# --- clipboard fallback -----------------------------------------------------

@test "clip set stores stdin exactly and clip get returns it" {
  payload=$'line one\nline two \xe2\x9c\x93 \xf0\x9f\x98\x80\n\ttabbed $HOME `x` "q"'
  printf '%s' "$payload" | "$FM" clip set
  [ "$(cat "$FAKE_STATE/clip")" = "$payload" ]
  run "$FM" clip get
  [ "$status" -eq 0 ]
  [ "$output" = "$payload" ]
}

@test "clip never talks to ssh" {
  printf 'x' | "$FM" clip set
  "$FM" clip get >/dev/null
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "clip usage errors are exit 2" {
  run "$FM" clip
  [ "$status" -eq 2 ]
  run "$FM" clip bogus
  [ "$status" -eq 2 ]
  run "$FM" clip get extra
  [ "$status" -eq 2 ]
  run "$FM" clip set a b
  [ "$status" -eq 2 ]
}

@test "clip without the Termux:API commands is exit 5 with the manual hint" {
  hide_fixture termux-clipboard-get termux-clipboard-set
  run "$FM" clip get
  [ "$status" -eq 5 ]
  [[ $output == *"Termux:API"* && $output == *"manual"* ]]
}

@test "clip reports a Termux:API timeout and a command failure" {
  FAKE_TIMEOUT=1 run "$FM" clip get
  [ "$status" -eq 5 ]
  [[ $output == *"did not answer"* ]]
  FAKE_CLIP_FAIL=1 run "$FM" clip get
  [ "$status" -eq 1 ]
}

# --- static safety tripwires --------------------------------------------------

@test "source never evals, sources config, or issues lifecycle/forwarding commands" {
  files=("$REPO/bin/fm" "$REPO/lib/fm-common.sh" "$REPO"/libexec/fm-*)
  refute grep -nE '\beval\b' "${files[@]}"
  refute grep -nE '^[[:space:]]*(\.|source)[[:space:]]+"?[$](fm_cfg|FM_CONFIG)' "${files[@]}"
  refute grep -nE 'session (stop|delete)|server (stop|reload)|workspace|worktree|herdr (agent|pane|tab)|machine (add|reconnect)|--remote|systemctl|sshd|authorized_keys|ssh-keygen|ssh-copy-id' "${files[@]}"
  refute grep -nE '(^|[[:space:]])-([RDWN]|L[[:space:]]*[0-9])' "${files[@]}"
}

@test "the only remote verbs in source are session list and session attach" {
  run grep -rnE '^[^#]*fm_ssh (tty|notty)' "$REPO/lib" "$REPO/libexec"
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 2 ]
  [[ $output == *'notty "$FM_HERDR_BIN" session list --json'* ]]
  [[ $output == *'tty "$FM_HERDR_BIN" session attach "$FM_SESSION"'* ]]
}
