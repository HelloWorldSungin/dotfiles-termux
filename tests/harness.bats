#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
load helpers

setup() {
  setup_sandbox
}

@test "sandbox PATH is the fakes, then fixed system directories, never the caller's PATH" {
  [ "$PATH" = "$SANDBOX/shbin:$FIXTURES:$SANDBOX_SYSTEM_PATH" ]
  case $SANDBOX_SYSTEM_PATH in
    /usr/bin:/bin) [ -z "$TERMUX_SYSTEM_BIN" ] ;;
    "$BATS_RUN_TMPDIR/termux-system-bin:/usr/bin:/bin") [ -n "$TERMUX_SYSTEM_BIN" ] ;;
    *) echo "unexpected system path: $SANDBOX_SYSTEM_PATH"; return 1 ;;
  esac
}

@test "the real local tools fm needs resolve inside the sandbox" {
  for tool in jq python3 awk mktemp cksum; do
    command -v "$tool" >/dev/null || { echo "$tool is not reachable"; return 1; }
  done
}

@test "termux_bin_for_prefix accepts only a Termux-shaped prefix with a bin directory" {
  mkdir -p "$SANDBOX/a/com.termux/files/usr/bin" "$SANDBOX/b/com.termux/files/usr" "$SANDBOX/c/usr/bin"
  [ "$(termux_bin_for_prefix "$SANDBOX/a/com.termux/files/usr")" = "$SANDBOX/a/com.termux/files/usr/bin" ]
  [ -z "$(termux_bin_for_prefix "$SANDBOX/b/com.termux/files/usr")" ]
  [ -z "$(termux_bin_for_prefix "$SANDBOX/c/usr")" ]
  [ -z "$(termux_bin_for_prefix '')" ]
}

@test "link_system_tools leaves out fixtures, transports, package managers, Termux APIs and Herdr" {
  src=$SANDBOX/fake-prefix-bin
  mkdir -p "$src"
  for name in jq awk python3 mktemp \
    ssh ssh-keygen sshd scp sftp mosh mosh-server dropbear dropbearkey dbclient pkg apt apt-get dpkg dpkg-query \
    chsh login su sudo am termux-clipboard-get termux-open termux-setup-storage \
    herdr herdr-server twingate uname timeout; do
    : >"$src/$name"
  done
  link_system_tools "$src" "$SANDBOX/linked"
  [ "$(cd "$SANDBOX/linked" && find . -mindepth 1 -printf '%f\n' | LC_ALL=C sort | tr '\n' ' ')" = "awk jq mktemp python3 " ]
  [ "$(readlink "$SANDBOX/linked/jq")" = "$src/jq" ]
}

@test "a removed Termux API or package fixture is not found instead of reaching a real command (dpkg aside: Ubuntu ships it in /usr/bin)" {
  hide_fixture termux-clipboard-get termux-clipboard-set termux-share termux-storage-get termux-reload-settings pkg
  for name in termux-clipboard-get termux-clipboard-set termux-share termux-storage-get termux-reload-settings pkg; do
    refute command -v "$name"
  done
}

@test "hide_system_tool removes only the named tool, also without /usr/bin" {
  hide_system_tool jq
  refute command -v jq
  command -v python3 >/dev/null
  [ ! -e "$SANDBOX/path-without-jq/*" ]
}

@test "the sandbox preloads only the signal guard and the platform library, and fault libraries add to them" {
  [ "${LD_PRELOAD-}" = "$BATS_RUN_TMPDIR/no-signals.so${SANDBOX_LD_PRELOAD:+:$SANDBOX_LD_PRELOAD}" ]
  [ "$(SANDBOX_LD_PRELOAD='' fault_preload /f/fault.so)" = "/f/fault.so:$SIGNAL_GUARD" ]
  [ "$(SANDBOX_LD_PRELOAD=/p/libtermux-exec-ld-preload.so fault_preload /f/fault.so)" = "/f/fault.so:$SIGNAL_GUARD:/p/libtermux-exec-ld-preload.so" ]
}

