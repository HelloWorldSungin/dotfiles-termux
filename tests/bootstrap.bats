#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
load helpers
ZSH_BIN=$(command -v zsh || true)

setup() {
  setup_sandbox
  BOOT=$REPO/bootstrap.sh
}

# Run bootstrap the way a user does: `sh bootstrap.sh`.
boot() { run sh "$BOOT" "$@"; }

snapshot() {
  # Path, mode and content fingerprint of everything bootstrap may touch.
  (cd "$HOME" && find . -type f -o -type l | sort | while read -r f; do
    printf '%s %s %s\n' "$f" "$(stat -c %a "$f")" "$(cksum <"$f")"
  done)
}

assert_user_properties() {
  if [ "$#" -eq 0 ]; then expected='[["ESC"]]'; else expected=$1; fi
  python3 - "$HOME/.termux/termux.properties" "$expected" <<'PY'
import ast
import sys

properties = {}
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.rstrip("\r\n").lstrip()
    if not line or line.startswith(("#", "!")):
        continue
    for index, char in enumerate(line):
        if char in "=: \t\f":
            break
    else:
        index = len(line)
    key = line[:index]
    value = line[index:].lstrip()
    if value.startswith(("=", ":")):
        value = value[1:].lstrip()
    value = value.rstrip("\r\n")
    assert key not in properties
    properties[key] = value
assert set(properties) == {"bell-character", "extra-keys"}
assert properties["bell-character"] == "ignore"
if sys.argv[2]:
    assert ast.literal_eval(properties["extra-keys"]) == ast.literal_eval(sys.argv[2])
else:
    assert properties["extra-keys"] == ""
PY
}

# --- refusal outside Termux (before any effect) -----------------------------

