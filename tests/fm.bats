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
  [[ $output == *"not found"* && $output == *"FM_HOST=<unset>"* && $output == *"FM_HERDR_BIN=herdr"* ]]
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
FM_HERDR_BIN=~/.local/bin/herdr
CFG
  run "$FM" config
  [ "$status" -eq 0 ]
  [[ $output == *"FM_HOST=my-host"* && $output == *"FM_SESSION=Work.1"* && $output == *"FM_HERDR_BIN=~/.local/bin/herdr"* ]]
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
  for host in '-oProxyCommand=touch$IFS'"$SANDBOX"/pwned 'ct;touch pwned' '$(touch '"$SANDBOX"'/pwned)' 'a b' '`touch x`' 'ct|x' 'ct&' '.hidden' 'user@host' ''; do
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

@test "a direct user@host environment target is rejected before SSH" {
  write_config
  FM_HOST=user@host run "$FM" status
  [ "$status" -eq 2 ]
  [[ $output == *"SSH alias"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "explicit empty overrides fail before an SSH connection" {
  write_config
  for pair in FM_HOST= FM_SESSION= FM_HERDR_BIN= FM_CONFIG=; do
    run env "$pair" "$FM" status
    [ "$status" -eq 2 ] || { echo "accepted: $pair"; return 1; }
    [ ! -s "$FAKE_LOG" ]
  done
  run env FM_HOST= "$FM" attach
  [ "$status" -eq 2 ]
  run env FM_SESSION= "$FM" attach
  [ "$status" -eq 2 ]
  run env FM_CONFIG= "$FM" config
  [ "$status" -eq 2 ]
  [[ $output == *"FM_CONFIG is empty"* ]]
  [ ! -s "$FAKE_LOG" ]
}

# --- status and attach safety boundary -----------------------------------

@test "status reports a running session using only read-only SSH" {
  write_config
  run "$FM" status
  [ "$status" -eq 0 ]
  [[ $output == *"session work on ct: running"* ]]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  line=$(calls)
  [[ $line == *'|-T|'* && $line == *'|--|ct|herdr|session|list|--json' ]]
  [[ $line == *"|-F|$HOME/.config/fm/ssh_config|"* ]]
  [[ $line == *'|HostName=ct110.twingate.test|'* ]]
  [[ $line == *'|ClearAllForwardings=yes|'* ]]
  [[ $line == *'|ConnectTimeout=10|'* && $line == *'|ServerAliveInterval=15|'* && $line == *'|ServerAliveCountMax=3|'* ]]
  refute grep -E '[|]-(R|L|D|W|N|f|g|M|O)([|]|[0-9A-Za-z])' "$FAKE_LOG"
  refute grep -Ei 'RemoteForward|LocalForward|DynamicForward|sshd|ProxyCommand' "$FAKE_LOG"
}

@test "status refuses an unknown or incomplete SSH alias before connection" {
  write_config
  FM_HOST=ct110.example run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
  printf 'FM_HOST=unknown\nFM_SESSION=work\n' >"$FM_CONFIG"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
  write_config
  rm "$HOME/.config/fm/ssh_config"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
  printf 'Host *\n  HostName ct110.twingate.test\n' >"$HOME/.config/fm/ssh_config"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
  printf 'Host ct\n  User device\n' >"$HOME/.config/fm/ssh_config"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
  printf 'Host ct\n  HostName %%h\n' >"$HOME/.config/fm/ssh_config"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
  printf 'Host ct\n  HostName <twingate-resource-address>\n' >"$HOME/.config/fm/ssh_config"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
}

@test "status accepts a dotted explicit alias through the device SSH config" {
  write_config
  printf 'Host ct110.example\n  HostName ct110.twingate.test\n  User device\n' >"$HOME/.config/fm/ssh_config"
  FM_HOST=ct110.example run "$FM" status
  [ "$status" -eq 0 ]
  [[ $output == *"session work on ct110.example: running"* ]]
  [[ $(calls) == *"|-F|$HOME/.config/fm/ssh_config|"*'|--|ct110.example|herdr|session|list|--json' ]]
}

@test "XDG_CONFIG_HOME selects the dedicated route file" {
  write_config
  mkdir -p "$SANDBOX/xdg/fm"
  cp "$HOME/.config/fm/ssh_config" "$SANDBOX/xdg/fm/ssh_config"
  XDG_CONFIG_HOME=$SANDBOX/xdg run "$FM" status
  [ "$status" -eq 0 ]
  [[ $(calls) == *"|-F|$SANDBOX/xdg/fm/ssh_config|"* ]]
}

@test "dedicated route ignores general SSH wildcard settings" {
  write_config
  mkdir -p "$HOME/.ssh"
  printf 'Host *\n  HostName other.example\n  User unintended\n' >"$HOME/.ssh/config"
  general_host=$("$REAL_SSH_BIN" -G -F "$HOME/.ssh/config" -o CanonicalizeHostname=no -- ct | awk '$1 == "hostname" { print $2; exit }')
  dedicated_host=$("$REAL_SSH_BIN" -G -F "$HOME/.config/fm/ssh_config" -o CanonicalizeHostname=no -- ct | awk '$1 == "hostname" { print $2; exit }')
  [ "$general_host" = other.example ]
  [ "$dedicated_host" = ct110.twingate.test ]
  run "$FM" status
  [ "$status" -eq 0 ]
  [[ $(calls) == *'|HostName=ct110.twingate.test|'* ]]
  [[ $(calls) == *"|-F|$HOME/.config/fm/ssh_config|"* ]]
}

@test "a wildcard before the dedicated alias cannot redirect status" {
  write_config
  printf 'Host *\n  HostName other.example\nHost ct\n  HostName ct110.twingate.test\n' >"$HOME/.config/fm/ssh_config"
  resolved=$("$REAL_SSH_BIN" -G -F "$HOME/.config/fm/ssh_config" -o CanonicalizeHostname=no -- ct | awk '$1 == "hostname" { print $2; exit }')
  [ "$resolved" = other.example ]
  run "$FM" status
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 0 ]
}

@test "status refuses stopped, malformed and different-session answers" {
  write_config
  for mode in stopped garbage empty other; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode run "$FM" status
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status"; return 1; }
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
  done
  printf 'FM_HOST=ct\nFM_SESSION=w.rk\n' >"$FM_CONFIG"
  FAKE_SESSION=wXrk run "$FM" status
  [ "$status" -eq 3 ]
}

@test "status distinguishes missing remote herdr from SSH transport failure" {
  write_config
  FAKE_LIST_SCRIPT=fail127 run "$FM" status
  [ "$status" -eq 3 ]
  FAKE_LIST_SCRIPT=fail255 run "$FM" status
  [ "$status" -eq 4 ]
  [ "$(count_calls '^ssh[|]')" -eq 2 ]
}

@test "status sends the configured Herdr path as one remote word" {
  write_config 'FM_HERDR_BIN=~/.local/bin/herdr
'
  run "$FM" status
  [ "$status" -eq 0 ]
  [[ $(calls) == *'|--|ct|~/.local/bin/herdr|session|list|--json' ]]
}

@test "status recognizes the configured default session" {
  write_config
  FM_SESSION=default FAKE_SESSION=default run "$FM" status
  [ "$status" -eq 0 ]
  [[ $output == *"session default on ct: running"* ]]
}

@test "attach reports unsupported capability without contacting SSH for any session state" {
  write_config
  for mode in running stopped fail255; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode run "$FM" attach
    [ "$status" -eq 6 ] || { echo "mode $mode -> $status"; return 1; }
    [[ $output == *"atomic attach-only"* && $output == *"could start a session"* ]]
    [ ! -s "$FAKE_LOG" ]
  done
}

@test "a running status result never licenses a later launch-or-attach" {
  write_config
  FAKE_LIST_SCRIPT=running run "$FM" status
  [ "$status" -eq 0 ]
  run "$FM" attach
  [ "$status" -eq 6 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
}

@test "extra arguments to attach, status, config are usage errors" {
  write_config
  for sub in attach status config; do
    run "$FM" "$sub" extra
    [ "$status" -eq 2 ]
  done
  [ ! -s "$FAKE_LOG" ]
}

@test "missing local command reports exit 5" {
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
