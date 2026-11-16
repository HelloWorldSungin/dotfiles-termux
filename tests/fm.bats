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
  [[ $output == *profile* && $output == *shortcut* && $output == *"7 name collision or local change refused"* ]]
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
  for pair in FM_HOST= FM_SESSION= FM_HERDR_BIN= FM_CONFIG= FM_HOSTNAME= FM_SSH_USER= FM_KEY_NAME=; do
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
  [[ $line == *'|-F|none|'* ]]
  [[ $line == *'|HostName=ct110.twingate.test|'* ]]
  [[ $line == *'|-l|device|'* && $line == *"|-i|$HOME/.ssh/device-key|"* ]]
  [[ $line == *'|IdentitiesOnly=yes|'* && $line == *'|IdentityAgent=none|'* ]]
  [[ $line == *'|ClearAllForwardings=yes|'* ]]
  [[ $line == *'|ConnectTimeout=10|'* && $line == *'|ServerAliveInterval=15|'* && $line == *'|ServerAliveCountMax=3|'* ]]
  refute grep -E '[|]-(R|L|D|W|N|f|g|M|O)([|]|[0-9A-Za-z])' "$FAKE_LOG"
  refute grep -Ei 'RemoteForward|LocalForward|DynamicForward|sshd|ProxyCommand' "$FAKE_LOG"
}

@test "status rejects missing, changed and invalid route values before SSH" {
  write_config
  FM_HOST=ct2 run "$FM" status
  [ "$status" -eq 2 ]
  [ ! -s "$FAKE_LOG" ]
  for missing in FM_HOSTNAME FM_SSH_USER FM_KEY_NAME; do
    write_config
    printf '%s=\n' "$missing" >>"$FM_CONFIG"
    run "$FM" status
    [ "$status" -eq 2 ] || { echo "accepted missing $missing"; return 1; }
    [ ! -s "$FAKE_LOG" ]
  done
  write_config
  rm "$HOME/.ssh/device-key"
  run "$FM" status
  [ "$status" -eq 2 ]
  [ ! -s "$FAKE_LOG" ]
  for bad in 'FM_HOST=ct*' 'FM_HOSTNAME=*.example' 'FM_HOSTNAME=%h' 'FM_HOSTNAME=<placeholder>' 'FM_SSH_USER=device*' 'FM_KEY_NAME=../key' 'Host=ct*' 'Match=all' 'Include=~/.ssh/config'; do
    write_config
    printf '%s\n' "$bad" >>"$FM_CONFIG"
    run "$FM" status
    [ "$status" -eq 2 ] || { echo "accepted $bad"; return 1; }
    [ ! -s "$FAKE_LOG" ]
  done
  write_config
  FM_HOSTNAME=other.example run "$FM" status
  [ "$status" -eq 2 ]
  [ ! -s "$FAKE_LOG" ]
}

@test "status accepts a dotted alias matching the device route" {
  write_config
  printf 'FM_HOST=ct110.example\n' >>"$FM_CONFIG"
  FM_HOST=ct110.example run "$FM" status
  [ "$status" -eq 0 ]
  [[ $output == *"session work on ct110.example: running"* ]]
  [[ $(calls) == *'|--|ct110.example|herdr|session|list|--json' ]]
}

@test "native route options ignore general SSH wildcard settings" {
  write_config
  mkdir -p "$HOME/.ssh"
  printf 'Host *\n  HostName other.example\n  User unintended\n  IdentityFile ~/.ssh/other-key\n' >"$HOME/.ssh/config"
  general=$("$REAL_SSH_BIN" -G -F "$HOME/.ssh/config" -- ct)
  [ "$(printf '%s\n' "$general" | awk '$1 == "hostname" { print $2; exit }')" = other.example ]
  [ "$(printf '%s\n' "$general" | awk '$1 == "user" { print $2; exit }')" = unintended ]
  run "$FM" status
  [ "$status" -eq 0 ]
  native=$(cat "$FAKE_STATE/ssh-effective")
  [ "$(printf '%s\n' "$native" | awk '$1 == "host" { print $2; exit }')" = ct ]
  [ "$(printf '%s\n' "$native" | awk '$1 == "hostname" { print $2; exit }')" = ct110.twingate.test ]
  [ "$(printf '%s\n' "$native" | awk '$1 == "user" { print $2; exit }')" = device ]
  [ "$(printf '%s\n' "$native" | awk '$1 == "identityfile" { print $2; exit }')" = "$HOME/.ssh/device-key" ]
  [ "$(printf '%s\n' "$native" | awk '$1 == "identitiesonly" { print $2; exit }')" = yes ]
  [ "$(printf '%s\n' "$native" | awk '$1 == "identityagent" { print $2; exit }')" = none ]
  line=$(calls)
  [[ $line == *'|-F|none|'* && $line == *'|HostName=ct110.twingate.test|'* ]]
  [[ $line == *'|-l|device|'* && $line == *"|-i|$HOME/.ssh/device-key|"* ]]
  [[ $line == *'|IdentitiesOnly=yes|'* && $line == *'|IdentityAgent=none|'* ]]
}

