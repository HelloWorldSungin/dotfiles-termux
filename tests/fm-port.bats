#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # hostile and literal test strings are deliberately unexpanded
load helpers

setup() {
  setup_sandbox
}

teardown() {
  if [ -f "$FAKE_STATE/peer" ]; then
    python3 "$FM_PEER" exit "$FAKE_STATE/peer" >/dev/null 2>&1 || true
  fi
}

# The fm-owned tunnel state root for this sandbox HOME.
state_root() { printf '%s/fm/ports' "$XDG_STATE_HOME"; }
# Lines of the fake ssh log for a kind of call: start, check, exit.
start_calls() { grep -E '\|-f\|' "$FAKE_LOG" || true; }
check_calls() { grep -E '\|-O\|check\|' "$FAKE_LOG" || true; }
shorten_socket_path() { cd "$SANDBOX" || return; }
short_tmpdir_for_socket_limit() { mktemp -d "$BATS_RUN_TMPDIR/n.XXX"; }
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
  path_without_ssh=$SANDBOX/path-without-ssh
  mkdir -p "$path_without_ssh"
  for tool in sh dirname cat printf sed grep rm mv mkdir readlink touch sleep rmdir tr wc; do
    ln -s "$(command -v "$tool")" "$path_without_ssh/$tool"
  done
  ssh_visible=$(env PATH="$path_without_ssh" sh -c 'command -v ssh') || true
  [ -z "$ssh_visible" ] || { echo "sandbox leak: a real ssh is reachable: $ssh_visible"; return 1; }
  run env PATH="$path_without_ssh" "$FM" port add lavish 7431 7431
  [ "$status" -eq 5 ]
  [[ $output == *"ssh not found"* ]]
  "$FM" port add lavish 7431 7431
  rm "$FIXTURES/ssh"
  run env PATH="$path_without_ssh" "$FM" port delete lavish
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
  [ -e "$root/lavish/c" ]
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
  [[ $line == *"|-S|$root/lavish/c|"* ]]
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
  [[ $check == 'ssh|-F|none|-T|-o|ProxyCommand=false|-S|'"$root"'/lavish/c|-O|check|--|ct' ]]
  "$FM" port delete lavish
  ex=$(exit_calls)
  [[ $ex == 'ssh|-F|none|-T|-o|ProxyCommand=false|-S|'"$root"'/lavish/c|-O|exit|--|ct' ]]
  refute grep -E '[|](herdr|session|list)[|]' "$FAKE_LOG"
}

# --- add: idempotence, conflicts, failures -----------------------------------

@test "add refuses unverifiable reuse even with the same ports" {
  write_config
  "$FM" port add lavish 7431 7431
  reset_fakes
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"original route cannot be verified"* ]]
  [[ $output == *"fm port delete lavish first"* ]]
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

@test "a start whose master does not answer preserves recovery state" {
  write_config
  FAKE_PORT_DOWN=1 run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"did not answer after start"* ]]
  [ -d "$(state_root)/lavish" ]
}

@test "a master answering in an unrecognized form is never adopted" {
  write_config
  FAKE_MASTER_PID=notapid run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"unrecognized form"* ]]
  [ -d "$(state_root)/lavish" ]
}

@test "a state directory that cannot be created is exit 1, before ssh" {
  write_config
  mkdir -p "$XDG_STATE_HOME/fm"
  : >"$XDG_STATE_HOME/fm/ports"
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
  rm "$(state_root)/board/c"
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
  [ "$(check_calls | wc -l)" -eq 3 ]
  [ ! -e "$(state_root)/lavish/c" ]
  [ ! -d "$(state_root)/lavish" ]
  "$FM" port list
}

@test "delete of stale state (socket gone or master dead) needs no kill" {
  write_config
  "$FM" port add lavish 7431 7431
  rm "$(state_root)/lavish/c"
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
  [ -e "$(state_root)/lavish/c" ]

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
  rm "$(state_root)/lavish/c"
  reset_fakes
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [[ $output == *"tunnel lavish: http://127.0.0.1:7431"* ]]
  [ "$(start_calls | wc -l)" -eq 1 ]
  [ -e "$(state_root)/lavish/c" ]
  [ "$(cat "$(state_root)/lavish/pid")" = 4242 ]
}

