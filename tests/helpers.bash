# Shared bats helpers. Every test runs in a private sandbox: fake HOME, fake
# PREFIX, fake ssh/pkg/Termux API first in PATH. Nothing here can reach a real
# host, package manager, device setting or Herdr.

REPO=$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)
REAL_SSH_BIN=$(command -v ssh || true)
export REAL_SSH_BIN

termux_bin_for_prefix() {
  case ${1:-} in
    */com.termux/files/usr) [ ! -d "$1/bin" ] || printf '%s\n' "$1/bin" ;;
  esac
}
TERMUX_SYSTEM_BIN=$(termux_bin_for_prefix "${PREFIX:-}")

SANDBOX_LD_PRELOAD=
if [ -n "$TERMUX_SYSTEM_BIN" ]; then
  for preload_lib in ${LD_PRELOAD//:/ }; do
    case ${preload_lib##*/} in
      libtermux-exec*.so) SANDBOX_LD_PRELOAD=${SANDBOX_LD_PRELOAD:+$SANDBOX_LD_PRELOAD:}$preload_lib ;;
    esac
  done
  unset preload_lib
fi

fault_preload() {
  printf '%s\n' "$1${SIGNAL_GUARD:+:$SIGNAL_GUARD}${SANDBOX_LD_PRELOAD:+:$SANDBOX_LD_PRELOAD}"
}

link_system_tools() {
  local tool name
  mkdir -p "$2" || return 1
  for tool in "$1"/*; do
    name=${tool##*/}
    [ ! -e "$REPO/tests/fixtures/bin/$name" ] || continue
    case $name in
      ssh | ssh-* | sshd | scp | sftp | mosh | mosh-* | dropbear* | dbclient | \
        pkg | apt | apt-* | dpkg | dpkg-* | chsh | login | su | sudo | am | \
        termux-* | herdr | herdr-* | twingate*) continue ;;
    esac
    ln -s "$tool" "$2/$name" || return 1
  done
}

termux_tool_dir() {
  local dir=$BATS_RUN_TMPDIR/termux-system-bin tmp
  if [ ! -d "$dir" ]; then
    tmp=$(mktemp -d "$BATS_RUN_TMPDIR/termux-system-bin.XXXXXX") || return 1
    link_system_tools "$TERMUX_SYSTEM_BIN" "$tmp" || return 1
    ln -s "$tmp" "$dir" 2>/dev/null || rm -rf "$tmp"
  fi
  printf '%s\n' "$dir"
}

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
    HERDR_CONFIG_PATH FM_CONFIG FM_HOST FM_HOSTNAME FM_SSH_USER FM_KEY_NAME FM_KEY_KEYSTORE_ALIAS FM_SESSION FM_HERDR_BIN FM_UPLOAD_DIR \
    FAKE_ANDROID FAKE_LIST_SCRIPT FAKE_SESSION FAKE_ATTACH_SCRIPT FAKE_INSTANCE_ID \
    FAKE_PKG_FAIL FAKE_PREINSTALLED FAKE_PKG_NO_PYTHON FAKE_PYTHON_FAIL \
    FAKE_PYTHON_SOURCE FAKE_CLIP_FAIL FAKE_TIMEOUT \
    FAKE_CHSH_FAIL FAKE_CHSH_NOOP FAKE_RELOAD_FAIL FAKE_FILE_MODE FAKE_PICK FAKE_SHARE \
    FAKE_PORT_START FAKE_PORT_DOWN FAKE_MASTER_PID FAKE_PORT_CHECK_FAIL \
    FAKE_PORT_EXIT FAKE_PORT_PAUSE FAKE_PID_WRITE_FAIL FAKE_PORT_PEER \
    FAKE_GIT_FAIL FAKE_GIT_HEAD FAKE_CURL_FAIL FAKE_CURL_PAYLOAD FAKE_CURL_DEB_PAYLOAD FAKE_CURL_INSTALL_PAYLOAD FAKE_ARCH TERMUX_VERSION \
    FAKE_KEYSTORE FAKE_ASKPASS SSH_ASKPASS SSH_ASKPASS_REQUIRE \
    FAKE_NOTIFY_FAIL FAKE_FINGERPRINT
  ln -sf "$(command -v "${FM_TEST_SH:-sh}")" "$SANDBOX/shbin/sh"
  FIXTURES=$SANDBOX/fixtures
  cp -r "$REPO/tests/fixtures/bin" "$FIXTURES"
  block_signals || return 1
  SANDBOX_SYSTEM_PATH=/usr/bin:/bin
  if [ -n "$TERMUX_SYSTEM_BIN" ]; then
    SANDBOX_SYSTEM_PATH=$(termux_tool_dir):$SANDBOX_SYSTEM_PATH || return 1
  fi
  PATH=$SANDBOX/shbin:$FIXTURES:$SANDBOX_SYSTEM_PATH
  export PATH
  command -v jq >/dev/null 2>&1 || { echo "jq is required to run discovery tests" >&2; return 1; }
  export FM_PEER=$REPO/tests/fixtures/port-peer.py
  FM=$REPO/bin/fm
  export FM
  for cmd in ssh pkg chsh; do
    [ "$(command -v "$cmd")" = "$FIXTURES/$cmd" ] || { echo "sandbox leak: $cmd resolves to $(command -v "$cmd")" >&2; return 1; }
  done
  if command -v herdr >/dev/null 2>&1; then
    echo "sandbox leak: a real herdr is on PATH" >&2
    return 1
  fi
}

