#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # hostile and literal test strings are deliberately unexpanded
load helpers

setup() {
  setup_sandbox
}

# The fm-owned tunnel state root for this sandbox HOME.
state_root() { printf '%s/.local/state/fm/ports' "$HOME"; }
# Lines of the fake ssh log for a kind of call: start, check, exit.
start_calls() { grep -E '\|-f\|' "$FAKE_LOG" || true; }
check_calls() { grep -E '\|-O\|check\|' "$FAKE_LOG" || true; }
exit_calls() { grep -E '\|-O\|exit\|' "$FAKE_LOG" || true; }

# --- dispatcher and usage -------------------------------------------------

@test "port without a subcommand prints usage and exits 2" {
  run "$FM" port
  [ "$status" -eq 2 ]
  [[ $output == *"usage: fm port"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "port help prints usage and exits 0; unknown subcommands are refused" {
  run "$FM" port help
  [ "$status" -eq 0 ]
  [[ $output == *"fm port add NAME LOCAL_PORT REMOTE_PORT"* ]]
  run "$FM" port bogus
  [ "$status" -eq 2 ]
  [[ $output == *"unknown port subcommand 'bogus'"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "fm help lists port" {
  run "$FM" help
  [ "$status" -eq 0 ]
  [[ $output == *port* ]]
}

@test "wrong argument counts are usage errors before anything runs" {
  write_config
  for args in "add" "add lavish" "add lavish 7431" "add lavish 7431 7431 extra" \
    "list extra" "delete" "delete lavish extra"; do
    # shellcheck disable=SC2086 # each word is meant to be a separate argument
    run "$FM" port $args
    [ "$status" -eq 2 ] || { echo "accepted: port $args"; return 1; }
    [ ! -s "$FAKE_LOG" ]
    [ ! -d "$(state_root)" ]
  done
}

# --- input validation -------------------------------------------------------

@test "bad names and ports are refused before ssh and before any state exists" {
  write_config
  for name in '' 'A' 'Lavish' '-x' '.x' 'a/b' 'a b' 'a.b' 'a;b' '$x' "$(printf 'a%.0s' $(seq 33))"; do
    run "$FM" port add "$name" 7431 7431
    [ "$status" -eq 2 ] || { echo "accepted name: '$name'"; return 1; }
  done
  for port in '' '0' '00' '07' '65536' '99999' '-1' '+80' 'abc' '8080x' ' 8080' '8080 ' '0x50' '8_080' '80,80' '80.0'; do
    run "$FM" port add lavish "$port" 7431
    [ "$status" -eq 2 ] || { echo "accepted local port: '$port'"; return 1; }
    run "$FM" port add lavish 7431 "$port"
    [ "$status" -eq 2 ] || { echo "accepted remote port: '$port'"; return 1; }
    run "$FM" port delete "$port"
    [ "$status" -eq 2 ]
  done
  [ "$(count_calls '^ssh')" -eq 0 ]
  [ ! -d "$(state_root)" ]
}

@test "add without configuration or route fails before ssh" {
  export FM_CONFIG=$SANDBOX/missing.conf
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 2 ]
  [[ $output == *FM_HOST* ]]
  write_config
  FM_HOST=ct2 run "$FM" port add lavish 7431 7431
  [ "$status" -eq 2 ]
  write_config
  rm "$HOME/.ssh/device-key"
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 2 ]
  [ ! -s "$FAKE_LOG" ]
  [ ! -d "$(state_root)" ]
}

@test "add and delete without ssh installed report exit 5" {
  write_config
  # A PATH holding the ordinary utilities but no ssh anywhere. Removing the
  # fixture alone is not enough: the real /usr/bin/ssh must never be reached.
  nopath=$SANDBOX/nopath
  mkdir -p "$nopath"
  for tool in sh dirname cat printf sed grep rm mv mkdir readlink touch sleep; do
    ln -s "$(command -v "$tool")" "$nopath/$tool"
  done
  ssh_visible=$(env PATH="$nopath" sh -c 'command -v ssh') || true
  [ -z "$ssh_visible" ]
  run env PATH="$nopath" "$FM" port add lavish 7431 7431
  [ "$status" -eq 5 ]
  [[ $output == *"ssh not found"* ]]
  "$FM" port add lavish 7431 7431
  rm "$FIXTURES/ssh"
  run env PATH="$nopath" "$FM" port delete lavish
  [ "$status" -eq 5 ]
  [ -d "$(state_root)/lavish" ]
}

@test "add works without FM_SESSION; tunnels never need the Herdr session" {
  export FM_CONFIG=$SANDBOX/fm.conf
  printf 'FM_HOST=ct\nFM_HOSTNAME=ct110.twingate.test\nFM_SSH_USER=device\nFM_KEY_NAME=device-key\n' >"$FM_CONFIG"
  mkdir -p "$HOME/.ssh"
  : >"$HOME/.ssh/device-key"
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [[ $(calls) == *'|--|ct' ]]
}

# --- add: the tunnel ssh call ------------------------------------------------

@test "add starts one loopback-only master and records its state" {
  write_config
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [[ $output == *"tunnel lavish: http://127.0.0.1:7431 -> ct loopback:7431 (running, pid 4242)"* ]]
  root=$(state_root)
  [ -f "$root/lavish/def" ]
  [ "$(cat "$root/lavish/pid")" = 4242 ]
  [ -e "$root/lavish/ctl" ]
  [ "$(printf '%s\n' "$(cat "$root/lavish/def")" | tr '\n' ' ')" = "local=7431 remote=7431 alias=ct " ]
  [ "$(start_calls | wc -l)" -eq 1 ]
  [ "$(check_calls | wc -l)" -eq 1 ]
}

@test "the start call uses the explicit route and exact loopback forward" {
  write_config
  "$FM" port add lavish 7431 7431
  root=$(state_root)
  line=$(start_calls)
  [[ $line == 'ssh|-F|none|-T|-f|-N|'* ]]
  [[ $line == *'|-o|ClearAllForwardings=no|'* ]]
  [[ $line == *'|-o|GatewayPorts=no|'* ]]
  [[ $line == *'|-o|ExitOnForwardFailure=yes|'* ]]
  [[ $line == *'|-o|CanonicalizeHostname=no|'* ]]
  [[ $line == *'|-o|ConnectTimeout=10|'* && $line == *'|-o|ServerAliveInterval=15|'* && $line == *'|-o|ServerAliveCountMax=3|'* ]]
  [[ $line == *'|HostName=ct110.twingate.test|'* ]]
  [[ $line == *'|-o|IdentitiesOnly=yes|'* && $line == *'|-o|IdentityAgent=none|'* ]]
  [[ $line == *'|-o|ControlMaster=yes|'* && $line == *'|-o|ControlPersist=yes|'* ]]
  [[ $line == *"|-S|$root/lavish/ctl|"* ]]
  [[ $line == *'|-L|127.0.0.1:7431:127.0.0.1:7431|'* ]]
  [[ $line == *'|-l|device|'* && $line == *"|-i|$HOME/.ssh/device-key|"* ]]
  [[ $line == *'|--|ct' ]] && [ "${line##*|}" = ct ]
}

@test "no fm port call ever widens, inherits or clears a forwarding" {
  write_config
  "$FM" port add lavish 7431 7431
  "$FM" port list
  "$FM" port delete lavish
  refute grep -E 'ClearAllForwardings=yes' "$FAKE_LOG"
  refute grep -E '[|]-(R|D|W|g)([|]|[0-9A-Za-z])' "$FAKE_LOG"
  refute grep -Ei 'RemoteForward|DynamicForward|GatewayPorts=yes' "$FAKE_LOG"
  # Every forward fm asks for is exactly this device's loopback to the host's.
  for fwd in $(grep -oE '[|]-L[|][^|]*[|]' "$FAKE_LOG" | tr -d '|' | tr '\n' ' '); do
    [ "$fwd" = "-L127.0.0.1:7431:127.0.0.1:7431" ]
  done
}

@test "control calls go only to fm's own socket, never to a real host" {
  write_config
  "$FM" port add lavish 7431 7431
  root=$(state_root)
  check=$(check_calls)
  [[ $check == 'ssh|-F|none|-T|-S|'"$root"'/lavish/ctl|-O|check|--|ct' ]]
  "$FM" port delete lavish
  ex=$(exit_calls)
  [[ $ex == 'ssh|-F|none|-T|-S|'"$root"'/lavish/ctl|-O|exit|--|ct' ]]
  refute grep -E '[|](herdr|session|list)[|]' "$FAKE_LOG"
}

# --- add: idempotence, conflicts, failures -----------------------------------

@test "add of a running tunnel with the same definition is idempotent" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [[ $output == *"tunnel lavish already running"* ]]
  [ "$(start_calls | wc -l)" -eq 0 ]
  [ "$(check_calls | wc -l)" -eq 1 ]
}

@test "add of a running tunnel with a different definition is refused" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  run "$FM" port add lavish 7431 8080
  [ "$status" -eq 1 ]
  [[ $output == *"fm port delete lavish first"* ]]
  [ "$(start_calls | wc -l)" -eq 0 ]
  [ "$(cat "$(state_root)/lavish/def")" = "$(printf 'local=7431\nremote=7431\nalias=ct')" ]
}

@test "a second tunnel on a live fm local port is refused without a start" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  run "$FM" port add board 7431 8080
  [ "$status" -eq 1 ]
  [[ $output == *"local port 7431 is already tunneled by lavish"* ]]
  [ "$(start_calls | wc -l)" -eq 0 ]
  [ ! -d "$(state_root)/board" ]
}

@test "a bind conflict reports exit 4, keeps the listener and cleans up state" {
  write_config
  FAKE_PORT_START=bindfail run "$FM" port add lavish 7431 7431
  [ "$status" -eq 4 ]
  [[ $output == *"already in use"* && $output == *"never takes over an existing listener"* ]]
  [ "$(start_calls | wc -l)" -eq 1 ]
  [ ! -d "$(state_root)/lavish" ]
  [ "$(count_calls '^ssh')" -eq 1 ]
}

@test "a failed start cleans up and reports exit 4" {
  write_config
  FAKE_PORT_START=fail255 run "$FM" port add lavish 7431 7431
  [ "$status" -eq 4 ]
  [[ $output == *"could not establish the tunnel to ct"* ]]
  [ ! -d "$(state_root)/lavish" ]
}

@test "a start that leaves a master which does not answer is cleaned up" {
  write_config
  FAKE_PORT_DOWN=1 run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"did not answer after start"* ]]
  [ ! -d "$(state_root)/lavish" ]
}

