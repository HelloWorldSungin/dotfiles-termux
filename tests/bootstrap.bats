#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
load helpers
ZSH_BIN=$(command -v zsh || true)

setup() {
  setup_sandbox
  setup_bootstrap
  BOOT=$REPO/bootstrap.sh
}

# Run bootstrap the way a user does: `sh bootstrap.sh`.
boot() { run bootstrap_entry "$BOOT" "$@"; }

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

@test "refuses on a non-Termux Linux host, even with a Termux-shaped PREFIX, with no effects" {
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
  [[ $output == *"[dry-run] would: installing packages: zsh openssh termux-api jq python"* ]]
  [[ $output == *"[dry-run] would verify python3 readiness"* ]]
  [ ! -e "$PREFIX/bin/python3" ]
  [ ! -e "$FAKE_STATE/python.calls" ]
  [ ! -e "$FAKE_STATE/installed" ]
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
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq python$')" -eq 1 ]
  [ -f "$FAKE_STATE/installed/python" ]
  [ -x "$PREFIX/bin/python3" ]
  [ "$(wc -l <"$FAKE_STATE/python.calls")" -eq 1 ]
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

@test "no option makes bootstrap itself install apps, open ports, reach a host, run Herdr, or edit ~/.ssh or package sources" {
  make_termux
  export FAKE_ARCH=aarch64
  for option in none --dev --herdr --claude; do
    BOOT=$REPO/bootstrap.sh
    case $option in
      --herdr)
        # shellcheck disable=SC2016
        export FAKE_CURL_PAYLOAD='#!/bin/sh
echo "herdr $*" >>"$FAKE_LOG"'
        checkout_pinned_to_fake_herdr ;;
      --claude) checkout_pinned_to_fake_claude ;;
    esac
    rm -rf "${SANDBOX:?}/home" "${SANDBOX:?}/data/data/com.termux/files/usr/etc"
    mkdir -p "$HOME/.ssh" "$PREFIX/etc/apt"
    printf 'Host mine\n' >"$HOME/.ssh/config"
    printf 'my key\n' >"$HOME/.ssh/id_mine"
    printf 'deb https://packages.example stable main\n' >"$PREFIX/etc/apt/sources.list"
    before=$(tree_sum "$HOME/.ssh")$(tree_sum "$PREFIX/etc")
    reset_fakes
    rm -f "${FAKE_STATE:?}/python.calls"
    if [ "$option" = none ]; then boot; else boot "$option"; fi
    [ "$status" -eq 0 ]
    [ "$(count_calls '^FORBIDDEN|^herdr ')" -eq 0 ]
    [ "$(wc -l <"$FAKE_STATE/python.calls")" -eq 1 ]
    [ "$(tree_sum "$HOME/.ssh")$(tree_sum "$PREFIX/etc")" = "$before" ]
    refute grep -rqF 'my key' "$HOME" --exclude-dir=.ssh
    [ -z "$(find "$HOME" -path "$HOME/.ssh" -prune -o \( -name 'id_*' -o -name 'authorized_keys*' \) -print)" ]
  done
}

@test "bootstrap creates no ~/.ssh" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.ssh" ]
}

@test "only missing packages are installed" {
  make_termux
  export FAKE_PREINSTALLED="zsh"
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y openssh termux-api jq python$')" -eq 1 ]
}

@test "no pkg call at all when every package is present" {
  make_termux
  export FAKE_PREINSTALLED="zsh openssh termux-api jq python"
  cp "$FAKE_PYTHON_SOURCE" "$PREFIX/bin/python3"
  chmod +x "$PREFIX/bin/python3"
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg ')" -eq 0 ]
  [ "$(wc -l <"$FAKE_STATE/python.calls")" -eq 1 ]
}

# Oracle: setup requires the Termux-owned python package AND a working Python 3
# executable. A preexisting executable alone must not bypass package selection.
@test "only Python missing installs python, then verifies it" {
  make_termux
  export FAKE_PREINSTALLED="zsh openssh termux-api jq"
  [ ! -e "$PREFIX/bin/python3" ]
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y python$')" -eq 1 ]
  [ "$(count_calls '^pkg ')" -eq 1 ]
  [ -f "$FAKE_STATE/installed/python" ]
  [ "$(wc -l <"$FAKE_STATE/python.calls")" -eq 1 ]
}

@test "preexisting python3 does not bypass missing python package or install failure" {
  make_termux
  export FAKE_PREINSTALLED="zsh openssh termux-api jq"
  cp "$FAKE_PYTHON_SOURCE" "$PREFIX/bin/python3"
  chmod +x "$PREFIX/bin/python3"
  export FAKE_PKG_FAIL=1
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"pkg install failed"* ]]
  [ "$(count_calls '^pkg install -y python$')" -eq 1 ]
  [ ! -e "$FAKE_STATE/python.calls" ]
  [ -z "$(home_listing)" ]
  unset FAKE_PKG_FAIL
  reset_fakes
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y python$')" -eq 1 ]
}

