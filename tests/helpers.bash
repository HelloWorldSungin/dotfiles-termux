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
  unset XDG_CONFIG_HOME PREFIX \
    FM_CONFIG FM_HOST FM_HOSTNAME FM_SSH_USER FM_KEY_NAME FM_SESSION FM_HERDR_BIN FM_UPLOAD_DIR \
    FAKE_ANDROID FAKE_LIST_SCRIPT FAKE_SESSION \
    FAKE_PKG_FAIL FAKE_PREINSTALLED FAKE_CLIP_FAIL FAKE_TIMEOUT \
 \
    FAKE_CHSH_FAIL FAKE_CHSH_NOOP FAKE_FILE_MODE FAKE_PICK FAKE_SHARE