@test "a master answering in an unrecognized form is never adopted" {
  write_config
  FAKE_MASTER_PID=notapid run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"unrecognized form"* ]]
  [ ! -d "$(state_root)/lavish" ]
}

@test "a state directory that cannot be created is exit 1, before ssh" {
  write_config
  : >"$HOME/.local"
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"cannot create tunnel state directory"* ]]
  [ ! -s "$FAKE_LOG" ]
}

# --- list ---------------------------------------------------------------------

@test "list with no state reports no tunnels without ssh" {
  write_config
  run "$FM" port list
  [ "$status" -eq 0 ]
  [[ $output == "no tunnels" ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "list shows running, down and unrecognized tunnels separately" {
  write_config
  "$FM" port add lavish 7431 7431
  "$FM" port add board 9000 9000
  rm "$(state_root)/board/ctl"
  run "$FM" port list
  [ "$status" -eq 0 ]
  [[ $output == *"lavish  127.0.0.1:7431 -> ct loopback:7431  running (pid 4242)"* ]]
  [[ $output == *"board  127.0.0.1:9000 -> ct loopback:9000  down"* ]]
  [ "$(start_calls | wc -l)" -eq 2 ]
  FAKE_MASTER_PID=notapid run "$FM" port list
  [[ $output == *"lavish"*"unknown (master answered in an unrecognized form)"* ]]
}

@test "list reports an interrupted add as such instead of guessing" {
  write_config
  mkdir -p "$(state_root)/husk"
  run "$FM" port list
  [ "$status" -eq 0 ]
  [[ $output == *"husk  (interrupted add"* ]]
  [ ! -s "$FAKE_LOG" ]
}

# --- delete: exact-owned cleanup ----------------------------------------------

@test "delete stops a positively owned master and removes all state" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  [[ $output == *"stopped tunnel lavish: 127.0.0.1:7431 -> ct loopback:7431"* ]]
  [ "$(exit_calls | wc -l)" -eq 1 ]
  [ "$(check_calls | wc -l)" -eq 1 ]
  [ ! -e "$(state_root)/lavish/ctl" ]
  [ ! -d "$(state_root)/lavish" ]
  "$FM" port list
}

@test "delete of stale state (socket gone or master dead) needs no kill" {
  write_config
  "$FM" port add lavish 7431 7431
  rm "$(state_root)/lavish/ctl"
  reset_fakes
  run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  [[ $output == *"was not running; removed stale state"* ]]
  [ "$(exit_calls | wc -l)" -eq 0 ]
  [ ! -d "$(state_root)/lavish" ]

  "$FM" port add lavish 7431 7431
  reset_fakes
  FAKE_PORT_DOWN=1 run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  [[ $output == *"was not running; removed stale state"* ]]
  [ "$(exit_calls | wc -l)" -eq 0 ]
  [ ! -d "$(state_root)/lavish" ]
}

@test "delete refuses when the master on the socket is not positively fm's" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  FAKE_MASTER_PID=5555 run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  [[ $output == *"reports pid 5555, recorded 4242"* ]]
  [[ $output == *"nothing was touched"* ]]
  [ "$(exit_calls | wc -l)" -eq 0 ]
  [ -d "$(state_root)/lavish" ]
  [ -e "$(state_root)/lavish/ctl" ]

  rm "$(state_root)/lavish/pid"
  run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  [[ $output == *"recorded <none>"* ]]
  [ "$(exit_calls | wc -l)" -eq 0 ]
  [ -d "$(state_root)/lavish" ]
}

@test "delete refuses a master answering in an unrecognized form" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  FAKE_MASTER_PID=notapid run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  [[ $output == *"unrecognized form"* ]]
  [ "$(exit_calls | wc -l)" -eq 0 ]
  [ -d "$(state_root)/lavish" ]
}