block_signals() {
  local lib=$BATS_RUN_TMPDIR/no-signals.so tmp tool
  for tool in kill pkill pgrep killall fuser lsof; do
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "%s $*" >>"$FAKE_LOG.proc"\nexit 99\n' "$tool" >"$FIXTURES/$tool"
    chmod +x "$FIXTURES/$tool"
  done
  if [ ! -e "$lib" ]; then
    tmp=$(mktemp "$lib.XXXXXX") || return 1
    cc -shared -fPIC -o "$tmp" "$REPO/tests/fixtures/no-signals.c" -ldl || return 1
    mv "$tmp" "$lib" || return 1
  fi
  SIGNAL_GUARD=$lib
  export LD_PRELOAD=$SIGNAL_GUARD${SANDBOX_LD_PRELOAD:+:$SANDBOX_LD_PRELOAD}
}

teardown() { no_signal_attempted; }

no_signal_attempted() {
  [ ! -e "$FAKE_LOG.proc" ] || { echo "a signal or process scan was attempted: $(cat "$FAKE_LOG.proc")" >&2; return 1; }
}

make_termux() {
  export FAKE_ANDROID=1
  export PREFIX=$SANDBOX/data/data/com.termux/files/usr
  mkdir -p "$PREFIX/bin" "$PREFIX/tmp"
  ln -s /bin/true "$PREFIX/bin/zsh"
  ln -s "$FIXTURES/chsh" "$PREFIX/bin/chsh"
  ln -s "$SANDBOX/shbin/sh" "$PREFIX/bin/sh"
  export TMPDIR=$PREFIX/tmp
}

# Restrict actual bootstrap subprocesses to inert tools and the package/device
# fixtures. No system PATH, host Python or real SSH/package manager is reachable.
setup_bootstrap() {
  BOOTSTRAP_PATH=$SANDBOX/bootstrap-bin
  mkdir -p "$BOOTSTRAP_PATH"
  BOOTSTRAP_TOOLS='awk basename cat chmod cksum cmp cp cut dirname grep head ln mkdir mktemp mv readlink rm sed sha256sum tail tr'
  local tool
  for tool in $BOOTSTRAP_TOOLS; do
    ln -s "$(command -v "$tool")" "$BOOTSTRAP_PATH/$tool"
  done
  ln -s "$SANDBOX/shbin/sh" "$BOOTSTRAP_PATH/sh"
  for tool in uname dpkg pkg chsh termux-reload-settings git curl; do
    ln -s "$FIXTURES/$tool" "$BOOTSTRAP_PATH/$tool"
  done
  ln -s "$SANDBOX/shbin/sh" "$BOOTSTRAP_PATH/bash"
  for tool in apt apt-get ssh scp sftp ssh-keygen sshd nc am pm termux-open herdr twingate termux-setup-storage service; do
    # shellcheck disable=SC2016 # literal script, expanded only when invoked
    printf '%s\n' '#!/bin/sh' 'echo "FORBIDDEN ${0##*/} $*" >>"${FAKE_LOG:?}"; exit 99' >"$BOOTSTRAP_PATH/$tool"
    chmod +x "$BOOTSTRAP_PATH/$tool"
  done
  export FAKE_PYTHON_SOURCE=$REPO/tests/fixtures/python3
}

bootstrap_entry() {
  local tool
  for tool in $BOOTSTRAP_TOOLS; do
    ln -sf "$(command -v "$tool")" "$BOOTSTRAP_PATH/$tool"
  done
  PATH=${PREFIX:+$PREFIX/bin:}$BOOTSTRAP_PATH sh "$@"
}

write_config() {
  export FM_CONFIG=$SANDBOX/fm.conf
  printf 'FM_HOST=ct\nFM_HOSTNAME=ct110.twingate.test\nFM_SSH_USER=device\nFM_KEY_NAME=device-key\nFM_SESSION=work\n%s' "${1:-}" >"$FM_CONFIG"
  mkdir -p "$HOME/.ssh"
  : >"$HOME/.ssh/device-key"
  chmod 600 "$HOME/.ssh/device-key"
}

hide_fixture() {
  for name in "$@"; do rm -f "${FIXTURES:?}/${name:?}"; done
}

hide_system_tool() {
  local -a system_dirs
  hidden_dir=$SANDBOX/path-without-$1
  mkdir -p "$hidden_dir"
  IFS=: read -r -a system_dirs <<<"$SANDBOX_SYSTEM_PATH"
  for dir in "${system_dirs[@]}"; do
    [ -d "$dir" ] || continue
    for tool in "$dir"/*; do
      tool_name=${tool##*/}
      [ "$tool_name" = "$1" ] || [ -e "$hidden_dir/$tool_name" ] || ln -s "$tool" "$hidden_dir/$tool_name"
    done
  done
  PATH=$SANDBOX/shbin:$FIXTURES:$hidden_dir
  export PATH
  ! command -v "$1" >/dev/null 2>&1
}

reset_fakes() {
  : >"$FAKE_LOG"
}

calls() { cat "$FAKE_LOG"; }
count_calls() { grep -c -E "$1" "$FAKE_LOG" || true; }

home_listing() { find "$HOME" -mindepth 1 2>/dev/null | sort; }

refute() {
  if "$@"; then
    return 1
  fi
}

props_model() { python3 -I "$REPO/tests/termux_props.py" "$@"; }

make_root() {
  mkdir -p "$1"
  cp -r "$REPO/bin" "$REPO/lib" "$REPO/libexec" "$REPO/config" "$1/"
}

tree_sum() { (cd "$1" 2>/dev/null && find . -type f -o -type l | LC_ALL=C sort | while read -r f; do printf '%s %s\n' "$f" "$(cksum <"$f")"; done); }