@test "refuses on a non-Termux Linux host with no effects" {
  # Termux-shaped PREFIX alone is not enough: uname must say Android.
  export PREFIX=$SANDBOX/data/data/com.termux/files/usr
  mkdir -p "$PREFIX/bin"
  boot
  [ "$status" -eq 3 ]
  [[ $output == *"only runs inside Termux"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "refuses on Android without a com.termux PREFIX, and with PREFIX unset" {
  export FAKE_ANDROID=1
  boot
  [ "$status" -eq 3 ]
  export PREFIX=$SANDBOX/usr
  mkdir -p "$PREFIX/bin"
  boot
  [ "$status" -eq 3 ]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}

@test "refuses when PREFIX has no bin directory" {
  export FAKE_ANDROID=1 PREFIX=$SANDBOX/data/data/com.termux/files/usr
  boot
  [ "$status" -eq 3 ]
  [ ! -s "$FAKE_LOG" ]
}

@test "usage errors and --help have no effects" {
  make_termux
  boot --nonsense
  [ "$status" -eq 2 ]
  boot --dry-run extra
  [ "$status" -eq 2 ]
  boot --help
  [ "$status" -eq 0 ]
  [[ $output == *"usage: sh bootstrap.sh"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}

# --- dry run -----------------------------------------------------------------

@test "--dry-run reports the plan and changes nothing" {
  make_termux
  boot --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"[dry-run] would: installing packages: zsh openssh termux-api jq"* ]]
  [[ $output == *"[dry-run] would: setting login shell to zsh"* ]]
  [[ $output == *"[dry-run] would update $HOME/.zshrc"* ]]
  [[ $output == *"[dry-run] would update $HOME/.termux/termux.properties"* ]]
  [[ $output == *"[dry-run] would create $HOME/.config/fm/config"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

# --- fresh run -----------------------------------------------------------------

@test "fresh run installs missing packages, sets zsh, writes managed blocks and the fm config" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq$')" -eq 1 ]
  [ "$(count_calls '^chsh -s zsh$')" -eq 1 ]
  [ "$(readlink "$HOME/.termux/shell")" = "$PREFIX/bin/zsh" ]
  grep -qx '# >>> dotfiles-termux >>>' "$HOME/.zshrc"
  grep -qx '# <<< dotfiles-termux <<<' "$HOME/.zshrc"
  grep -q "^export DOTFILES_TERMUX_DIR='$REPO'\$" "$HOME/.zshrc"
  grep -q "^extra-keys = " "$HOME/.termux/termux.properties"
  [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
  cmp "$REPO/config/fm.conf.example" "$HOME/.config/fm/config"
  [ "$(stat -c %a "$HOME/.config/fm/config")" = 600 ]
  [ "$(stat -c %a "$HOME/.config/fm")" = 700 ]
  [[ $output == *"Manual steps"* && $output == *"does not"*"generate keys"* ]]
  # No stray shell errors in the output, and every progress line is prefixed.
  [[ $output != *"No such file"* && $output != *"cannot open"* && $output != *"not found"* ]]
  refute grep -v -E '^(bootstrap: |$|Manual steps|  )' <<<"$output"
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "bootstrap never touches ssh, keys, ~/.ssh, or Herdr" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^ssh[|]|herdr')" -eq 0 ]
  [ ! -e "$HOME/.ssh" ]
  [ -z "$(find "$HOME" -name 'id_*' -o -name 'authorized_keys*')" ]
}

@test "only missing packages are installed" {
  make_termux
  export FAKE_PREINSTALLED="zsh"
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y openssh termux-api jq$')" -eq 1 ]
}

@test "no pkg call at all when every package is present" {
  make_termux
  export FAKE_PREINSTALLED="zsh openssh termux-api jq"
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg ')" -eq 0 ]
}

@test "a failing package install aborts before touching any file" {
  make_termux
  export FAKE_PKG_FAIL=1
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"pkg install failed"* ]]
  [ -z "$(home_listing)" ]
}

@test "login shell already zsh: chsh is not called" {
  make_termux
  mkdir -p "$HOME/.termux"
  ln -s "$PREFIX/bin/zsh" "$HOME/.termux/shell"
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^chsh')" -eq 0 ]
}

@test "missing Termux chsh reports incomplete setup after other safe steps" {
  make_termux
  rm "$PREFIX/bin/chsh"
  SHELL="$PREFIX/bin/zsh" boot
  [ "$status" -eq 1 ]
  [[ $output == *"chsh not found"* && $output == *"zsh login setup incomplete"* ]]
  [[ $output != *"Manual steps"* ]]
  [ ! -e "$HOME/.termux/shell" ]
  [ -f "$HOME/.zshrc" ] && [ -f "$HOME/.termux/termux.properties" ]
  [ -f "$HOME/.config/fm/config" ]
  [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
  ln -s "$FIXTURES/chsh" "$PREFIX/bin/chsh"
  reset_fakes
  boot
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.termux/shell")" = "$PREFIX/bin/zsh" ]
  [ "$(count_calls '^pkg ')" -eq 0 ]
  [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
}

@test "failed Termux chsh reports incomplete setup and reruns safely" {
  make_termux
  export FAKE_CHSH_FAIL=1
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"chsh failed"* && $output == *"zsh login setup incomplete"* ]]
  [ "$(count_calls '^chsh -s zsh$')" -eq 1 ]
  [ ! -e "$HOME/.termux/shell" ]
  [ -f "$HOME/.zshrc" ] && [ -f "$HOME/.termux/termux.properties" ]
  [ -f "$HOME/.config/fm/config" ]
  unset FAKE_CHSH_FAIL
  reset_fakes
  boot
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.termux/shell")" = "$PREFIX/bin/zsh" ]
  [ "$(count_calls '^pkg ')" -eq 0 ]
  [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
}

@test "chsh success without a persistent shell target is incomplete" {
  make_termux
  export FAKE_CHSH_NOOP=1
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"did not set an executable zsh"* && $output == *"zsh login setup incomplete"* ]]
  [ ! -e "$HOME/.termux/shell" ]
}

@test "a broken shell link named zsh does not count as configured" {
  make_termux
  mkdir -p "$HOME/.termux"
  ln -s "$SANDBOX/missing/zsh" "$HOME/.termux/shell"
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^chsh -s zsh$')" -eq 1 ]
  [ "$(readlink "$HOME/.termux/shell")" = "$PREFIX/bin/zsh" ]
}

# --- idempotence ------------------------------------------------------------------

@test "a second run changes nothing and calls nothing mutating" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  before=$(snapshot)
  : >"$FAKE_LOG"
  boot
  [ "$status" -eq 0 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -s "$FAKE_LOG" ]
  [[ $output == *"is up to date"* ]]
  [ -z "$(find "$HOME" -name '*.dotfiles-termux.bak')" ]
}

