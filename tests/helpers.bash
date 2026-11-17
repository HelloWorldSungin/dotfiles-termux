# Shared bats helpers. Every test runs in a private sandbox: fake HOME, fake
# PREFIX, fake ssh/pkg/Termux API first in PATH. Nothing here can reach a real
# host, package manager, device setting or Herdr.

REPO=$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)
REAL_SSH_BIN=$(command -v ssh || true)
export REAL_SSH_BIN

setup_sandbox() {
  SANDBOX=$BATS_TEST_TMPDIR/sandbox
  mkdir -p "$SANDBOX/home" "$SANDBOX/state" "$SANDBOX/tmp" "$SANDBOX/shbin"
  export HOME=$SANDBOX/home
  export TMPDIR=$SANDBOX/tmp
  export FAKE_STATE=$SANDBOX/state
  export FAKE_LOG=$SANDBOX/calls.log
  : >"$FAKE_LOG"
  export XDG_CONFIG_HOME=$HOME/.config
  export XDG_CACHE_HOME=$HOME/.cache
  export XDG_STATE_HOME=${SANDBOX#"$REPO"/}/xdg
  export XDG_DATA_HOME=$HOME/.local/share
  export XDG_RUNTIME_DIR=$SANDBOX/runtime
  mkdir -m 700 "$XDG_RUNTIME_DIR"
  unset LD_PRELOAD FAKE_RENAME_MODE FAKE_RENAME_TARGET FAKE_RENAME_LINK \
    FAKE_WRITE_ROOT FAKE_WRITE_ERROR FAKE_LOST_STATUS_CALL PREFIX \
    FM_CONFIG FM_HOST FM_HOSTNAME FM_SSH_USER FM_KEY_NAME FM_SESSION FM_HERDR_BIN FM_UPLOAD_DIR \
    FAKE_ANDROID FAKE_LIST_SCRIPT FAKE_SESSION FAKE_ATTACH_SCRIPT FAKE_INSTANCE_ID \
    FAKE_PKG_FAIL FAKE_PREINSTALLED FAKE_PKG_NO_PYTHON FAKE_PYTHON_FAIL \
    FAKE_PYTHON_SOURCE FAKE_CLIP_FAIL FAKE_TIMEOUT \
    FAKE_CHSH_FAIL FAKE_CHSH_NOOP FAKE_RELOAD_FAIL FAKE_PORT_RC FAKE_FILE_MODE FAKE_PICK FAKE_SHARE \
    FAKE_PORT_START FAKE_PORT_DOWN FAKE_MASTER_PID FAKE_PORT_CHECK_FAIL \
    FAKE_PORT_EXIT FAKE_PORT_PAUSE FAKE_PID_WRITE_FAIL FAKE_PORT_PEER
  # Resolve the shell under test (dash by default, bash via FM_TEST_SH=bash) and
  # expose it as plain "sh" so shebangs and `exec sh` use it.
  ln -sf "$(command -v "${FM_TEST_SH:-sh}")" "$SANDBOX/shbin/sh"
  FIXTURES=$SANDBOX/fixtures
  cp -r "$REPO/tests/fixtures/bin" "$FIXTURES"
  # jq is the one real local tool fm reads discovery JSON with; it only
  # ever sees fixture text on stdin. Fail early if the system has none.
  command -v jq >/dev/null 2>&1 || { echo "jq is required to run discovery tests" >&2; return 1; }
  PATH=$SANDBOX/shbin:$FIXTURES:/usr/bin:/bin
  export PATH
  export FM_PEER=$REPO/tests/fixtures/port-peer.py
  FM=$REPO/bin/fm
  export FM
  # Hermeticity guard: the only ssh/pkg reachable is the fake, and no real herdr is on PATH.
  for cmd in ssh pkg chsh; do
    [ "$(command -v "$cmd")" = "$FIXTURES/$cmd" ] || { echo "sandbox leak: $cmd resolves to $(command -v "$cmd")" >&2; return 1; }
  done
  if command -v herdr >/dev/null 2>&1; then
    echo "sandbox leak: a real herdr is on PATH" >&2
    return 1
  fi
}

# Pretend to be Termux: Android uname and a com.termux-shaped PREFIX.
make_termux() {
  export FAKE_ANDROID=1
  export PREFIX=$SANDBOX/data/data/com.termux/files/usr
  mkdir -p "$PREFIX/bin" "$PREFIX/tmp"
  ln -s /bin/true "$PREFIX/bin/zsh"
  ln -s "$FIXTURES/chsh" "$PREFIX/bin/chsh"
  # Widget scripts start with #!$PREFIX/bin/sh; point it at the shell under test.
  ln -s "$SANDBOX/shbin/sh" "$PREFIX/bin/sh"
  export TMPDIR=$PREFIX/tmp
}

# Restrict actual bootstrap subprocesses to inert tools and the package/device
# fixtures. No system PATH, host Python or real SSH/package manager is reachable.
setup_bootstrap() {
  BOOTSTRAP_PATH=$SANDBOX/bootstrap-bin
  mkdir -p "$BOOTSTRAP_PATH"
  BOOTSTRAP_TOOLS='awk basename cat chmod cksum cmp cp cut dirname grep head ln mkdir mktemp mv readlink rm sed tail tr'
  local tool
  for tool in $BOOTSTRAP_TOOLS; do
    ln -s "$(command -v "$tool")" "$BOOTSTRAP_PATH/$tool"
  done
  ln -s "$SANDBOX/shbin/sh" "$BOOTSTRAP_PATH/sh"
  for tool in uname dpkg pkg chsh termux-reload-settings; do
    ln -s "$FIXTURES/$tool" "$BOOTSTRAP_PATH/$tool"
  done
  for tool in apt apt-get ssh scp sftp ssh-keygen herdr twingate termux-setup-storage service; do
    # shellcheck disable=SC2016 # literal script, expanded only when invoked
    printf '%s\n' '#!/bin/sh' 'echo "FORBIDDEN ${0##*/} $*" >>"${FAKE_LOG:?}"; exit 99' >"$BOOTSTRAP_PATH/$tool"
    chmod +x "$BOOTSTRAP_PATH/$tool"
  done
  export FAKE_PYTHON_SOURCE=$REPO/tests/fixtures/python3
}

bootstrap_entry() {
  # Resolve only allowlisted utilities at call time so existing fault-injection
  # fixtures (for example awk ownership-scan failure) still exercise bootstrap.
  local tool
  for tool in $BOOTSTRAP_TOOLS; do
    ln -sf "$(command -v "$tool")" "$BOOTSTRAP_PATH/$tool"
  done
  PATH=${PREFIX:+$PREFIX/bin:}$BOOTSTRAP_PATH sh "$@"
}

# Write the standard device config used by most fm tests.
write_config() {
  export FM_CONFIG=$SANDBOX/fm.conf
  printf 'FM_HOST=ct\nFM_HOSTNAME=ct110.twingate.test\nFM_SSH_USER=device\nFM_KEY_NAME=device-key\nFM_SESSION=work\n%s' "${1:-}" >"$FM_CONFIG"
  mkdir -p "$HOME/.ssh"
  : >"$HOME/.ssh/device-key"
  chmod 600 "$HOME/.ssh/device-key"
}

# Remove fixture commands so the "dependency missing" paths can be exercised.
hide_fixture() {
  for name in "$@"; do rm -f "${FIXTURES:?}/${name:?}"; done
}

# hide_system_tool NAME: rebuild PATH so the system copy of NAME (found in
# /usr/bin or /bin) is gone while every other system tool stays, to exercise the
# "dependency missing" path of a tool the sandbox otherwise gets from the system.
hide_system_tool() {
  hidden_dir=$SANDBOX/path-without-$1
  mkdir -p "$hidden_dir"
  for dir in /usr/bin /bin; do
    for tool in "$dir"/*; do
      tool_name=${tool##*/}
      [ "$tool_name" = "$1" ] || [ -e "$hidden_dir/$tool_name" ] || ln -s "$tool" "$hidden_dir/$tool_name"
    done
  done
  PATH=$SANDBOX/shbin:$FIXTURES:$hidden_dir
  export PATH
  ! command -v "$1" >/dev/null 2>&1
}