# --- renew --------------------------------------------------------------------

@test "renew reconnects only down tunnels and leaves running ones alone" {
  write_config
  "$FM" port add lavish 7431 7431
  "$FM" port add board 9000 9001
  rm "$(state_root)/board/c"
  reset_fakes
  run "$FM" port renew
  [ "$status" -eq 0 ]
  [[ $output == *"tunnel lavish: already running (pid 4242)"* ]]
  [[ $output == *"tunnel board: http://127.0.0.1:9000 -> ct loopback:9001 (running, pid 4242)"* ]]
  [ "$(start_calls | wc -l)" -eq 1 ]
  [[ $(start_calls) == *"|-L|127.0.0.1:9000:127.0.0.1:9001|"* ]]
  [ -z "$(exit_calls)" ]
  [ "$(cat "$(state_root)/board/pid")" = 4242 ]
  run "$FM" port list
  [[ $output == *"board  127.0.0.1:9000 -> ct loopback:9001  running"* ]]
}

@test "renew with no tunnels needs no config or ssh; extra arguments are usage errors" {
  run "$FM" port renew
  [ "$status" -eq 0 ]
  [[ $output == "no tunnels to renew" ]]
  [ ! -s "$FAKE_LOG" ]
  run "$FM" port renew lavish
  [ "$status" -eq 2 ]
  run "$FM" port help
  [[ $output == *"fm port renew"* ]]
}

@test "renew keeps going after a failed start and reports the first failure" {
  write_config
  "$FM" port add aaa 7431 7431
  "$FM" port add bbb 9000 9000
  rm "$(state_root)/aaa/c" "$(state_root)/bbb/c"
  reset_fakes
  FAKE_PORT_START=fail255 run "$FM" port renew
  [ "$status" -eq 4 ]
  [ "$(start_calls | wc -l)" -eq 2 ]
  [[ $output == *"could not establish the tunnel to ct"* ]]
  [[ $output == *"tunnel aaa kept as down, fm port renew retries"* ]]
  [ -f "$(state_root)/aaa/def" ] && [ -f "$(state_root)/bbb/def" ]
  # lock was released by the parent, not by a failed subshell
  [ ! -e "$(state_root)/.lock" ] || { echo "the failed renew kept its lock"; return 1; }
  run "$FM" port renew
  [ "$status" -eq 0 ]
  [ "$(start_calls | wc -l)" -eq 4 ]
}

@test "renew never touches unrecognized masters or tunnels saved for another alias" {
  write_config
  "$FM" port add lavish 7431 7431
  "$FM" port add board 9000 9000
  rm "$(state_root)/board/c"
  printf 'local=9000\nremote=9000\nalias=other\n' >"$(state_root)/board/def"
  reset_fakes
  FAKE_MASTER_PID=notapid run "$FM" port renew
  [ "$status" -eq 1 ]
  [[ $output == *"tunnel lavish: master answered in an unrecognized form; not touched"* ]]
  [[ $output == *"tunnel board: saved for other but the current route is ct"* ]]
  [ -z "$(start_calls)" ]
  [ -z "$(exit_calls)" ]
  [ -d "$(state_root)/board" ]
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
  # Relative to the sandbox so the control socket fits the 90-byte limit even
  # under a long temporary root such as Termux's $PREFIX/tmp.
  shorten_socket_path
  export XDG_STATE_HOME="state with space"
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 0 ]
  [ -e "$XDG_STATE_HOME/fm/ports/lavish/c" ]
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
  reset_fakes
  # Use the attach suite's PTY runner; -e propagates fm's exit status.
  FAKE_LIST_SCRIPT=running run script -q -e -c '"$FM" attach' /dev/null
  [ "$status" -eq 6 ]
  [[ $output == *"publishes no instance id"* ]]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [[ $(calls) == *'|-T|'* ]]
  [[ $(calls) == *'|--|ct|herdr|session|list|--json' ]]
  [ ! -d "$(state_root)" ]
}