@test "three runs leave exactly one block per file" {
  make_termux
  boot; boot; boot
  [ "$(grep -c -x '# >>> dotfiles-termux >>>' "$HOME/.zshrc")" -eq 1 ]
  [ "$(grep -c -x '# >>> dotfiles-termux >>>' "$HOME/.termux/termux.properties")" -eq 1 ]
}

# --- preserving user files ---------------------------------------------------------

@test "existing ~/.zshrc content is kept, backed up once, and the block appended" {
  make_termux
  printf 'export KEEP=1\nalias ll="ls -l"' >"$HOME/.zshrc" # no trailing newline
  boot
  [ "$status" -eq 0 ]
  head -2 "$HOME/.zshrc" | grep -q 'export KEEP=1'
  grep -q 'alias ll="ls -l"' "$HOME/.zshrc"
  [ "$(cat "$HOME/.zshrc.dotfiles-termux.bak")" = $'export KEEP=1\nalias ll="ls -l"' ]
  boot
  [ "$(cat "$HOME/.zshrc.dotfiles-termux.bak")" = $'export KEEP=1\nalias ll="ls -l"' ]
  [ "$(grep -c 'export KEEP=1' "$HOME/.zshrc")" -eq 1 ]
}

@test "an older backup is never overwritten" {
  make_termux
  echo precious >"$HOME/.zshrc.dotfiles-termux.bak"
  echo current >"$HOME/.zshrc"
  boot
  [ "$(cat "$HOME/.zshrc.dotfiles-termux.bak")" = precious ]
}

@test "a stale block is replaced in place; text before and after it survives" {
  make_termux
  cat >"$HOME/.zshrc" <<'RC'
before
# >>> dotfiles-termux >>>
old stale content
# <<< dotfiles-termux <<<
after
RC
  boot
  [ "$status" -eq 0 ]
  refute grep -q 'old stale content' "$HOME/.zshrc"
  [ "$(sed -n 1p "$HOME/.zshrc")" = before ]
  [ "$(tail -1 "$HOME/.zshrc")" = after ]
  [ "$(grep -c -x '# >>> dotfiles-termux >>>' "$HOME/.zshrc")" -eq 1 ]
}

@test "file mode of an existing file is preserved" {
  make_termux
  echo x >"$HOME/.zshrc"
  chmod 640 "$HOME/.zshrc"
  boot
  [ "$(stat -c %a "$HOME/.zshrc")" = 640 ]
}

@test "a symlinked ~/.zshrc is left alone with a warning" {
  make_termux
  echo "managed elsewhere" >"$SANDBOX/real.zshrc"
  ln -s "$SANDBOX/real.zshrc" "$HOME/.zshrc"
  boot
  [ "$status" -eq 0 ]
  [[ $output == *"is a symlink; leaving it alone"* ]]
  [ -L "$HOME/.zshrc" ]
  [ "$(cat "$SANDBOX/real.zshrc")" = "managed elsewhere" ]
  # the rest of bootstrap still ran
  grep -q '^extra-keys' "$HOME/.termux/termux.properties"
}

@test "unbalanced or misordered markers leave the file untouched" {
  make_termux
  printf 'a\n# >>> dotfiles-termux >>>\nb\n' >"$HOME/.zshrc"
  boot
  [ "$status" -eq 0 ]
  [[ $output == *"unbalanced"* ]]
  [ "$(cat "$HOME/.zshrc")" = $'a\n# >>> dotfiles-termux >>>\nb' ]
  printf 'a\n# <<< dotfiles-termux <<<\nb\n# >>> dotfiles-termux >>>\nc\n' >"$HOME/.zshrc"
  boot
  [[ $output == *"misordered"* ]]
  [ "$(wc -l <"$HOME/.zshrc")" -eq 5 ]
  [ ! -e "$HOME/.zshrc.dotfiles-termux.bak" ]
}

