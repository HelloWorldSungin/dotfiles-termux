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
  export XDG_STATE_HOME=${SANDBOX#"$REPO"/}/xdg
  export TMPDIR=$SANDBOX/tmp
  export FAKE_STATE=$SANDBOX/state
  export FAKE_LOG=$SANDBOX/calls.log
  : >"$FAKE_LOG"
  export XDG_CONFIG_HOME=$HOME/.config
  export XDG_CACHE_HOME=$HOME/.cache
  export XDG_STATE_HOME=$HOME/.local/state
  export XDG_DATA_HOME=$HOME/.local/share
  export XDG_RUNTIME_DIR=$SANDBOX/runtime
  mkdir -m 700 "$XDG_RUNTIME_DIR"
  unset LD_PRELOAD FAKE_RENAME_MODE FAKE_RENAME_TARGET FAKE_RENAME_LINK \
    FAKE_WRITE_ROOT FAKE_WRITE_ERROR FAKE_LOST_STATUS_CALL PREFIX \
    FM_CONFIG FM_HOST FM_HOSTNAME FM_SSH_USER FM_KEY_NAME FM_SESSION FM_HERDR_BIN FM_UPLOAD_DIR \
    FAKE_ANDROID FAKE_LIST_SCRIPT FAKE_SESSION \
    FAKE_PKG_FAIL FAKE_PREINSTALLED FAKE_CLIP_FAIL FAKE_TIMEOUT \
 \
    FAKE_CHSH_FAIL FAKE_CHSH_NOOP FAKE_FILE_MODE FAKE_PICK FAKE_SHARE