@test "dry-run with Python present still plans missing package without executing Python" {
  make_termux
  export FAKE_PREINSTALLED="zsh openssh termux-api jq"
  cp "$FAKE_PYTHON_SOURCE" "$PREFIX/bin/python3"
  chmod +x "$PREFIX/bin/python3"
  before=$(tree_sum "$PREFIX")
  boot --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"[dry-run] would: installing packages: python"* ]]
  [ "$(tree_sum "$PREFIX")" = "$before" ]
  [ ! -e "$FAKE_STATE/python.calls" ]
  [ ! -e "$FAKE_STATE/installed" ]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}

@test "successful installation without python3 aborts before shell or config changes" {
  make_termux
  export FAKE_PKG_NO_PYTHON=1
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"python3 is missing or unusable"* ]]
  [ -f "$FAKE_STATE/installed/python" ]
  [ "$(count_calls '^pkg ')" -eq 1 ]
  [ "$(count_calls '^chsh|^termux-reload-settings')" -eq 0 ]
  [ -z "$(home_listing)" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "unusable Python fails readiness after installation and when already installed" {
  make_termux
  export FAKE_PYTHON_FAIL=1
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"python3 is missing or unusable"* ]]
  [ -f "$FAKE_STATE/installed/python" ]
  [ "$(count_calls '^pkg ')" -eq 1 ]
  [ -z "$(home_listing)" ]
  reset_fakes
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"python3 is missing or unusable"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
  unset FAKE_PYTHON_FAIL
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg ')" -eq 0 ]
}