@test "an existing unmanaged extra-keys setting wins; other properties are kept" {
  make_termux
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore\nextra-keys = [["ESC"]]\n' >"$HOME/.termux/termux.properties"
  boot
  [ "$status" -eq 0 ]
  [[ $output == *"conflicting option"* ]]
  assert_user_properties
  [ "$(cat "$HOME/.termux/termux.properties")" = $'bell-character=ignore\nextra-keys = [["ESC"]]' ]
  [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
}

@test "colon, whitespace and bare extra-keys settings win on a fresh run" {
  make_termux
  mkdir -p "$HOME/.termux"
  for syntax in colon whitespace tab bare; do
    case $syntax in
      colon) user_line='extra-keys: [["ESC"]]'; expected='[["ESC"]]' ;;
      whitespace) user_line='extra-keys    [["ESC"]]'; expected='[["ESC"]]' ;;
      tab) user_line=$'\textra-keys\t[["ESC"]]'; expected='[["ESC"]]' ;;
      bare) user_line='extra-keys'; expected='' ;;
    esac
    printf 'bell-character=ignore\n%s\n' "$user_line" >"$HOME/.termux/termux.properties"
    reset_fakes
    boot
    [ "$status" -eq 0 ]
    [[ $output == *"conflicting option"* ]]
    assert_user_properties "$expected"
    [ "$(cat "$HOME/.termux/termux.properties")" = $'bell-character=ignore\n'"$user_line" ]
    [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
  done
}

@test "an unmanaged extra-keys setting added around the managed block wins on rerun" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  managed=$(cat "$HOME/.termux/termux.properties")
  for syntax in equals colon whitespace tab bare; do
    case $syntax in
      equals) user_line='extra-keys = [["ESC"]]'; expected='[["ESC"]]' ;;
      colon) user_line='extra-keys: [["ESC"]]'; expected='[["ESC"]]' ;;
      whitespace) user_line='extra-keys    [["ESC"]]'; expected='[["ESC"]]' ;;
      tab) user_line=$'\textra-keys\t[["ESC"]]'; expected='[["ESC"]]' ;;
      bare) user_line='extra-keys'; expected='' ;;
    esac
    for position in before after; do
      if [ "$position" = before ]; then
        printf 'bell-character=ignore\n%s\n%s\n' "$user_line" "$managed" >"$HOME/.termux/termux.properties"
      else
        printf 'bell-character=ignore\n%s\n%s\n' "$managed" "$user_line" >"$HOME/.termux/termux.properties"
      fi
      reset_fakes
      boot
      [ "$status" -eq 0 ]
      assert_user_properties "$expected"
      [ "$(cat "$HOME/.termux/termux.properties")" = $'bell-character=ignore\n'"$user_line" ]
      [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
      [ "$(count_calls '^pkg ')" -eq 0 ]
      boot
      [ "$status" -eq 0 ]
      [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
    done
  done
}

@test "an existing fm config is never overwritten or modified" {
  make_termux
  mkdir -p "$HOME/.config/fm"
  printf 'FM_HOST=mine\n' >"$HOME/.config/fm/config"
  chmod 644 "$HOME/.config/fm/config"
  boot
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.config/fm/config")" = "FM_HOST=mine" ]
  [ "$(stat -c %a "$HOME/.config/fm/config")" = 644 ]
}

@test "XDG_CONFIG_HOME decides where the fm config is created" {
  make_termux
  export XDG_CONFIG_HOME=$SANDBOX/xdg
  boot
  [ "$status" -eq 0 ]
  [ -f "$SANDBOX/xdg/fm/config" ]
  [ ! -e "$HOME/.config" ]
}

# --- paths --------------------------------------------------------------------------