@test "saved aliases follow the FM_HOST grammar across all readers" {
  export FAKE_PORT_PEER=1
  for alias in CT110 ct.home ct_host a-very-long-fixture-host-alias-over-32-characters; do
    write_config "FM_HOST=$alias"
    "$FM" port add lavish 7431 7431
    run "$FM" port list
    [ "$status" -eq 0 ]
    [[ $output == *"$alias loopback:7431  running"* ]]
    run "$FM" port add board 7431 9000
    [ "$status" -eq 1 ]
    [[ $output == *"already tunneled by lavish"* ]]
    run "$FM" port add lavish 7431 7431
    [ "$status" -eq 1 ]
    [[ $output == *"fm port delete lavish first"* ]]
    "$FM" port delete lavish
  done
}

@test "route changes cannot silently reuse the original connection" {
  export FAKE_PORT_PEER=1
  write_config
  "$FM" port add lavish 7431 7431
  original=$(cat "$(state_root)/lavish/def")
  for change in 'FM_HOST=CT110' 'FM_HOSTNAME=other.twingate.test' \
    'FM_SSH_USER=other-device' 'FM_KEY_NAME=other-key'; do
    : >"$HOME/.ssh/other-key"
    write_config "$change"
    reset_fakes
    run "$FM" port add lavish 7431 7431
    [ "$status" -eq 1 ]
    [[ $output == *"original route cannot be verified"* ]]
    [[ $output != *"already running:"* ]]
    [ -z "$(start_calls)" ]
    [ -z "$(exit_calls)" ]
    [ "$(cat "$(state_root)/lavish/def")" = "$original" ]
  done
  "$FM" port delete lavish
  "$FM" port add lavish 7431 7431
  [[ $(start_calls) == *"|-i|$HOME/.ssh/other-key|"* ]]
}