# Reset the fake-call log between phases of one test.
reset_fakes() {
  : >"$FAKE_LOG"
}

# Lines of the call log, one per fake invocation.
calls() { cat "$FAKE_LOG"; }
count_calls() { grep -c -E "$1" "$FAKE_LOG" || true; }

# Everything in HOME (for "nothing was touched" assertions).
home_listing() { find "$HOME" -mindepth 1 2>/dev/null | sort; }

# refute CMD...: fail the test if CMD succeeds. Bats does not fail a test on a
# bare `! cmd`, so negative assertions must go through this.
refute() {
  if "$@"; then
    return 1
  fi
}

# The Termux settings model (tests/termux_props.py): what a rendered
# termux.properties would configure, read the way java.util.Properties reads it.
props_model() { python3 -I "$REPO/tests/termux_props.py" "$@"; }

# make_root DIR [port]: a private copy of the installed fm tree (never the tests)
# so a test can move the checkout, put it under a hostile path, or decide whether
# an fm command exists. "port" adds the fm port contract fixture; without it the
# copy has no fm port, whatever the real tree gains later.
make_root() {
  mkdir -p "$1"
  cp -r "$REPO/bin" "$REPO/lib" "$REPO/libexec" "$REPO/config" "$1/"
  rm -f "$1/libexec/fm-port"
  if [ "${2:-}" = port ]; then
    cp "$REPO/tests/fixtures/libexec/fm-port" "$1/libexec/fm-port"
  fi
}

# cksum of every regular file under a directory, for "nothing changed" checks.
tree_sum() { (cd "$1" 2>/dev/null && find . -type f -o -type l | LC_ALL=C sort | while read -r f; do printf '%s %s\n' "$f" "$(cksum <"$f")"; done); }