@test "installed python package without an executable fails instead of reinstalling or upgrading" {
  make_termux
  export FAKE_PREINSTALLED="zsh openssh termux-api jq python"
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"python3 is missing or unusable"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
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
  [ "$(wc -l <"$FAKE_STATE/python.calls")" -eq 2 ]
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

@test "a dangling link where bootstrap would install a file is left alone" {
  make_termux
  checkout_pinned_to_fake_herdr
  mkdir -p "$HOME/.config/fm" "$HOME/.config/herdr" "$HOME/.local/bin"
  links='.config/fm/config .config/starship.toml .config/herdr/config.toml .local/bin/bats .local/bin/herdr'
  for link in $links; do ln -s "$SANDBOX/missing" "$HOME/$link"; done
  FAKE_ARCH=aarch64 boot --dev --herdr
  [ "$status" -eq 0 ]
  for link in $links; do
    [ "$(readlink "$HOME/$link")" = "$SANDBOX/missing" ]
  done
  [ ! -e "$SANDBOX/missing" ]
  [ "$(count_calls '^(git|curl) ')" -eq 0 ]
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
  cp -r "$REPO/bootstrap.sh" "$REPO/config" "$REPO/lib" "$odd/"
  run bootstrap_entry "$odd/bootstrap.sh"
  [ "$status" -eq 0 ]
  # The export line must round-trip the exact path through a POSIX shell.
  grep '^export DOTFILES_TERMUX_DIR=' "$HOME/.zshrc" >"$SANDBOX/export.sh"
  out=$(sh -c '. "$1"; printf %s "$DOTFILES_TERMUX_DIR"' sh "$SANDBOX/export.sh")
  [ "$out" = "$odd" ]
}

@test "bootstrap works from any current directory and through a relative path" {
  make_termux
  cd "$REPO/config"
  run bootstrap_entry ../bootstrap.sh
  [ "$status" -eq 0 ]
  grep -q "^export DOTFILES_TERMUX_DIR='$REPO'\$" "$HOME/.zshrc"
}

@test "an incomplete checkout is refused before any effect" {
  make_termux
  partial=$SANDBOX/partial
  mkdir -p "$partial"
  cp "$REPO/bootstrap.sh" "$partial/"
  run bootstrap_entry "$partial/bootstrap.sh"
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

@test "the installed zsh config preserves terminal modes, key bindings and the ssh agent" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  command -v script >/dev/null || skip "script not installed"
  make_termux
  boot
  [ "$status" -eq 0 ]
  mkdir -p "$SANDBOX/agent-bin"
  for tool in ssh-agent ssh-add; do
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "${0##*/} $*" >>"$FAKE_LOG"\n' >"$SANDBOX/agent-bin/$tool"
    chmod +x "$SANDBOX/agent-bin/$tool"
  done
  cat >"$SANDBOX/probe.zsh" <<'PROBE'
before_tty=$(stty -g) || exit 1
before_keys=$(bindkey -L) || exit 1
before_agent="${SSH_AUTH_SOCK-unset} ${SSH_AGENT_PID-unset}"
. "$HOME/.zshrc" || exit 1
after_tty=$(stty -g) || exit 1
after_keys=$(bindkey -L) || exit 1
[[ $before_tty == $after_tty && $before_keys == $after_keys ]] || exit 1
[[ $before_agent == "${SSH_AUTH_SOCK-unset} ${SSH_AGENT_PID-unset}" ]] || { print -r -- "the zsh config must not start or replace an ssh agent"; exit 1; }
print -r -- preserved
PROBE
  run env PATH="$SANDBOX/agent-bin:$PATH" script -q -e -c "$ZSH_BIN -f -i $SANDBOX/probe.zsh" /dev/null
  [ "$status" -eq 0 ]
  [[ $output == *preserved* ]]
  [ "$(count_calls '^ssh-(agent|add) ')" -eq 0 ]
}

@test "installed stock extra keys preserve CTRL and the dash popup" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  for phase in fresh rerun; do
    if [ "$phase" = rerun ]; then
      reset_fakes
      boot
      [ "$status" -eq 0 ]
      [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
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


@test "reset then bootstrap preserves escaped and continued unmanaged layouts" {
  make_termux
  export XDG_CONFIG_HOME=$SANDBOX/xdg
  props=$HOME/.termux/termux.properties
  forms=('extra\u002dkeys=[["F1"]]' '\u0065xtra-keys: [["F1"]]' 'extra\-keys [["F1"]]' $'extra-\\\n \tkeys=[["F1"]]')
  for form in "${forms[@]}"; do
    rm -rf "${HOME:?}/.termux"
    run "$FM" profile apply fold-cover
    [ "$status" -eq 0 ]
    cp "$props" "$SANDBOX/owned"
    printf 'bell-character=ignore\n%s\n' "$form" >"$props"
    cat "$SANDBOX/owned" >>"$props"
    chmod 640 "$props"
    run "$FM" profile reset
    [ "$status" -eq 0 ]
    [ "$(props_model get "$props" extra-keys)" = '[["F1"]]' ]
    cp "$props" "$SANDBOX/before"
    cp "$props.dotfiles-termux.bak" "$SANDBOX/backup"
    identity=$(stat -c '%i %a %u %g' "$props")
    reset_fakes
    boot --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *"conflicting option"* ]]
    cmp "$props" "$SANDBOX/before"
    cmp "$props.dotfiles-termux.bak" "$SANDBOX/backup"
    [ ! -s "$FAKE_LOG" ]
    boot
    [ "$status" -eq 0 ]
    cmp "$props" "$SANDBOX/before"
    cmp "$props.dotfiles-termux.bak" "$SANDBOX/backup"
    [ "$(stat -c '%i %a %u %g' "$props")" = "$identity" ]
    [ "$(props_model get "$props" extra-keys)" = '[["F1"]]' ]
    [ "$(props_model get "$props" bell-character)" = ignore ]
    [ -f "$XDG_CONFIG_HOME/fm/config" ]
    [ ! -e "$HOME/.config/fm/config" ]
    [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
    [ "$(count_calls '^ssh')" -eq 0 ]
  done
}

@test "bootstrap removes only intact legacy blocks for semantic conflicts on either side" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  props=$HOME/.termux/termux.properties
  cp "$props" "$SANDBOX/legacy"
  printf 'precious backup\n' >"$props.dotfiles-termux.bak"
  forms=('extra\u002dkeys=[["F1"]]' $'extra-\\\n keys=[["F1"]]')
  for form in "${forms[@]}"; do
    for position in before after; do
      printf 'bell-character=ignore\n' >"$props"
      printf 'bell-character=ignore\n' >"$SANDBOX/expected"
      if [ "$position" = before ]; then
        printf '%s\n' "$form" >>"$props"
        cat "$SANDBOX/legacy" >>"$props"
        printf '%s\n' "$form" >>"$SANDBOX/expected"
      else
        cat "$SANDBOX/legacy" >>"$props"
        printf '%s' "$form" >>"$props"
        printf '%s' "$form" >>"$SANDBOX/expected"
      fi
      chmod 640 "$props"
      before=$(snapshot)
      reset_fakes
      boot --dry-run
      [ "$status" -eq 0 ]
      [[ $output == *"[dry-run] would update $props"* ]]
      [ "$(snapshot)" = "$before" ]
      [ ! -s "$FAKE_LOG" ]
      boot
      [ "$status" -eq 0 ]
      cmp "$props" "$SANDBOX/expected"
      [ "$(props_model get "$props" extra-keys)" = '[["F1"]]' ]
      [ "$(props_model get "$props" bell-character)" = ignore ]
      [ "$(stat -c %a "$props")" = 640 ]
      [ "$(cat "$props.dotfiles-termux.bak")" = 'precious backup' ]
      [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
      boot
      [ "$status" -eq 0 ]
      cmp "$props" "$SANDBOX/expected"
      [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
    done
  done
}

@test "bootstrap permits nonconflicting properties and preserves selected profile ownership" {
  make_termux
  props=$HOME/.termux/termux.properties
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore\nhide-soft-keyboard-on-startup=false\n# extra-keys=[["F1"]]\nnote=continued\\\nextra-keys=literal\n' >"$props"
  cp "$props" "$SANDBOX/user"
  user_size=$(wc -c <"$SANDBOX/user")
  boot
  [ "$status" -eq 0 ]
  head -c "$user_size" "$props" >"$SANDBOX/retained"
  cmp "$SANDBOX/retained" "$SANDBOX/user"
  [ "$(props_model get "$props" hide-soft-keyboard-on-startup)" = false ]
  [ "$(props_model get "$props" note)" = 'continuedextra-keys=literal' ]
  [ "$(count_calls '^termux-reload-settings$')" -eq 1 ]
  cp "$props" "$SANDBOX/intact"
  reset_fakes
  boot
  [ "$status" -eq 0 ]
  cmp "$props" "$SANDBOX/intact"
  [ ! -s "$FAKE_LOG" ]
  run "$FM" profile apply fold-cover
  [ "$status" -eq 0 ]
  printf '%s\n' 'extra\u002dkeys=[["F1"]]' >>"$props"
  for ownership in selected edited; do
    if [ "$ownership" = edited ]; then
      sed -i '/^# fm-profile:/i # custom profile' "$props"
    fi
    cp "$props" "$SANDBOX/owned"
    reset_fakes
    boot
    [ "$status" -eq 0 ]
    cmp "$props" "$SANDBOX/owned"
    [ "$(props_model get "$props" extra-keys)" = '[["F1"]]' ]
    [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
  done
}

@test "bootstrap uses profile unsafe-input refusals before adding any properties block" {
  make_termux
  props=$HOME/.termux/termux.properties
  mkdir -p "$HOME/.termux"
  forms=($'# preferences\rextra-keys=[["F1"]]\r' $'\u2003extra-keys=[["F1"]]\n' $'extra-\\\n\nkeys=[["F1"]]\n' $'\\\n# note\\\nextra-keys=[["F1"]]\n' $'note=value\\\n' $'# >>> dotfiles-termux >>>\nextra-keys=[["F1"]]\n')
  for form in "${forms[@]}"; do
    printf '%s' "$form" >"$props"
    chmod 640 "$props"
    cp "$props" "$SANDBOX/unsafe"
    identity=$(stat -c '%i %a %u %g' "$props")
    reset_fakes
    boot --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *"leaving it untouched"* ]]
    cmp "$props" "$SANDBOX/unsafe"
    [ ! -s "$FAKE_LOG" ]
    boot
    [ "$status" -eq 0 ]
    cmp "$props" "$SANDBOX/unsafe"
    [ "$(stat -c '%i %a %u %g' "$props")" = "$identity" ]
    [ ! -e "$props.dotfiles-termux.bak" ]
    [ "$(count_calls '^termux-reload-settings$')" -eq 0 ]
  done
}

# --- --dev: check tools --------------------------------------------------------

BATS_PIN=f7defb94362f2053a3e73d13086a167448ea9133

@test "without --dev no check tools are installed and git is never called" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq python$')" -eq 1 ]
  [ "$(count_calls '^git ')" -eq 0 ]
  [ ! -e "$HOME/.local" ]
  [[ $output != *"make check"* ]]
}