@test "unknown startup status preserves a live peer and its control state" {
  write_config
  export FAKE_PORT_PEER=1
  FAKE_MASTER_PID=notapid run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"unrecognized form; state kept"* ]]
  [ -e "$(state_root)/lavish/c" ]
  python3 "$FM_PEER" check "$FAKE_STATE/peer"
  [ -z "$(exit_calls)" ]
  run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  [[ $output == *"recorded <none>"* ]]
  python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "protocol failure keeps state across add list and delete" {
  write_config
  export FAKE_PORT_PEER=1
  "$FM" port add lavish 7431 7431
  export FAKE_PORT_CHECK_FAIL=1
  run "$FM" port list
  [[ $output == *unknown* ]]
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  [ -e "$(state_root)/lavish/c" ]
  [ -f "$(state_root)/lavish/pid" ]
  python3 "$FM_PEER" check "$FAKE_STATE/peer"
  [ "$(cat "$FAKE_LOG.mux")" = "$(printf 'blocked|check|ct\nblocked|check|ct\nblocked|check|ct')" ]
  unset FAKE_PORT_CHECK_FAIL
  "$FM" port delete lavish
  refute python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "failed pid recording stops the verified peer before deleting state" {
  write_config
  export FAKE_PORT_PEER=1
  FAKE_PID_WRITE_FAIL=1 run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"master stopped and state removed"* ]]
  [ ! -d "$(state_root)/lavish" ]
  refute python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "failed pid recording preserves state when the verified peer cannot stop" {
  write_config
  export FAKE_PORT_PEER=1
  FAKE_PID_WRITE_FAIL=1 FAKE_PORT_EXIT=fail run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"cleanup uncertain, state kept"* ]]
  [ -e "$(state_root)/lavish/c" ]
  python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "delete keeps recovery state for failed unknown and ineffective exits" {
  write_config
  export FAKE_PORT_PEER=1
  "$FM" port add lavish 7431 7431
  for outcome in fail unknown live; do
    FAKE_PORT_EXIT=$outcome run "$FM" port delete lavish
    [ "$status" -eq 1 ]
    [[ $output == *"state kept"* ]]
    [ -e "$(state_root)/lavish/c" ]
    [ -f "$(state_root)/lavish/pid" ]
    python3 "$FM_PEER" check "$FAKE_STATE/peer"
    rm -f "$FAKE_STATE/check-unknown"
  done
  "$FM" port delete lavish
  refute python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "concurrent adds and deletes cannot touch an in-progress transaction" {
  export FAKE_PORT_PEER=1
  write_config
  pause=$SANDBOX/pause
  mkdir "$pause"
  FAKE_PORT_PAUSE=$pause "$FM" port add lavish 7431 7431 >"$SANDBOX/first.out" 2>&1 &
  first=$!
  for ((attempt=0; attempt<200; attempt++)); do
    [ ! -e "$pause/entered" ] || break
    sleep 0.01
  done
  [ -e "$pause/entered" ]
  for operation in 'add lavish 7431 7431' 'add board 7431 7431' 'delete lavish'; do
    # shellcheck disable=SC2086
    run "$FM" port $operation
    [ "$status" -eq 1 ]
    [[ $output == *"another port transaction holds"* ]]
    [ -f "$(state_root)/lavish/def" ]
    [ -d "$(state_root)/.lock" ]
  done
  : >"$pause/release"
  wait "$first"
  [ "$(start_calls | wc -l)" -eq 1 ]
  [ -e "$(state_root)/lavish/c" ]
  [ -f "$(state_root)/lavish/pid" ]
  [ ! -e "$(state_root)/.lock" ]
  "$FM" port delete lavish
}

@test "sandbox setup overrides an externally supplied XDG root" {
  sentinel=$SANDBOX/external-state
  mkdir "$sentinel"
  printf 'untouched\n' >"$sentinel/marker"
  (
    export XDG_STATE_HOME=$sentinel
    # A short nested root (bats removes it): the nested sandbox's own state
    # path must fit the socket limit under a long temporary root (Termux).
    BATS_TEST_TMPDIR=$(short_tmpdir_for_socket_limit) || exit
    export BATS_TEST_TMPDIR
    setup_sandbox || exit
    write_config
    "$FM" port add lavish 7431 7431 || exit
    "$FM" port list || exit
    "$FM" port delete lavish
  )
  [ "$(cat "$sentinel/marker")" = untouched ]
  [ "$(ls -A "$sentinel")" = marker ]
}

@test "maximum permitted name fits the normal Termux home layout" {
  cd "$SANDBOX"
  export HOME=./data/data/com.termux/files/home
  unset XDG_STATE_HOME
  write_config
  name=abcdefghijklmnopqrstuvwxyz012345
  run "$FM" port add "$name" 7431 7431
  [ "$status" -eq 0 ]
  [ -e "$HOME/.local/state/fm/ports/$name/c" ]
  "$FM" port delete "$name"
}

@test "socket byte limit reserves the OpenSSH suffix before transport" {
  write_config
  for bytes in 90 91; do
    export XDG_STATE_HOME
    XDG_STATE_HOME=$(python3 - "$SANDBOX" "$REPO" "$bytes" <<'PY'
import sys
base = sys.argv[1].removeprefix(sys.argv[2] + "/") + "/"
end = "/fm/ports/lavish/c"
print(base + "x" * (int(sys.argv[3]) - len((base + end).encode())))
PY
)
    reset_fakes
    run "$FM" port add lavish 7431 7431
    if [ "$bytes" -eq 90 ]; then
      [ "$status" -eq 0 ]
      python3 - "$(state_root)/lavish/c.0123456789abcdef" <<'PY'
import socket
import sys
from pathlib import Path
with socket.socket(socket.AF_UNIX) as listener:
    listener.bind(sys.argv[1])
Path(sys.argv[1]).unlink()
PY
      "$FM" port delete lavish
    else
      [ "$status" -eq 2 ]
      [[ $output == *"control socket path is too long"* ]]
      [ ! -s "$FAKE_LOG" ]
      [ ! -d "$(state_root)/lavish" ]
    fi
  done
}

@test "socket length validation counts multibyte paths in bytes" {
  write_config
  XDG_STATE_HOME="${SANDBOX#"$REPO"/}/$(printf 'é%.0s' {1..40})"
  export XDG_STATE_HOME
  run "$FM" port add lavish 7431 7431
  [ "$status" -eq 2 ]
  [[ $output == *"control socket path is too long"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "a delete owns its transaction until the peer has stopped" {
  write_config
  export FAKE_PORT_PEER=1
  "$FM" port add lavish 7431 7431
  pause=$SANDBOX/pause
  mkdir "$pause"
  FAKE_PORT_PAUSE=$pause "$FM" port delete lavish >"$SANDBOX/delete.out" 2>&1 &
  deleting=$!
  for ((attempt=0; attempt<200; attempt++)); do
    [ ! -e "$pause/entered" ] || break
    sleep 0.01
  done
  [ -e "$pause/entered" ]
  for operation in 'add lavish 7431 7431' 'delete lavish'; do
    # shellcheck disable=SC2086
    run "$FM" port $operation
    [ "$status" -eq 1 ]
    [[ $output == *"another port transaction holds"* ]]
    [ -f "$(state_root)/lavish/pid" ]
    python3 "$FM_PEER" check "$FAKE_STATE/peer"
  done
  : >"$pause/release"
  wait "$deleting"
  [ ! -d "$(state_root)/lavish" ]
  refute python3 "$FM_PEER" check "$FAKE_STATE/peer"
  "$FM" port add lavish 7431 7431
  "$FM" port delete lavish
}

@test "OpenSSH control path expansions are refused before transport" {
  write_config
  for path in "${SANDBOX#"$REPO"/}/%h" '~fixture-state'; do
    for operation in 'add lavish 7431 7431' list 'delete lavish'; do
      # shellcheck disable=SC2086
      XDG_STATE_HOME=$path run "$FM" port $operation
      [ "$status" -eq 2 ]
      [[ $output == *"cannot contain OpenSSH path expansions"* ]]
      [ ! -s "$FAKE_LOG" ]
    done
  done
}

@test "environment expansion paths cannot inspect adopt or stop another tunnel" {
  write_config
  export FAKE_PORT_PEER=1 FM_STATE=owned
  # Relative to the sandbox so the socket fits under a long temporary root.
  shorten_socket_path
  route_base=r
  export XDG_STATE_HOME=$route_base/owned/.local/state
  "$FM" port add lavish 7431 7431
  original_pid=$(cat "$(state_root)/lavish/pid")
  bad_home=$route_base/'${FM_STATE}'
  bad_root=$bad_home/.local/state
  bad_dir=$bad_root/fm/ports/lavish
  mkdir -p "$bad_dir" "$bad_home/.ssh"
  : >"$bad_home/.ssh/device-key"
  run ssh -F none -T -S "$bad_dir/c" -O check -- ct
  [ "$status" -eq 0 ]
  [[ $output == *"Master running (pid=$original_pid)"* ]]
  cp "$(state_root)/lavish/def" "$(state_root)/lavish/pid" "$(state_root)/lavish/c" "$bad_dir/"
  before=$(cksum "$bad_dir/def" "$bad_dir/pid" "$bad_dir/c")
  reset_fakes
  for representation in xdg home; do
    for operation in 'add lavish 7431 7431' list 'delete lavish'; do
      if [ "$representation" = xdg ]; then
        # shellcheck disable=SC2086
        run env XDG_STATE_HOME="$bad_root" "$FM" port $operation
      else
        # shellcheck disable=SC2086
        run env -u XDG_STATE_HOME HOME="$bad_home" "$FM" port $operation
      fi
      [ "$status" -eq 2 ]
      [[ $output == *"cannot contain OpenSSH path expansions"* ]]
      [ ! -s "$FAKE_LOG" ]
      [ "$(python3 "$FM_PEER" check "$FAKE_STATE/peer")" = "$original_pid" ]
      [ "$(cksum "$bad_dir/def" "$bad_dir/pid" "$bad_dir/c")" = "$before" ]
      [ ! -e "$bad_root/fm/ports/.lock" ]
    done
  done
  "$FM" port delete lavish
}

@test "directory scans ignore names outside the tunnel-name grammar" {
  write_config
  export FAKE_PORT_PEER=1 FM_STATE=lavish
  "$FM" port add lavish 7431 7431
  root=$(state_root)
  for name in '${FM_STATE}' '%h' '~fixture'; do
    cp -r "$root/lavish" "$root/$name"
  done
  reset_fakes
  run "$FM" port list
  [ "$status" -eq 0 ]
  [ "$(check_calls | wc -l)" -eq 1 ]
  [[ $output == lavish* ]]
  run "$FM" port add board 7431 9000
  [ "$status" -eq 1 ]
  [[ $output == *"already tunneled by lavish"* ]]
  [ "$(check_calls | wc -l)" -eq 2 ]
  "$FM" port delete lavish
}

@test "peer readiness record is absent until its complete port is published" {
  write_config
  export FAKE_PORT_PEER=1
  barrier=$SANDBOX/barrier
  mkdir "$barrier"
  cat >"$barrier/sitecustomize.py" <<'PY'
import os
from pathlib import Path
import time

original_write = Path.write_text
barrier = Path(os.environ["PORT_PEER_WRITE_BARRIER"])


def delayed_write(path, data, *args, **kwargs):
    path.touch()
    (barrier / "paused").touch()
    for _ in range(150):
        if (barrier / "release").exists():
            return original_write(path, data, *args, **kwargs)
        time.sleep(0.01)
    raise TimeoutError("test did not release the record writer")


Path.write_text = delayed_write
PY
  PYTHONPATH=$barrier PORT_PEER_WRITE_BARRIER=$barrier \
    "$FM" port add lavish 7431 7431 >"$SANDBOX/start.out" 2>&1 &
  starting=$!
  for ((attempt=0; attempt<100; attempt++)); do
    [ ! -e "$barrier/paused" ] || break
    sleep 0.01
  done
  published_early=0
  [ ! -e "$FAKE_STATE/peer" ] || published_early=1
  : >"$barrier/release"
  wait "$starting"
  [ -e "$barrier/paused" ]
  [ "$published_early" -eq 0 ]
  [ "$(python3 "$FM_PEER" check "$FAKE_STATE/peer")" = "$(cat "$(state_root)/lavish/pid")" ]
  "$FM" port delete lavish
  refute python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "exit handshake failure blocks fallback and preserves the owned tunnel" {
  write_config
  export FAKE_PORT_PEER=1
  "$FM" port add lavish 7431 7431
  peer_pid=$(cat "$(state_root)/lavish/pid")
  FAKE_PORT_EXIT=handshake run "$FM" port delete lavish
  [ "$status" -eq 1 ]
  [[ $output == *"state kept"* ]]
  [ "$(cat "$FAKE_LOG.mux")" = 'blocked|exit|ct' ]
  [ -e "$(state_root)/lavish/c" ]
  [ "$(cat "$(state_root)/lavish/pid")" = "$peer_pid" ]
  [ "$(python3 "$FM_PEER" check "$FAKE_STATE/peer")" = "$peer_pid" ]
  "$FM" port delete lavish
  refute python3 "$FM_PEER" check "$FAKE_STATE/peer"
}

@test "startup check handshake failure blocks fallback and preserves recovery state" {
  write_config
  export FAKE_PORT_PEER=1
  FAKE_PORT_CHECK_FAIL=1 run "$FM" port add lavish 7431 7431
  [ "$status" -eq 1 ]
  [[ $output == *"state kept"* ]]
  [ "$(cat "$FAKE_LOG.mux")" = 'blocked|check|ct' ]
  [ -e "$(state_root)/lavish/c" ]
  [ -f "$(state_root)/lavish/def" ]
  [ ! -e "$(state_root)/lavish/pid" ]
  python3 "$FM_PEER" check "$FAKE_STATE/peer"
  [ -z "$(exit_calls)" ]
}
