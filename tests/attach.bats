# Attach tests: exact-instance attachment through the dedicated SSH route.
#
# Everything here runs against fakes (tests/fixtures/bin/ssh). The "herdr" on
# the other side is scripted through FAKE_LIST_SCRIPT / FAKE_ATTACH_SCRIPT and
# never a real binary; the fake exits 98 on any remote command fm is not
# allowed to send. Cases needing a terminal run fm under `script` so stdin and
# stdout are a PTY, like a real interactive session. Passing proves the CLI
# paths only: no Android, SSH, Twingate or native Herdr behavior (NOT RUN).

load helpers

setup() {
  setup_sandbox
  write_config
}

# Run fm attach with a PTY (stdin and stdout are the pseudo-terminal).
attach_with_pty() {
  command -v script >/dev/null || skip "script not installed"
  run script -q -e -c "${1:-$FM attach}" /dev/null
  [ -z "$(ls -A "$TMPDIR")" ]
}

# The single ssh call log line of an attach run, verified to be the exact
# two-phase shape: read-only discovery, then the one allowed attach command.
attach_calls_ok() {
  [ "$(count_calls '^ssh[|]')" -eq 2 ] || { echo "expected 2 ssh calls, got:"; calls; return 1; }
  list_line=$(grep -n 'session|list|--json' "$FAKE_LOG" | cut -d: -f1)
  attach_line=$(grep -n 'attach-existing' "$FAKE_LOG" | cut -d: -f1)
  if [ -z "$list_line" ] || [ -z "$attach_line" ]; then
    echo "missing call:"
    calls
    return 1
  fi
  [ "$list_line" -lt "$attach_line" ] || { echo "attach before discovery:"; calls; return 1; }
}