@test "status refuses stopped, malformed and different-session answers" {
  write_config
  for mode in stopped garbage empty other; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode run "$FM" status
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status"; return 1; }
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
  done
  write_config
  printf 'FM_SESSION=w.rk\n' >>"$FM_CONFIG"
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

@test "status accepts phone-derived legacy discovery regardless of member order or formatting" {
  write_config
  # Derived minimal fixture from the attended Termux/DeX phone diagnosis,
  # not a byte-exact transcript. Its running default has no instance_id.
  # These first two answers differ only in name/default member ordering.
  for response in \
    '{"sessions":[{"name":"default","default":true,"running":true,"session_dir":"/home/sungin/.config/herdr","socket_path":"/home/sungin/.config/herdr/herdr.sock"}]}' \
    '{"sessions":[{"default":true,"name":"default","running":true,"session_dir":"/home/sungin/.config/herdr","socket_path":"/home/sungin/.config/herdr/herdr.sock"}]}' \
    '{
      "sessions": [ {
        "running": true,
        "socket_path": "/home/sungin/.config/herdr/herdr.sock",
        "name": "default",
        "session_dir": "/home/sungin/.config/herdr",
        "default": true
      } ]
    }'; do
    printf '%s\n' "$response" >"$FAKE_STATE/status-response.json"
    reset_fakes
    FM_SESSION=default FAKE_LIST_SCRIPT=status_fixture run "$FM" status
    [ "$status" -eq 0 ] || { echo "$response -> $status: $output"; return 1; }
    [ "$output" = 'session default on ct: running' ]
    # Exactly one read-only query, with no attachment, start or create command.
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    [[ $(calls) == *'|-T|'*'|--|ct|herdr|session|list|--json' ]]
  done
}

@test "status refuses invalid discovery and selects the configured session exactly" {
  write_config
  for response in \
    '{"sessions":[{"default":true,"name":"default","running":false},{"default":false,"name":"other","running":true}]}' \
    '{"sessions":[]}' \
    '{"sessions":[{"default":true,"name":"default2","running":true}]}' \
    '{"sessions":[{"default":true,"name":"de fault","running":true}]}' \
    '{"sessions":[{"default":true,"name":"default","running":"true"}]}' \
    '{"sessions":[{"default":"true","name":"default","running":true}]}' \
    '{"sessions":[{"name":"default","running":true}]}' \
    '{"sessions":{"default":true,"name":"default","running":true}}' \
    '{"other":[{"default":true,"name":"default","running":true}]}' \
    '[{"name":"default","default":true,"running":true}]' \
    '{"sessions":[{"name":"default","default":true,"running":true}]' \
    '{"sessions":[{"name":"default","default":true,"running":true}]} trailing' \
    '{"sessions":[{"name":"default","default":true,"running":true}]} {}' \
    'null'; do
    printf '%s\n' "$response" >"$FAKE_STATE/status-response.json"
    reset_fakes
    FM_SESSION=default FAKE_LIST_SCRIPT=status_fixture run "$FM" status
    [ "$status" -eq 3 ] || { echo "$response -> $status: $output"; return 1; }
    [[ $output == *'not running'* && $output == *'never starts or creates'* ]]
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    [[ $(calls) == *'|--|ct|herdr|session|list|--json' ]]
  done
}

@test "status needs jq locally before any SSH call" {
  write_config
  hide_system_tool jq
  run "$FM" status
  [ "$status" -eq 5 ]
  [[ $output == *'jq not found'* && $output == *'pkg install jq'* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "attach without a terminal refuses before any SSH call, whatever the session state" {
  write_config
  for mode in running stopped fail255 id; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode run "$FM" attach
    [ "$status" -eq 2 ] || { echo "mode $mode -> $status"; return 1; }
    [[ $output == *"needs fm's stdin and stdout to be a terminal"* ]]
    [ ! -s "$FAKE_LOG" ]
  done
}

@test "a running status result never licenses a launch-or-attach" {
  write_config
  FAKE_LIST_SCRIPT=running run "$FM" status
  [ "$status" -eq 0 ]
  # Without a terminal, attach stops before any further SSH; with one (see
  # tests/attach.bats) the only attach command ever sent is attach-existing.
  run "$FM" attach
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  refute grep -q '[|]ct[|]herdr$' "$FAKE_LOG"
  refute grep -q '[|]ct[|]herdr[|]session[|]attach' "$FAKE_LOG"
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