@test "a checkout path with spaces and quotes is written safely into ~/.zshrc" {
  make_termux
  odd="$SANDBOX/it's a \"repo\" \$HOME"
  mkdir -p "$odd"
  cp -r "$REPO/bootstrap.sh" "$REPO/config" "$odd/"
  run sh "$odd/bootstrap.sh"
  [ "$status" -eq 0 ]
  # The export line must round-trip the exact path through a POSIX shell.
  grep '^export DOTFILES_TERMUX_DIR=' "$HOME/.zshrc" >"$SANDBOX/export.sh"
  out=$(sh -c '. "$1"; printf %s "$DOTFILES_TERMUX_DIR"' sh "$SANDBOX/export.sh")
  [ "$out" = "$odd" ]
}

@test "bootstrap works from any current directory and through a relative path" {
  make_termux
  cd "$REPO/config"
  run sh ../bootstrap.sh
  [ "$status" -eq 0 ]
  grep -q "^export DOTFILES_TERMUX_DIR='$REPO'\$" "$HOME/.zshrc"
}

@test "an incomplete checkout is refused before any effect" {
  make_termux
  partial=$SANDBOX/partial
  mkdir -p "$partial"
  cp "$REPO/bootstrap.sh" "$partial/"
  run sh "$partial/bootstrap.sh"
  [ "$status" -eq 1 ]
  [[ $output == *"incomplete checkout"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}

# --- the installed zsh config -----------------------------------------------------------

@test "the generated ~/.zshrc puts fm on PATH under zsh, once" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  make_termux
  boot
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2016 # the script is zsh code, expanded by zsh
  run env -i HOME="$HOME" PATH="$PATH" "$ZSH_BIN" -f -c '
    . "$HOME/.zshrc"; . "$HOME/.zshrc"
    print -r -- "${path[1]}"
    print -r -- "${(M)path:#*/bin}" | tr " " "\n" | grep -c -x -F "$DOTFILES_TERMUX_DIR/bin"
    command -v fm'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$REPO/bin" ]
  [ "${lines[1]}" = 1 ]
  [ "${lines[2]}" = "$REPO/bin/fm" ]
}

@test "the installed zsh config preserves terminal modes and key bindings" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  command -v script >/dev/null || skip "script not installed"
  make_termux
  boot
  [ "$status" -eq 0 ]
  cat >"$SANDBOX/probe.zsh" <<'PROBE'
before_tty=$(stty -g) || exit 1
before_keys=$(bindkey -L) || exit 1
. "$HOME/.zshrc" || exit 1
after_tty=$(stty -g) || exit 1
after_keys=$(bindkey -L) || exit 1
[[ $before_tty == $after_tty && $before_keys == $after_keys ]] || exit 1
print -r -- preserved
PROBE
  run script -q -e -c "$ZSH_BIN -f -i $SANDBOX/probe.zsh" /dev/null
  [ "$status" -eq 0 ]
  [[ $output == *preserved* ]]
}

@test "installed stock extra keys preserve CTRL and the dash popup" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  for phase in fresh replacement; do
    if [ "$phase" = replacement ]; then
      python3 - "$HOME/.termux/termux.properties" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
lines = path.read_text().splitlines()
for index, line in enumerate(lines):
    if line.startswith("extra-keys = "):
        lines[index] = "extra-keys = [['ESC','/','-','HOME','UP','END','PGUP'],['TAB','CTRL','ALT','LEFT','DOWN','RIGHT','PGDN']]"
        break
else:
    raise AssertionError("generated extra-keys setting missing")
path.write_text("\n".join(lines) + "\n")
PY
      reset_fakes
      boot
      [ "$status" -eq 0 ]
      [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
    fi
  python3 - "$HOME/.termux/termux.properties" <<'PY'
import ast
import re
import sys

properties = {}
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    key, value = (part.strip() for part in line.split("=", 1))
    assert key not in properties
    properties[key] = value
assert set(properties) == {"extra-keys"}
normalized = re.sub(r'(?<=[{,])\s*(key|popup)\s*:', lambda match: '"' + match.group(1) + '":', properties["extra-keys"])
keys = ast.literal_eval(normalized)
assert keys == [
    ["ESC", "/", {"key": "-", "popup": "|"}, "HOME", "UP", "END", "PGUP"],
    ["TAB", "CTRL", "ALT", "LEFT", "DOWN", "RIGHT", "PGDN"],
]
PY
  done
  reset_fakes
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
}