@test "delete of an unknown tunnel is exit 2" {
  write_config
  run "$FM" port delete nosuch
  [ "$status" -eq 2 ]
  [[ $output == *"no tunnel named nosuch"* ]]
}

@test "delete removes an interrupted add's empty state without ssh" {
  write_config
  mkdir -p "$(state_root)/husk"
  run "$FM" port delete husk
  [ "$status" -eq 0 ]
  [[ $output == *"removed interrupted state for husk (nothing was running)"* ]]
  [ ! -d "$(state_root)/husk" ]
  [ ! -s "$FAKE_LOG" ]
}

@test "delete and list never need the config, the route or the key" {
  write_config
  "$FM" port add lavish 7431 7431
  rm "$FM_CONFIG"
  rm -f "$HOME/.ssh/device-key"
  run "$FM" port list
  [ "$status" -eq 0 ]
  [[ $output == *"lavish  127.0.0.1:7431 -> ct loopback:7431  running"* ]]
  run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  [[ $output == *"stopped tunnel lavish"* ]]
  [ ! -d "$(state_root)/lavish" ]
}

@test "an unreadable tunnel definition is never guessed or destroyed" {
  write_config
  "$FM" port add lavish 7431 7431
  printf 'local=9999\nalias=../evil\n' >"$(state_root)/lavish/def"
  run "$FM" port delete lavish
  [ "$status" -eq 2 ]
  [[ $output == *"unreadable"* ]]
  [ -d "$(state_root)/lavish" ]
}