@test "attach refuses without a terminal before any SSH call" {
  run "$FM" attach
  [ "$status" -eq 2 ]
  [[ $output == *"needs fm's stdin and stdout to be a terminal"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "attach discovers the exact instance read-only, then attaches over a forced PTY" {
  FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
  line=$(grep 'attach-existing' "$FAKE_LOG")
  # The attach call: forced remote PTY, same dedicated route, exact words.
  [[ $line == *'|-tt|'* ]]
  [[ $line != *'|-T|'* ]]
  [[ $line == *'|-F|none|'* && $line == *'|HostName=ct110.twingate.test|'* ]]
  [[ $line == *'|-l|device|'* && $line == *"|-i|$HOME/.ssh/device-key|"* ]]
  [[ $line == *'|IdentitiesOnly=yes|'* && $line == *'|IdentityAgent=none|'* ]]
  [[ $line == *'|ClearAllForwardings=yes|'* ]]
  [[ $line == *'|--|ct|herdr|attach-existing|--session|work|--instance-id|0123456789abcdef0123456789abcdef' ]]
  # Discovery stays read-only and terminal-less.
  dline=$(grep 'session|list' "$FAKE_LOG")
  [[ $dline == *'|-T|'* ]]
  [[ $dline == *'herdr|session|list|--json'* ]]
  refute grep -E '[|]-(R|L|D|W|N|f|g|M|O)([|]|[0-9A-Za-z])' "$FAKE_LOG"
}

@test "the discovered instance id reaches the attach command unchanged" {
  FAKE_INSTANCE_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
  [[ $(grep 'attach-existing' "$FAKE_LOG") == *'--instance-id|aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' ]]
}

@test "the configured Herdr path is used for both phases" {
  printf 'FM_HERDR_BIN=~/.local/bin/herdr\n' >>"$FM_CONFIG"
  FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
  [[ $(grep 'attach-existing' "$FAKE_LOG") == *'|~/.local/bin/herdr|attach-existing|--session|work|--instance-id|0123456789abcdef0123456789abcdef' ]]
  [[ $(grep 'session|list' "$FAKE_LOG") == *'|~/.local/bin/herdr|session|list|--json' ]]
}

@test "the configured default session attaches through its published id" {
  FM_SESSION=default FAKE_SESSION=default FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
  [[ $(grep 'attach-existing' "$FAKE_LOG") == *'--session|default|--instance-id|0123456789abcdef0123456789abcdef' ]]
}

@test "a dotted session name is matched exactly and passed through" {
  printf 'FM_SESSION=wo.rk\n' >>"$FM_CONFIG"
  FM_SESSION=wo.rk FAKE_SESSION=wo.rk FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
  [[ $(grep 'attach-existing' "$FAKE_LOG") == *'--session|wo.rk|--instance-id|0123456789abcdef0123456789abcdef' ]]
}

@test "a host that publishes no instance id is refused as unsupported, without an attach call" {
  FAKE_LIST_SCRIPT=running attach_with_pty
  [ "$status" -eq 6 ]
  [[ $output == *"publishes no instance id"* ]]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [[ $(calls) == *'herdr|session|list|--json' ]]
  refute grep -q 'attach-existing' "$FAKE_LOG"
}

@test "stopped, missing, unparseable and ambiguous discovery answers refuse with exit 3" {
  for mode in stopped id_stopped other garbage empty id_malformed id_wrongtype id_dup; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode attach_with_pty
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status"; return 1; }
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    refute grep -q 'attach-existing' "$FAKE_LOG"
  done
}

# Discovery answers that are not a complete, unambiguous Herdr session list.
# The oracle is the native schema (SessionInfo in Herdr's src/session.rs and
# `herdr session list --json`, read-only at the approved source commit): one
# JSON document, {"sessions":[{name,default,running,[connection_error],
# socket_path,session_dir,[instance_id]}]}, one entry per session name, and an
# instance_id of exactly 32 lowercase hex characters. Each of these used to be
# accepted by whitespace-stripping and fragment matching; all must now refuse
# before any attach command can be sent.
@test "malformed discovery documents are refused before any attach call" {
  for mode in id_valid_if_space_stripped id_newline id_truncated id_dup_stopped id_dupkey id_dup_sessions id_dup_sessions_nonempty id_dup_container id_missing_socket_path id_wrongtype_socket_path id_missing_session_dir id_wrongtype_session_dir id_wrongtype_connection_error id_neighbor_wrongtype id_trailing id_wrongtype id_malformed garbage empty; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode attach_with_pty
    [ "$status" -eq 3 ] || { echo "mode $mode is not a session list Herdr would publish (SessionInfo in its src/session.rs), want exit 3, got $status: $output"; return 1; }
    [[ $output == *"malformed"* ]] || { echo "mode $mode did not report malformed discovery: $output"; return 1; }
    [ "$(count_calls '^ssh[|]')" -eq 1 ] || { echo "mode $mode made extra ssh calls"; calls; return 1; }
    refute grep -q 'attach-existing' "$FAKE_LOG"
  done
}

@test "a malformed discovery document is reported as malformed, not as a stopped session" {
  FAKE_LIST_SCRIPT=id_valid_if_space_stripped attach_with_pty
  [ "$status" -eq 3 ]
  [[ $output == *"malformed"* ]]
  [[ $output != *"is not running"* ]]
}

@test "raw NUL bytes in discovery refuse with exit 3 before any attach call" {
  for mode in id_raw_nul id_raw_nul_name id_raw_nul_key id_raw_nul_trailing id_raw_nul_neighbor; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode attach_with_pty
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status: $output"; return 1; }
    [[ $output == *"malformed session list"* ]]
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    refute grep -q 'attach-existing' "$FAKE_LOG"
  done
}

@test "invalid Unicode discovery refuses before any attach call" {
  for mode in id_raw_ff id_raw_continuation id_raw_overlong id_raw_surrogate id_raw_out_of_range id_raw_truncated \
    id_surrogate_high id_surrogate_low id_surrogate_separated id_surrogate_reversed id_surrogate_key; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode attach_with_pty
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status: $output"; return 1; }
    [[ $output == *"malformed session list"* ]]
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    refute grep -q 'attach-existing' "$FAKE_LOG"
  done
}

@test "malformed neighboring names and ids refuse the whole discovery document" {
  for mode in id_neighbor_bad_name id_neighbor_long_name id_neighbor_newline_name id_neighbor_bad_id id_neighbor_newline_id; do
    reset_fakes
    FAKE_LIST_SCRIPT=$mode attach_with_pty
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status: $output"; return 1; }
    [[ $output == *"malformed session list"* ]]
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    refute grep -q 'attach-existing' "$FAKE_LOG"
  done
}

@test "valid Unicode paths, surrogate pairs and escaped backslashes still attach" {
  FAKE_LIST_SCRIPT=id_unicode attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
}

@test "the native string and boolean schema refuses numeric and null metadata at every depth" {
  for location in selected nested neighbor top; do
    for scalar in number decimal null nan infinity negative_infinity; do
      mode=id_metadata_${location}_${scalar}
      reset_fakes
      FAKE_LIST_SCRIPT=$mode attach_with_pty
      [ "$status" -eq 3 ] || { echo "mode $mode -> $status: $output"; return 1; }
      [[ $output == *"malformed session list"* ]]
      [ "$(count_calls '^ssh[|]')" -eq 1 ]
      refute grep -q 'attach-existing' "$FAKE_LOG"
    done
  done
}

@test "numeric NUL fixtures retain the wire byte and refuse before attachment" {
  for location in selected nested neighbor top; do
    mode=id_metadata_${location}_nul
    FAKE_LIST_SCRIPT=$mode "$FIXTURES/ssh" -F none -- ct herdr session list --json >"$SANDBOX/discovery.bin"
    python3 - "$SANDBOX/discovery.bin" <<'PY'
import pathlib
import sys

response = pathlib.Path(sys.argv[1]).read_bytes()
assert response.count(b"\x00") == 1
assert b"0\x00garbage" in response
PY
    reset_fakes
    FAKE_LIST_SCRIPT=$mode attach_with_pty
    [ "$status" -eq 3 ] || { echo "mode $mode -> $status: $output"; return 1; }
    [[ $output == *"malformed session list"* ]]
    [ "$(count_calls '^ssh[|]')" -eq 1 ]
    refute grep -q 'attach-existing' "$FAKE_LOG"
  done
}

@test "unknown string and boolean metadata remains supported at every depth" {
  for location in selected nested neighbor top; do
    reset_fakes
    FAKE_LIST_SCRIPT=id_metadata_${location}_control attach_with_pty
    [ "$status" -eq 0 ] || { echo "location $location -> $status: $output"; return 1; }
    attach_calls_ok
  done
}

@test "a valid pretty-printed discovery document with extra schema fields attaches" {
  FAKE_LIST_SCRIPT=id_pretty_with_connection_error attach_with_pty
  [ "$status" -eq 0 ]
  attach_calls_ok
  [[ $(grep 'attach-existing' "$FAKE_LOG") == *'--session|work|--instance-id|0123456789abcdef0123456789abcdef' ]]
}

@test "attach needs jq locally and says so before any SSH call" {
  hide_system_tool jq
  FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 5 ]
  [[ $output == *"jq not found"* ]]
  [ ! -s "$FAKE_LOG" ]
}

# Local route misconfiguration is a configuration error (exit 2), never a
# remote query failure, and nothing is sent: no discovery, no attach.
@test "a missing device key is a configuration error before any SSH call" {
  rm "$HOME/.ssh/device-key"
  FAKE_LIST_SCRIPT=id attach_with_pty
  [ "$status" -eq 2 ]
  [[ $output == *"device key file is missing or unreadable"* ]]
  [[ $output != *"could not be queried"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "missing route fields are configuration errors before any SSH call" {
  for key in FM_HOSTNAME FM_SSH_USER FM_KEY_NAME; do
    reset_fakes
    grep -v "^$key=" "$FM_CONFIG" >"$FM_CONFIG.new" && mv "$FM_CONFIG.new" "$FM_CONFIG"
    FAKE_LIST_SCRIPT=id attach_with_pty
    [ "$status" -eq 2 ] || { echo "without $key -> $status: $output"; return 1; }
    [[ $output == *"$key is not set"* ]]
    [ ! -s "$FAKE_LOG" ]
    write_config
  done
}

@test "an environment alias that differs from the config alias is a configuration error" {
  FAKE_LIST_SCRIPT=id attach_with_pty "FM_HOST=other $FM attach"
  [ "$status" -eq 2 ]
  [[ $output == *"FM_HOST must match"* ]]
  [ ! -s "$FAKE_LOG" ]
}

@test "discovery distinguishes SSH transport failure from a missing remote herdr" {
  FAKE_LIST_SCRIPT=fail255 attach_with_pty
  [ "$status" -eq 4 ]
  FAKE_LIST_SCRIPT=fail127 attach_with_pty
  [ "$status" -eq 3 ]
  [ "$(count_calls '^ssh[|]')" -eq 2 ]
}

@test "native exit statuses map onto the fm contract" {
  # native -> fm: 0 detach -> 0; 3 target unavailable -> 3; 4 instance
  # mismatch -> 3 (remote precondition: the expected instance is not there);
  # 5 unsupported server -> 6; 6 handshake -> 1; 1 loss while attached -> 1;
  # 2 usage -> 2; 255 ssh transport -> 4.
  for spec in 'detach:0' 'unavailable:3' 'mismatch:3' 'unsupported:6' 'handshake:1' 'loss:1' 'usage:2' 'fail255:4'; do
    mode=${spec%%:*}
    want=${spec##*:}
    reset_fakes
    FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=$mode attach_with_pty
    [ "$status" -eq "$want" ] || { echo "$mode -> $status, want $want"; return 1; }
  done
}

@test "an SSH drop during attach does not claim the session is still running" {
  FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=fail255 attach_with_pty
  [ "$status" -eq 4 ]
  [[ $output == *"may still be running"* ]]
  [[ $output != *"keeps running"* ]]
  attach_calls_ok
  [ "$(count_calls 'attach-existing')" -eq 1 ]
}

@test "a missing session on a host without instance ids is exit 3, not unsupported" {
  FM_SESSION=no-such-session FAKE_LIST_SCRIPT=running attach_with_pty "FM_SESSION=no-such-session $FM attach"
  [ "$status" -eq 3 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  refute grep -q 'attach-existing' "$FAKE_LOG"
}

@test "an instance mismatch names the replacement and never retries or falls back" {
  FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=mismatch attach_with_pty
  [ "$status" -eq 3 ]
  [[ $output == *"not the instance fm read a moment ago"* ]]
  [[ $output == *"did not attach"* ]]
  attach_calls_ok
  # No second attach attempt and no other attach or launch shape, ever.
  [ "$(count_calls 'attach-existing')" -eq 1 ]
  refute grep -q '[|]ct[|]herdr$' "$FAKE_LOG"
  refute grep -q '[|]ct[|]herdr[|]session[|]attach' "$FAKE_LOG"
}

@test "target unavailable after discovery reports exit 3 without creating anything" {
  FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=unavailable attach_with_pty
  [ "$status" -eq 3 ]
  [[ $output == *"stopped or disappeared"* ]]
  attach_calls_ok
  [ "$(count_calls 'attach-existing')" -eq 1 ]
}

@test "an unsupported server behind a new-capability discovery is refused with exit 6" {
  FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=unsupported attach_with_pty
  [ "$status" -eq 6 ]
  [[ $output == *"cannot verify its instance identity"* ]]
  attach_calls_ok
}

@test "loss while attached exits 1 and does not claim a clean detach" {
  FAKE_LIST_SCRIPT=id FAKE_ATTACH_SCRIPT=loss attach_with_pty
  [ "$status" -eq 1 ]
  [[ $output == *"ended without a clean detach"* ]]
  attach_calls_ok
}

@test "attach validates arguments and configuration before any SSH call" {
  run "$FM" attach extra
  [ "$status" -eq 2 ]
  [ ! -s "$FAKE_LOG" ]
  run env FM_CONFIG="$SANDBOX/none.conf" script -q -e -c "FM_CONFIG=$SANDBOX/none.conf $FM attach" /dev/null
  [ "$status" -eq 2 ]
  [ ! -s "$FAKE_LOG" ]
}

@test "a running status result does not change what attach is allowed to send" {
  FAKE_LIST_SCRIPT=running run "$FM" status
  [ "$status" -eq 0 ]
  reset_fakes
  FAKE_LIST_SCRIPT=running attach_with_pty
  [ "$status" -eq 6 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  refute grep -q 'attach-existing' "$FAKE_LOG"
}