@test "every sandbox stops the shell's own kill, and kill-family names resolve to fakes" {
  for tool in pkill pgrep killall fuser lsof; do
    [ "$(command -v "$tool")" = "$FIXTURES/$tool" ]
  done
  [ "$(type -P kill)" = "$FIXTURES/kill" ]
  no_signal_attempted
  sleep 300 &
  sentinel=$!
  run sh -c 'kill "$1"' sh "$sentinel"
  [ "$status" -ne 0 ]
  kill -0 "$sentinel"
  kill "$sentinel"
  wait "$sentinel" 2>/dev/null || true
  [ "$(cat "$FAKE_LOG.proc")" = "kill $sentinel 15" ]
  refute no_signal_attempted
  rm "$FAKE_LOG.proc"
}

@test "the fake ssh, which runs file commands on this machine, refuses paths outside the sandbox" {
  write_config
  : >"$BATS_TEST_TMPDIR/outside"
  run "$FM" pull "$BATS_TEST_TMPDIR/outside" "$HOME"
  [ "$status" -ne 0 ]
  [[ $output == *"outside the sandbox: '$BATS_TEST_TMPDIR/outside"* ]]
  : >"$HOME/up"
  run "$FM" push "$HOME/up" "$BATS_TEST_TMPDIR"
  [ "$status" -ne 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/up" ]
  mkdir "$SANDBOX/in"
  cd "$SANDBOX/in"
  for path in ../../outside "$SANDBOX/../outside"; do
    run "$FM" pull "$path" "$HOME"
    [ "$status" -ne 0 ]
    [[ $output == *"outside the sandbox:"*"a path through .."* ]]
  done
  cd "$BATS_TEST_TMPDIR"
  run "$FM" pull outside "$HOME"
  [ "$status" -ne 0 ]
  [ ! -e "$HOME/outside" ]
}

@test "fake uname reports the faked platform, never the host's" {
  unset FAKE_ANDROID
  [ "$(uname -o)" = GNU/Linux ]
  [ "$(FAKE_ANDROID=1 uname -o)" = Android ]
}

@test "write fault injection also refuses spliced staging writes" {
  cc -shared -fPIC -o "$SANDBOX/write-error.so" "$REPO/tests/fixtures/write-error.c" -ldl
  printf 'complete payload' >"$SANDBOX/source"
  for error in space quota; do
    run env LD_PRELOAD="$(fault_preload "$SANDBOX/write-error.so")" FAKE_WRITE_ROOT="$HOME" FAKE_WRITE_ERROR="$error" \
      python3 -I - "$SANDBOX/source" "$HOME/.fm-$error" <<'PY'
import os, sys
with open(sys.argv[1], "rb") as src, open(sys.argv[2], "wb") as dst:
    r, w = os.pipe()
    os.write(w, src.read())
    os.close(w)
    try:
        while os.splice(r, dst.fileno(), 1 << 16):
            pass
    except OSError as e:
        print(os.strerror(e.errno))
        sys.exit(1)
PY
    [ "$status" -eq 1 ]
    if [ "$error" = quota ]; then [[ $output == *"quota"* || $output == *"Quota"* ]]; else [[ $output == *"No space left"* ]]; fi
    [ "$(wc -c <"$HOME/.fm-$error")" -eq 3 ]
  done
}

@test "profile scanning works under gawk, which rejects non-ASCII byte ranges" {
  gawk=$(command -v gawk) || skip "gawk not installed"
  mkdir -p "$SANDBOX/gawk-first" "$HOME/.termux"
  ln -s "$gawk" "$SANDBOX/gawk-first/awk"
  PATH=$SANDBOX/gawk-first:$PATH
  printf 'bell-character=ignore\n' >"$HOME/.termux/termux.properties"
  run "$FM" profile status
  [ "$status" -eq 0 ]
  printf '\342\200\203extra-keys=[["ESC"]]\n' >"$HOME/.termux/termux.properties"
  run "$FM" profile status
  [ "$status" -eq 7 ]
  [[ $output == *"Android whitespace unsupported by fm"* ]]
}