@test "--dev installs the check packages and the pinned bats into ~/.local" {
  make_termux
  boot --dev
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq python shellcheck git make clang$')" -eq 1 ]
  [ "$(count_calls '^git -c advice.detachedHead=false clone --quiet --depth 1 --branch v1.10.0 https://github.com/bats-core/bats-core.git ')" -eq 1 ]
  [ "$(count_calls '^git -C .* rev-parse HEAD$')" -eq 1 ]
  [ "$("$HOME/.local/bin/bats" --version)" = "Bats 1.10.0" ]
  [[ $output == *"installed bats 1.10.0 at $HOME/.local/bin/bats"* ]]
  # shellcheck disable=SC2016 # the literal hint bootstrap prints
  [[ $output == *'PATH="$HOME/.local/bin:$PATH" make check'* ]]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--dev rerun installs nothing and fetches nothing" {
  make_termux
  boot --dev
  [ "$status" -eq 0 ]
  reset_fakes
  boot --dev
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg ')" -eq 0 ]
  [ "$(count_calls '^git ')" -eq 0 ]
  [[ $output == *"bats 1.10.0 is already installed"* ]]
}

@test "--dev refuses a bats tag that does not resolve to the pinned commit" {
  make_termux
  FAKE_GIT_HEAD=0000000000000000000000000000000000000000 boot --dev
  [ "$status" -eq 1 ]
  [[ $output == *"resolved to commit 0000000000000000000000000000000000000000, expected $BATS_PIN; nothing was installed"* ]]
  [ ! -e "$HOME/.local" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--dev reports a failed fetch and installs nothing" {
  make_termux
  FAKE_GIT_FAIL=1 boot --dev
  [ "$status" -eq 1 ]
  [[ $output == *"could not fetch bats v1.10.0; nothing was installed"* ]]
  [ ! -e "$HOME/.local" ]
}

@test "--dev leaves an existing bats of another version alone" {
  make_termux
  mkdir -p "$HOME/.local/bin"
  printf '#!/bin/sh\necho "Bats 1.11.0"\n' >"$HOME/.local/bin/bats"
  chmod +x "$HOME/.local/bin/bats"
  before=$(cksum <"$HOME/.local/bin/bats")
  boot --dev
  [ "$status" -eq 0 ]
  [[ $output == *"exists and is not Bats 1.10.0; leaving it alone"* ]]
  [ "$(count_calls '^git ')" -eq 0 ]
  [ "$(cksum <"$HOME/.local/bin/bats")" = "$before" ]
}

@test "--dev --dry-run plans the check tools and changes nothing" {
  make_termux
  boot --dry-run --dev
  [ "$status" -eq 0 ]
  [[ $output == *"[dry-run] would: installing packages: zsh openssh termux-api jq python shellcheck git make clang"* ]]
  [[ $output == *"[dry-run] would install bats v1.10.0 (commit $BATS_PIN) from https://github.com/bats-core/bats-core.git into $HOME/.local"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}

# --- --herdr: Herdr client and prompt -------------------------------------------

HERDR_PIN=17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c

# A private checkout whose herdr pin is the fake payload's checksum, so the
# real download/verify/install path runs against the fake curl.
checkout_pinned_to_fake_herdr() {
  make_root "$SANDBOX/checkout"
  sum=$(printf '%s\n' "${FAKE_CURL_PAYLOAD:-fake herdr binary}" | sha256sum | cut -d' ' -f1)
  sed "s/^HERDR_SHA256=.*/HERDR_SHA256=$sum/" "$REPO/bootstrap.sh" >"$SANDBOX/checkout/bootstrap.sh"
  BOOT=$SANDBOX/checkout/bootstrap.sh
}

@test "the herdr pin is the reviewed v0.9.5 aarch64 release" {
  grep -qx 'HERDR_VERSION=v0.9.5' "$REPO/bootstrap.sh"
  grep -qx 'HERDR_URL=https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-aarch64' "$REPO/bootstrap.sh"
  grep -qx "HERDR_SHA256=$HERDR_PIN" "$REPO/bootstrap.sh"
}

@test "without --herdr nothing is downloaded and no prompt config is written" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  [ "$(count_calls '^curl ')" -eq 0 ]
  [ ! -e "$HOME/.local/bin/herdr" ]
  [ ! -e "$HOME/.config/starship.toml" ]
  [ ! -e "$HOME/.config/herdr" ]
  [[ $output != *"herdr --remote"* ]]
}

@test "--herdr installs starship, curl, the verified herdr and both configs" {
  make_termux
  checkout_pinned_to_fake_herdr
  FAKE_ARCH=aarch64 boot --herdr
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq python starship curl$')" -eq 1 ]
  [ "$(count_calls "^curl -fsSL --proto =https --tlsv1.2 -o .* https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-aarch64$")" -eq 1 ]
  [ "$(cat "$HOME/.local/bin/herdr")" = 'fake herdr binary' ]
  [ "$(stat -c %a "$HOME/.local/bin/herdr")" = 755 ]
  [ "$(cd "$HOME/.local/bin" && find . -mindepth 1 -printf '%f\n')" = herdr ]
  cmp "$REPO/config/starship.toml" "$HOME/.config/starship.toml"
  [ "$(stat -c %a "$HOME/.config/starship.toml")" = 600 ]
  cmp "$REPO/config/herdr.toml" "$HOME/.config/herdr/config.toml"
  [ "$(stat -c %a "$HOME/.config/herdr/config.toml")" = 600 ]
  [[ $output == *"installed herdr v0.9.5 at $HOME/.local/bin/herdr"* ]]
  [[ $output == *"~/.ssh/config, which this script never edits"* ]]
  [ ! -e "$HOME/.ssh" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--herdr rerun downloads nothing and keeps both files" {
  make_termux
  checkout_pinned_to_fake_herdr
  FAKE_ARCH=aarch64 boot --herdr
  [ "$status" -eq 0 ]
  before=$(tree_sum "$HOME")
  reset_fakes
  FAKE_ARCH=aarch64 boot --herdr
  [ "$status" -eq 0 ]
  [ "$(count_calls '^(pkg|curl) ')" -eq 0 ]
  [[ $output == *"herdr v0.9.5 is already installed"* ]]
  [[ $output == *"starship.toml exists; leaving it untouched"* ]]
  [[ $output == *"herdr/config.toml exists; leaving it untouched"* ]]
  [ "$(tree_sum "$HOME")" = "$before" ]
}

@test "--herdr writes the Herdr config to HERDR_CONFIG_PATH when it is set" {
  make_termux
  checkout_pinned_to_fake_herdr
  export HERDR_CONFIG_PATH=$SANDBOX/elsewhere/herdr.toml
  FAKE_ARCH=aarch64 boot --herdr
  [ "$status" -eq 0 ]
  cmp "$REPO/config/herdr.toml" "$HERDR_CONFIG_PATH"
  [ ! -e "$HOME/.config/herdr" ]
}

@test "--herdr refuses a download whose checksum is not the pin" {
  make_termux
  FAKE_ARCH=aarch64 boot --herdr
  [ "$status" -eq 1 ]
  [[ $output == *"expected $HERDR_PIN; nothing was installed"* ]]
  [ ! -e "$HOME/.local/bin/herdr" ]
  [ -z "$(ls -A "$HOME/.local/bin" 2>/dev/null)" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--herdr reports a failed download and installs nothing" {
  make_termux
  checkout_pinned_to_fake_herdr
  FAKE_ARCH=aarch64 FAKE_CURL_FAIL=1 boot --herdr
  [ "$status" -eq 1 ]
  [[ $output == *"could not download herdr v0.9.5; nothing was installed"* ]]
  [ ! -e "$HOME/.local/bin/herdr" ]
}

@test "--herdr skips herdr on a non-aarch64 device and still sets up the prompt" {
  make_termux
  checkout_pinned_to_fake_herdr
  FAKE_ARCH=x86_64 boot --herdr
  [ "$status" -eq 0 ]
  [[ $output == *"pinned for aarch64, this device is x86_64; herdr was not installed"* ]]
  [ "$(count_calls '^curl ')" -eq 0 ]
  [ ! -e "$HOME/.local/bin/herdr" ]
  [ -f "$HOME/.config/starship.toml" ]
}

@test "--herdr leaves an existing herdr, starship and Herdr config alone" {
  make_termux
  checkout_pinned_to_fake_herdr
  mkdir -p "$HOME/.local/bin" "$HOME/.config/herdr"
  printf 'my own herdr\n' >"$HOME/.local/bin/herdr"
  printf '%s\n' 'format = "custom"' >"$HOME/.config/starship.toml"
  printf '%s\n' 'onboarding = true' >"$HOME/.config/herdr/config.toml"
  before=$(tree_sum "$HOME/.local")$(cksum <"$HOME/.config/starship.toml")$(cksum <"$HOME/.config/herdr/config.toml")
  FAKE_ARCH=aarch64 boot --herdr
  [ "$status" -eq 0 ]
  [[ $output == *"is not the pinned herdr v0.9.5; leaving it alone"* ]]
  [ "$(count_calls '^curl ')" -eq 0 ]
  [ "$(tree_sum "$HOME/.local")$(cksum <"$HOME/.config/starship.toml")$(cksum <"$HOME/.config/herdr/config.toml")" = "$before" ]
}

@test "--herdr --dry-run plans everything and changes nothing" {
  make_termux
  FAKE_ARCH=aarch64 boot --dry-run --herdr
  [ "$status" -eq 0 ]
  [[ $output == *"[dry-run] would: installing packages: zsh openssh termux-api jq python starship curl"* ]]
  [[ $output == *"[dry-run] would install herdr v0.9.5 (sha256 $HERDR_PIN) from https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-aarch64 into $HOME/.local/bin/herdr"* ]]
  [[ $output == *"[dry-run] would create $HOME/.config/starship.toml from config/starship.toml"* ]]
  [[ $output == *"[dry-run] would create $HOME/.config/herdr/config.toml from config/herdr.toml"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}

@test "--dev and --herdr together install both package sets once" {
  make_termux
  checkout_pinned_to_fake_herdr
  FAKE_ARCH=aarch64 boot --dev --herdr
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq python shellcheck git make clang starship curl$')" -eq 1 ]
  [ -x "$HOME/.local/bin/bats" ] && [ -x "$HOME/.local/bin/herdr" ]
}

# --- the installed zsh config: ~/.local/bin and starship ---------------------------

@test "the zsh config adds ~/.local/bin only when it exists, after fm" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  make_termux
  boot
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2016 # the script is zsh code, expanded by zsh
  probe='. "$HOME/.zshrc"; print -r -- "${path[1]}|${path[2]}"; print -r -- ${#${(M)path:#$HOME/.local/bin}}'
  run env -i HOME="$HOME" PATH="$PATH" "$ZSH_BIN" -f -c "$probe"
  [ "$status" -eq 0 ]
  [[ ${lines[0]} == "$REPO/bin|"* ]]
  [ "${lines[1]}" = 0 ]
  mkdir -p "$HOME/.local/bin"
  run env -i HOME="$HOME" PATH="$PATH" "$ZSH_BIN" -f -c "$probe"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$REPO/bin|$HOME/.local/bin" ]
  [ "${lines[1]}" = 1 ]
}

@test "the zsh config starts starship only when it and its config are present" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  make_termux
  boot
  [ "$status" -eq 0 ]
  mkdir -p "$SANDBOX/starship-bin"
  # shellcheck disable=SC2016 # literal fake script, expanded only when it runs
  printf '#!/bin/sh\n[ "$1 $2" = "init zsh" ] && echo "print -r -- starship-initialized"\n' >"$SANDBOX/starship-bin/starship"
  chmod +x "$SANDBOX/starship-bin/starship"
  # shellcheck disable=SC2016 # the script is zsh code, expanded by zsh
  probe='. "$HOME/.zshrc"; print -r -- done'
  run env -i HOME="$HOME" PATH="$PATH" "$ZSH_BIN" -f -c "$probe"
  [ "$output" = "done" ]
  run env -i HOME="$HOME" PATH="$SANDBOX/starship-bin:$PATH" "$ZSH_BIN" -f -c "$probe"
  [ "$output" = "done" ]
  mkdir -p "$HOME/.config"
  cp "$REPO/config/starship.toml" "$HOME/.config/starship.toml"
  run env -i HOME="$HOME" PATH="$SANDBOX/starship-bin:$PATH" "$ZSH_BIN" -f -c "$probe"
  [ "$output" = $'starship-initialized\ndone' ]
}

@test "the real starship prompt keeps terminal modes and key bindings" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  command -v script >/dev/null || skip "script not installed"
  real_starship=$(PATH=${TERMUX_SYSTEM_BIN:+$TERMUX_SYSTEM_BIN:}/usr/bin:/bin command -v starship) || skip "starship not installed"
  make_termux
  boot
  [ "$status" -eq 0 ]
  mkdir -p "$SANDBOX/starship-bin" "$HOME/.config"
  ln -s "$real_starship" "$SANDBOX/starship-bin/starship"
  cp "$REPO/config/starship.toml" "$HOME/.config/starship.toml"
  cat >"$SANDBOX/probe.zsh" <<'PROBE'
before_tty=$(stty -g) || exit 1
before_keys=$(bindkey -L) || exit 1
. "$HOME/.zshrc" || exit 1
(( ${precmd_functions[(I)prompt_starship_precmd]} )) || exit 2
[[ $before_tty == $(stty -g) && $before_keys == $(bindkey -L) ]] || exit 1
stty -a | grep -q 'intr = \^C;' || exit 1
stty -a | grep -q 'lnext = \^V;' || exit 1
print -r -- preserved
PROBE
  run env PATH="$SANDBOX/starship-bin:$PATH" script -q -e -c "$ZSH_BIN -f -i $SANDBOX/probe.zsh" /dev/null
  [ "$status" -eq 0 ]
  [[ $output == *preserved* ]]
}

# --- --claude: Claude Code through claude-code-termux --------------------------

CLAUDE_DEB_PIN=2ec95c145da5c193c7d41d8021e1f808c98e30f848859ade6818c1335a3a0945
CLAUDE_INSTALL_PIN=fe31165565ec0c0bfefdbc2ac3503056cab570c282f74eefc4a3f70f32b858e9
CLAUDE_DEB_URL=https://github.com/gtbuchanan/claude-code-termux/releases/download/v2026.11.104/claude-code-termux_2026.11.104_aarch64.deb

# A private checkout whose claude pins are the fake payloads' checksums, so the
# real download/verify/install path runs against the fake curl.
checkout_pinned_to_fake_claude() {
  make_root "$SANDBOX/checkout"
  deb_sum=$(printf '%s\n' "${FAKE_CURL_DEB_PAYLOAD:-fake claude deb}" | sha256sum | cut -d' ' -f1)
  FAKE_LOG=$SANDBOX/payload.log "$FIXTURES/curl" -o "$SANDBOX/install.payload" https://x.test/install.sh
  inst_sum=$(sha256sum <"$SANDBOX/install.payload" | cut -d' ' -f1)
  sed -e "s/^CLAUDE_DEB_SHA256=.*/CLAUDE_DEB_SHA256=$deb_sum/" \
    -e "s/^CLAUDE_INSTALL_SHA256=.*/CLAUDE_INSTALL_SHA256=$inst_sum/" \
    "$REPO/bootstrap.sh" >"$SANDBOX/checkout/bootstrap.sh"
  BOOT=$SANDBOX/checkout/bootstrap.sh
}

@test "the claude pins are the reviewed claude-code-termux v2026.11.104 release" {
  grep -qx 'CLAUDE_TERMUX_VERSION=v2026.11.104' "$REPO/bootstrap.sh"
  grep -qx "CLAUDE_DEB_URL=$CLAUDE_DEB_URL" "$REPO/bootstrap.sh"
  grep -qx "CLAUDE_DEB_SHA256=$CLAUDE_DEB_PIN" "$REPO/bootstrap.sh"
  grep -qx 'CLAUDE_INSTALL_URL=https://raw.githubusercontent.com/gtbuchanan/claude-code-termux/e1e690d9d337896539b798b9a65758f1f27ba762/install.sh' "$REPO/bootstrap.sh"
  grep -qx "CLAUDE_INSTALL_SHA256=$CLAUDE_INSTALL_PIN" "$REPO/bootstrap.sh"
}

@test "without --claude nothing about Claude Code runs" {
  make_termux
  boot
  [ "$status" -eq 0 ]
  refute grep -E '^(curl|claude-install) ' "$FAKE_LOG"
  [[ $output != *claude-code-termux* ]]
}

@test "--claude verifies both pinned files, then runs the installer on the verified .deb" {
  make_termux
  checkout_pinned_to_fake_claude
  FAKE_ARCH=aarch64 boot --claude
  [ "$status" -eq 0 ]
  [ "$(count_calls '^pkg install -y zsh openssh termux-api jq python curl bash$')" -eq 1 ]
  [ "$(count_calls "^curl -fsSL --proto =https --tlsv1.2 -o .* $CLAUDE_DEB_URL\$")" -eq 1 ]
  [ "$(count_calls '^curl -fsSL --proto =https --tlsv1.2 -o .* https://raw.githubusercontent.com/gtbuchanan/claude-code-termux/e1e690d9d337896539b798b9a65758f1f27ba762/install.sh$')" -eq 1 ]
  grep -qE '^claude-install .*/claude-code-termux_2026\.11\.104_aarch64\.deb fake claude deb$' "$FAKE_LOG"
  [[ $output == *"installed claude-code-termux v2026.11.104; run claude to sign in"* ]]
  [[ $output == *"claude-code-termux-update"* ]]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--claude refuses a .deb or install.sh whose checksum is not the pin, before running anything" {
  make_termux
  checkout_pinned_to_fake_claude
  FAKE_ARCH=aarch64 FAKE_CURL_DEB_PAYLOAD='tampered deb' boot --claude
  [ "$status" -eq 1 ]
  [[ $output == *"claude-code-termux v2026.11.104 has sha256 "*"; nothing was installed"* ]]
  refute grep '^claude-install' "$FAKE_LOG"
  reset_fakes
  # shellcheck disable=SC2016 # the fake installer expands $FAKE_LOG itself
  FAKE_ARCH=aarch64 FAKE_CURL_INSTALL_PAYLOAD='echo tampered-installer >>"$FAKE_LOG"' boot --claude
  [ "$status" -eq 1 ]
  [[ $output == *"the claude-code-termux install.sh has sha256 "*"; nothing was installed"* ]]
  refute grep -E '^(claude-install|tampered-installer)' "$FAKE_LOG"
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--claude reports a failed download or installer and stops" {
  make_termux
  checkout_pinned_to_fake_claude
  FAKE_ARCH=aarch64 FAKE_CURL_FAIL=1 boot --claude
  [ "$status" -eq 1 ]
  [[ $output == *"could not download claude-code-termux v2026.11.104; nothing was installed"* ]]
  export FAKE_CURL_INSTALL_PAYLOAD='exit 3'
  checkout_pinned_to_fake_claude
  reset_fakes
  FAKE_ARCH=aarch64 boot --claude
  [ "$status" -eq 1 ]
  [[ $output == *"the claude-code-termux installer failed"* ]]
}

@test "--claude leaves an installed claude-code-termux alone and skips other devices" {
  make_termux
  checkout_pinned_to_fake_claude
  FAKE_ARCH=aarch64 FAKE_PREINSTALLED='claude-code-termux' boot --claude
  [ "$status" -eq 0 ]
  [[ $output == *"claude-code-termux is already installed; update it with claude-code-termux-update"* ]]
  [ "$(count_calls '^curl ')" -eq 0 ]
  reset_fakes
  FAKE_ARCH=x86_64 boot --claude
  [ "$status" -eq 0 ]
  [[ $output == *"is for aarch64, this device is x86_64; Claude Code was not installed"* ]]
  [ "$(count_calls '^curl ')" -eq 0 ]
  reset_fakes
  FAKE_ARCH=aarch64 TERMUX_VERSION=googleplay.2026.11.01 boot --claude
  [ "$status" -eq 0 ]
  [[ $output == *"Google Play build of Termux cannot run Claude Code"* ]]
  [ "$(count_calls '^curl ')" -eq 0 ]
}

@test "--claude --dry-run plans the install and changes nothing" {
  make_termux
  FAKE_ARCH=aarch64 boot --dry-run --claude
  [ "$status" -eq 0 ]
  [[ $output == *"[dry-run] would: installing packages: zsh openssh termux-api jq python curl bash"* ]]
  [[ $output == *"[dry-run] would install claude-code-termux v2026.11.104 (deb sha256 $CLAUDE_DEB_PIN, install.sh sha256 $CLAUDE_INSTALL_PIN); it enables the glibc-repo package source"* ]]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(home_listing)" ]
}