# --- reconnect and cleanup model ----------------------------------------------

@test "reconnect: add over dead state re-establishes the same tunnel" {
  write_config
  "$FM" port add lavish 7431 7431
  rm "$(state_root)/lavish/ctl"
  reset_fakes
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [[ $output == *"tunnel lavish: http://127.0.0.1:7431"* ]]
  [ "$(start_calls | wc -l)" -eq 1 ]
  [ -e "$(state_root)/lavish/ctl" ]
  [ "$(cat "$(state_root)/lavish/pid")" = 4242 ]
}

@test "fm never signals or scans processes: a sentinel process and kill-family fakes stay untouched" {
  write_config
  # External kill-family tools are fakes that log and fail; the builtin kill is
  # covered by a real sentinel process whose pid the fake master reports.
  for tool in pkill pgrep killall fuser lsof; do
    printf '#!/bin/sh\necho "%s $*" >>"$FAKE_LOG.proc"\nexit 99\n' "$tool" >"$FIXTURES/$tool"
    chmod +x "$FIXTURES/$tool"
  done
  sleep 300 &
  sentinel=$!
  FAKE_MASTER_PID=$sentinel run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  FAKE_MASTER_PID=$sentinel run "$FM" port list
  [ "$status" -eq 0 ]
  # Mismatched pid: refused, sentinel untouched.
  FAKE_MASTER_PID=$((sentinel + 1)) run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  kill -0 "$sentinel"
  # Owned delete goes through the control socket only; the process named by the
  # reported pid is never signaled.
  FAKE_MASTER_PID=$sentinel run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  kill -0 "$sentinel"
  kill "$sentinel"
  wait "$sentinel" 2>/dev/null || true
  [ ! -e "$FAKE_LOG.proc" ]
}

@test "tunnel state works under a state root containing spaces" {
  write_config
  export XDG_STATE_HOME="$SANDBOX/state with space"
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [ -e "$XDG_STATE_HOME/fm/ports/lavish/ctl" ]
  run "$FM" port list
  [[ $output == *"lavish  127.0.0.1:7431 -> ct loopback:7431  running"* ]]
  run "$FM" port delete lavish
  [ "$status" -eq 0 ]
  [ ! -d "$XDG_STATE_HOME/fm/ports/lavish" ]
}

@test "status, attach and clip behavior is unchanged next to port" {
  write_config
  run "$FM" status
  [ "$status" -eq 0 ]
  [[ $output == *"session work on ct: running"* ]]
  [[ $(calls) == *'ClearAllForwardings=yes'* ]]
  run "$FM" attach
  [ "$status" -eq 6 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ ! -d "$(state_root)" ]
}
