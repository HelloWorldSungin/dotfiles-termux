#!/usr/bin/env bats

# fm profile: explicit Termux presets. Every test runs the real bin/fm and
# bootstrap.sh as subprocesses against a sandbox HOME and fake Termux commands;
# rendered files are read back through the Termux settings model in
# tests/termux_props.py. Nothing here proves how a real Fold or tablet behaves.

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # literal property text is deliberately unexpanded
load helpers
ZSH_BIN=$(command -v zsh || true)

COVER_1='ESC TAB CTRL ALT UP^PGUP KEYBOARD'
COVER_2='-^| / LEFT^HOME DOWN^PGDN RIGHT^END BKSP'
DEX_1='ESC TAB CTRL ALT -^| / LEFT^HOME DOWN^PGDN UP^PGUP RIGHT^END'
TABLET_1='ESC / -^| HOME UP END PGUP DRAWER'
TABLET_2='TAB CTRL ALT LEFT DOWN RIGHT PGDN BKSP'
FOLD_1='ESC PASTE^/ -^| HOME UP^PGUP END^PGDN DRAWER'
FOLD_2='TAB CTRL ALT LEFT DOWN RIGHT KEYBOARD'
DEFAULT_1='ESC / -^| HOME UP END PGUP'
DEFAULT_2='TAB CTRL ALT LEFT DOWN RIGHT PGDN'

setup() {
  setup_sandbox
  setup_bootstrap
  make_termux
  PROPS=$HOME/.termux/termux.properties
  BOOT=$REPO/bootstrap.sh
}

teardown() {
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

profile() { run "$FM" profile "$@"; }
# pline "SUBCOMMAND WORDS": the same with the words split, for table-driven tests.
pline() {
  # shellcheck disable=SC2086 # deliberate word split
  run "$FM" profile $1
}
boot() { run bootstrap_entry "$BOOT" "$@"; }
reloads() { count_calls '^termux-reload-settings$'; }
block_count() { grep -c -x -F '# >>> dotfiles-termux >>>' "$PROPS" || true; }
sum_of() { cksum <"$1"; }

# assert_layout NAME [loose]: the file configures exactly NAME's keys, as the
# model reads it. Unknown properties are rejected unless "loose" (user files may
# hold anything Termux ignores).
assert_layout() {
  if [ "${2:-}" = allow-unknown-keys ]; then run props_model layout "$PROPS"; else run props_model --strict layout "$PROPS"; fi
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  case $1 in
    fold-cover) [ "$output" = "$COVER_1"$'\n'"$COVER_2" ] ;;
    fold-dex) [ "$output" = "$DEX_1" ] ;;
    tablet) [ "$output" = "$TABLET_1"$'\n'"$TABLET_2" ] ;;
    fold) [ "$output" = "$FOLD_1"$'\n'"$FOLD_2" ] ;;
    default) [ "$output" = "$DEFAULT_1"$'\n'"$DEFAULT_2" ] ;;
    *) return 1 ;;
  esac
}

# --- listing, preview, usage --------------------------------------------

@test "list names every preset; show prints the exact block without writing anything" {
  profile list
  [ "$status" -eq 0 ]
  for name in fold-cover fold-dex fold tablet; do
    [[ $output == *"$name "* ]]
  done
  [ "${#lines[@]}" -eq 4 ]
  [[ $output == *"Galaxy Z Fold cover"* && $output == *"DeX"* && $output == *"Xiaomi Pad 8 Pro"* ]]
  profile show fold-dex
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '# >>> dotfiles-termux >>>' ]
  [[ ${lines[1]} == '# fm-profile: fold-dex '* ]]
  [ "${lines[-1]}" = '# <<< dotfiles-termux <<<' ]
  [ ! -e "$HOME/.termux" ]
  [ ! -s "$FAKE_LOG" ]
}

@test "usage mistakes and unsafe names are exit 2 with no effects" {
  profile
  [ "$status" -eq 2 ]
  for bad in '' default nosuch ../fold-dex 'a/b' Fold-dex 'fold dex' -x 'x;y' "$(printf 'a\nb')" "$(printf 'x%.0s' $(seq 40))"; do
    profile apply "$bad"
    [ "$status" -eq 2 ] || { echo "accepted apply: $bad"; return 1; }
    profile show "$bad"
    [ "$status" -eq 2 ] || { echo "accepted show: $bad"; return 1; }
  done
  profile apply fold-dex tablet
  [ "$status" -eq 2 ]
  profile apply
  [ "$status" -eq 2 ]
  profile apply fold-dex --force
  [ "$status" -eq 2 ]
  profile reset fold-dex
  [ "$status" -eq 2 ]
  profile status extra
  [ "$status" -eq 2 ]
  profile frobnicate
  [ "$status" -eq 2 ]
  [ ! -e "$HOME/.termux" ]
  [ ! -s "$FAKE_LOG" ]
}

@test "apply and reset refuse outside Termux; list, show and status still work" {
  unset FAKE_ANDROID
  profile apply fold-dex
  [ "$status" -eq 6 ]
  [[ $output == *"only runs inside Termux"* ]]
  profile reset
  [ "$status" -eq 6 ]
  [ ! -e "$HOME/.termux" ]
  profile list
  [ "$status" -eq 0 ]
  profile show tablet
  [ "$status" -eq 0 ]
  profile status
  [ "$status" -eq 0 ]
  [[ $output == *"state: absent"* ]]
}

# --- what each preset configures ----------------------------------------

@test "each preset renders the layout it documents, through the Termux settings model" {
  for name in fold-cover fold-dex fold tablet; do
    rm -rf "$HOME/.termux"
    reset_fakes
    profile apply "$name"
    [ "$status" -eq 0 ] || { echo "$name: $output"; return 1; }
    assert_layout "$name"
    [ "$(reloads)" -eq 1 ]
    [ "$(stat -c %a "$PROPS")" = 600 ]
    [ "$(block_count)" -eq 1 ]
    profile status
    [ "$status" -eq 0 ]
    [[ $output == *"profile: $name"* && $output == *"state: intact"* ]]
  done
  rm -rf "$HOME/.termux"
  profile apply fold-dex
  run props_model --strict keys "$PROPS"
  [ "$output" = $'extra-keys\nhide-soft-keyboard-on-startup' ]
  [ "$(props_model get "$PROPS" hide-soft-keyboard-on-startup)" = true ]
  rm -rf "$HOME/.termux"
  profile apply fold-cover
  run props_model --strict keys "$PROPS"
  [ "$output" = extra-keys ]
}

@test "no preset can change what Ctrl+C or Ctrl+V sends" {
  for name in fold-cover fold-dex fold tablet; do
    rm -rf "$HOME/.termux"
    profile apply "$name"
    [ "$status" -eq 0 ]
    # CTRL stays one plain key (the model rejects a second one), no macro can
    # synthesize a key combination, and only extra-keys layout and the
    # soft-keyboard startup option are set: no shortcut, back-key, volume-key,
    # char-input or Ctrl+Space setting can reinterpret the control keys.
    run props_model --strict layout "$PROPS"
    [ "$status" -eq 0 ]
    [[ $output == *CTRL* && $output == *ALT* && $output != *MACRO* ]]
    run props_model --strict keys "$PROPS"
    for key in $output; do
      case $key in
        extra-keys | hide-soft-keyboard-on-startup) ;;
        *) echo "$name sets $key, which could change what the control keys send"; return 1 ;;
      esac
    done
  done
}

@test "after a profile the installed zsh keeps Ctrl+C as intr and Ctrl+V as lnext" {
  [ -n "$ZSH_BIN" ] || skip "zsh not installed"
  command -v script >/dev/null || skip "script not installed"
  boot
  [ "$status" -eq 0 ]
  profile apply fold-dex
  [ "$status" -eq 0 ]
  cat >"$SANDBOX/probe.zsh" <<'PROBE'
before_tty=$(stty -g) || exit 1
before_keys=$(bindkey -L) || exit 1
. "$HOME/.zshrc" || exit 1
[[ $before_tty == $(stty -g) && $before_keys == $(bindkey -L) ]] || exit 1
stty -a | grep -q 'intr = \^C;' || exit 1
stty -a | grep -q 'lnext = \^V;' || exit 1
print -r -- preserved
PROBE
  run script -q -e -c "$ZSH_BIN -f -i $SANDBOX/probe.zsh" /dev/null
  [ "$status" -eq 0 ]
  [[ $output == *preserved* ]]
}

# --- preservation, reselection and reversal -----------------------------

@test "apply keeps every unmanaged byte, reselection swaps only the block, reset restores the file" {
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore\r\n# café ✓ my comment\n\nextra-keys-text-all-caps = true\nterminal-margin-horizontal : 6\n' >"$PROPS"
  cp "$PROPS" "$SANDBOX/original"
  original_size=$(wc -c <"$SANDBOX/original")
  for name in fold-cover fold-dex tablet fold-cover; do
    profile apply "$name"
    [ "$status" -eq 0 ] || { echo "$name: $output"; return 1; }
    [ "$(block_count)" -eq 1 ]
    assert_layout "$name"
    [ "$(head -c "$original_size" "$PROPS" | cksum)" = "$(cksum <"$SANDBOX/original")" ]
    [ "$(props_model get "$PROPS" bell-character)" = ignore ]
    [ "$(props_model get "$PROPS" terminal-margin-horizontal)" = 6 ]
    [ "$(props_model get "$PROPS" extra-keys-text-all-caps)" = true ]
  done
  # The first change saved the original once; later changes never rewrote it.
  cmp "$PROPS.dotfiles-termux.bak" "$SANDBOX/original"
  profile reset
  [ "$status" -eq 0 ]
  cmp "$PROPS" "$SANDBOX/original"
  cmp "$PROPS.dotfiles-termux.bak" "$SANDBOX/original"
  [ "$(props_model get "$PROPS" bell-character)" = ignore ]
  [ "$(reloads)" -eq 5 ]
  profile status
  [ "$status" -eq 0 ]
  [[ $output == *"profile: none"* && $output == *"state: absent"* ]]
}

@test "reselecting the same profile is a no-op: no write, no backup, no reload" {
  profile apply tablet
  [ "$status" -eq 0 ]
  before=$(stat -c '%i %Y' "$PROPS"; cksum <"$PROPS")
  reset_fakes
  profile apply tablet
  [ "$status" -eq 0 ]
  [[ $output == *"already applied"* ]]
  [ "$(stat -c '%i %Y' "$PROPS"; cksum <"$PROPS")" = "$before" ]
  [ "$(reloads)" -eq 0 ]
  [ ! -e "$PROPS.dotfiles-termux.bak" ]
}

@test "files without a final newline, empty files and file modes are handled safely" {
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore' >"$PROPS"
  chmod 640 "$PROPS"
  profile apply fold-cover
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$PROPS")" = 640 ]
  [ "$(stat -c %a "$PROPS.dotfiles-termux.bak")" = 640 ]
  [ "$(props_model get "$PROPS" bell-character)" = ignore ]
  assert_layout fold-cover
  profile reset
  [ "$status" -eq 0 ]
  [ "$(cat "$PROPS")" = 'bell-character=ignore' ]
  : >"$PROPS"
  profile apply tablet
  [ "$status" -eq 0 ]
  [ "$(head -1 "$PROPS")" = '# >>> dotfiles-termux >>>' ]
  profile reset
  [ "$status" -eq 0 ]
  [ ! -s "$PROPS" ]
}

@test "reset with nothing to remove changes nothing" {
  profile reset
  [ "$status" -eq 0 ]
  [[ $output == *"nothing to reset"* ]]
  [ ! -e "$HOME/.termux" ]
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore\n' >"$PROPS"
  profile reset
  [ "$status" -eq 0 ]
  [ "$(cat "$PROPS")" = 'bell-character=ignore' ]
  [ ! -e "$PROPS.dotfiles-termux.bak" ]
  [ "$(reloads)" -eq 0 ]
}

@test "removed profile options refuse without side effects" {
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore\n' >"$PROPS"
  cp "$PROPS" "$SANDBOX/original"
  for attempt in 'apply default' 'apply fold-dex --dry-run' 'apply --dry-run fold-dex' 'reset --dry-run'; do
    pline "$attempt"
    [ "$status" -eq 2 ]
    cmp "$PROPS" "$SANDBOX/original"
    [ ! -e "$PROPS.dotfiles-termux.bak" ]
  done
  profile apply fold-dex
  [ "$status" -eq 0 ]
  cp "$PROPS" "$SANDBOX/applied"
  before=$(tree_sum "$HOME")
  reset_fakes
  for attempt in 'apply default' 'apply tablet --dry-run' 'reset --dry-run'; do
    pline "$attempt"
    [ "$status" -eq 2 ]
    cmp "$PROPS" "$SANDBOX/applied"
    [ "$(tree_sum "$HOME")" = "$before" ]
  done
  [ "$(reloads)" -eq 0 ]
}

# --- drift: edits inside the block --------------------------------------

@test "a hand edit inside the block is never discarded by apply or reset" {
  profile apply fold-dex
  [ "$status" -eq 0 ]
  sed -i 's/hide-soft-keyboard-on-startup = true/hide-soft-keyboard-on-startup = false/' "$PROPS"
  edited=$(cksum <"$PROPS")
  reset_fakes
  for attempt in 'apply tablet' 'apply fold-dex' 'reset'; do
    pline "$attempt"
    [ "$status" -eq 7 ] || { echo "$attempt: $status $output"; return 1; }
    [[ $output == *"edited"* ]]
    [ "$(cksum <"$PROPS")" = "$edited" ]
  done
  profile status
  [ "$status" -eq 7 ]
  [[ $output == *"profile: fold-dex"* && $output == *"state: edited"* ]]
  [ "$(reloads)" -eq 0 ]
  # bootstrap leaves a chosen profile alone even when it was edited.
  boot
  [ "$status" -eq 0 ]
  [[ $output == *"not the intact bootstrap layout"* ]]
  [ "$(cksum <"$PROPS")" = "$edited" ]
  # Deleting the block by hand is the way out.
  python3 - "$PROPS" <<'PY'
import sys
path = sys.argv[1]
lines = open(path, encoding="utf-8").read().split("\n")
begin = lines.index("# >>> dotfiles-termux >>>")
end = lines.index("# <<< dotfiles-termux <<<")
open(path, "w", encoding="utf-8").write("\n".join(lines[:begin] + lines[end + 1:]))
PY
  profile apply tablet
  [ "$status" -eq 0 ]
  assert_layout tablet
}

@test "a tampered, malformed or foreign header is refused, not repaired" {
  body='x = 1'
  sum=$(printf '%s\n' "$body" | cksum)
  mkdir -p "$HOME/.termux"
  for header in "# fm-profile: fold-dex 1 2" "# fm-profile: fold-dex" "# fm-profile: Fold-Dex $sum" "# fm-profile: fold-dex 1 2 3" "# fm-profile: fold-dex x y" "# fm-profile: future-profile $sum"; do
    printf '# >>> dotfiles-termux >>>\n%s\n%s\n# <<< dotfiles-termux <<<\n' "$header" "$body" >"$PROPS"
    cp "$PROPS" "$SANDBOX/before"
    profile apply tablet
    [ "$status" -eq 7 ] || { echo "accepted: $header"; return 1; }
    profile reset
    [ "$status" -eq 7 ]
    profile status
    [ "$status" -eq 7 ]
    cmp "$PROPS" "$SANDBOX/before"
  done
  [[ $output == *"future-profile"* || $output == *"state:"* ]]
}

@test "the legacy bootstrap block is recognized, replaced and removed only while intact" {
  boot
  [ "$status" -eq 0 ]
  cp "$PROPS" "$SANDBOX/bootstrap-block"
  profile status
  [ "$status" -eq 0 ]
  [[ $output == *"profile: default"* && $output == *"state: intact"* ]]
  profile apply fold-cover
  [ "$status" -eq 0 ]
  assert_layout fold-cover
  profile reset
  [ "$status" -eq 0 ]
  boot
  [ "$status" -eq 0 ]
  cmp "$PROPS" "$SANDBOX/bootstrap-block"
  profile reset
  [ "$status" -eq 0 ]
  [ ! -s "$PROPS" ]
  # A modified default block (edited, or written by another checkout) is not ours to replace.
  cp "$SANDBOX/bootstrap-block" "$PROPS"
  sed -i "s/'ESC'/'ESC','F1'/" "$PROPS"
  cp "$PROPS" "$SANDBOX/modified"
  for attempt in 'apply tablet' 'reset' 'status'; do
    pline "$attempt"
    [ "$status" -eq 7 ]
    [[ $output == *"not this checkout's default layout"* ]]
    [[ $output != *"Run sh bootstrap.sh"* ]]
    cmp "$PROPS" "$SANDBOX/modified"
  done
}

@test "a block from an older checkout is reported outdated and refreshed on request" {
  profile apply fold-dex
  [ "$status" -eq 0 ]
  root=$SANDBOX/newer
  make_root "$root"
  printf "hide-soft-keyboard-on-startup = false\n" >>"$root/config/profiles/fold-dex.properties"
  run "$root/bin/fm" profile status
  [ "$status" -eq 0 ]
  [[ $output == *"state: outdated"* ]]
  reset_fakes
  run "$root/bin/fm" profile apply fold-dex
  [ "$status" -eq 0 ]
  [ "$(props_model get "$PROPS" hide-soft-keyboard-on-startup)" = false ]
  run "$root/bin/fm" profile status
  [[ $output == *"state: intact"* ]]
  [ "$(reloads)" -eq 1 ]
}

# --- unmanaged settings win ---------------------------------------------

@test "an unmanaged setting of an option the preset sets refuses the whole apply" {
  forms=(
    'extra-keys = [["ESC"]]'
    'extra-keys: [["ESC"]]'
    'extra-keys   [["ESC"]]'
    $'\textra-keys\t[["ESC"]]'
    '   extra-keys=[["ESC"]]'
    'extra-keys'
    $'extra-keys = [["ESC"]]\r'
    'extra\-keys = x'
    'extra\u002dkeys = x'
    'extra-keys = x'
    $'extra-keys = [ \\\n  ["ESC"] \\\n]'
  )
  mkdir -p "$HOME/.termux"
  for form in "${forms[@]}"; do
    printf 'bell-character=ignore\n%s\n' "$form" >"$PROPS"
    rm -f "$PROPS.dotfiles-termux.bak"
    cp "$PROPS" "$SANDBOX/before"
    reset_fakes
    profile status
    [ "$status" -eq 7 ]
    [[ $output == *"state: conflict"* && $output == *"line 2 sets extra-keys"* ]]
    profile apply fold-cover
    [ "$status" -eq 7 ] || { echo "accepted: $form"; return 1; }
    [[ $output == *"extra-keys"* && $output == *"line 2"* ]]
    cmp "$PROPS" "$SANDBOX/before"
    [ ! -e "$PROPS.dotfiles-termux.bak" ]
    [ "$(reloads)" -eq 0 ]
  done
}

@test "text that only looks like the option is not a conflict" {
  forms=(
    '#extra-keys = [["ESC"]]'
    '! extra-keys = [["ESC"]]'
    'extra-keys-text-all-caps = true'
    'extra-keysx = 1'
    'my.extra-keys = 1'
    'extra\ keys = 1'
    $'note = first line \\\nextra-keys = [["ESC"]]'
  )
  mkdir -p "$HOME/.termux"
  for form in "${forms[@]}"; do
    printf 'bell-character=ignore\n%s\n' "$form" >"$PROPS"
    profile apply fold-cover
    [ "$status" -eq 0 ] || { echo "refused: $form"; return 1; }
    assert_layout fold-cover allow-unknown-keys
  done
  # The continuation line is part of the other property's value, as Termux reads it.
  [[ $(props_model get "$PROPS" note) == *'extra-keys = [["ESC"]]'* ]]
}

@test "only the options a preset sets are protected: other presets still apply" {
  mkdir -p "$HOME/.termux"
  printf 'hide-soft-keyboard-on-startup = false\n' >"$PROPS"
  profile apply fold-dex
  [ "$status" -eq 7 ]
  [[ $output == *hide-soft-keyboard-on-startup* ]]
  profile apply fold-cover
  [ "$status" -eq 0 ]
  [ "$(props_model get "$PROPS" hide-soft-keyboard-on-startup)" = false ]
}

@test "an option added outside the block after applying is reported, and keeps winning" {
  profile apply fold-dex
  [ "$status" -eq 0 ]
  printf 'extra-keys = [["ESC"]]\n' >>"$PROPS"
  profile status
  [ "$status" -eq 7 ]
  [[ $output == *"state: conflict"* && $output == *"extra-keys"* ]]
  cp "$PROPS" "$SANDBOX/before"
  profile apply tablet
  [ "$status" -eq 7 ]
  cmp "$PROPS" "$SANDBOX/before"
  # The user's later line is what the model, like Termux, reads: ours never overrides it.
  [ "$(props_model get "$PROPS" extra-keys)" = '[["ESC"]]' ]
  # A conflict on an option the block does not set is no obstacle to reselection.
  : >"$PROPS"
  profile apply fold-dex
  printf 'hide-soft-keyboard-on-startup = false\n' >>"$PROPS"
  profile apply fold-cover
  [ "$status" -eq 0 ]
}

# --- unsafe targets ------------------------------------------------------

@test "symlinked, non-regular, and damaged targets are refused without changes" {
  mkdir -p "$HOME/.termux"
  printf 'real = 1\n' >"$SANDBOX/real.properties"
  ln -s "$SANDBOX/real.properties" "$PROPS"
  for attempt in 'apply tablet' 'reset' 'status'; do
    pline "$attempt"
    [ "$status" -eq 7 ]
    [[ $output == *"symlink"* ]]
  done
  [ "$(cat "$SANDBOX/real.properties")" = 'real = 1' ]
  [ -L "$PROPS" ]
  rm "$PROPS"
  mkdir "$PROPS"
  profile apply tablet
  [ "$status" -eq 7 ]
  [[ $output == *"not a readable regular file"* ]]
  rmdir "$PROPS"
  for damaged in \
    '# >>> dotfiles-termux >>>\nx = 1\n' \
    'x = 1\n# <<< dotfiles-termux <<<\n' \
    '# <<< dotfiles-termux <<<\nx = 1\n# >>> dotfiles-termux >>>\n' \
    '# >>> dotfiles-termux >>>\n# <<< dotfiles-termux <<<\n# >>> dotfiles-termux >>>\n# <<< dotfiles-termux <<<\n'; do
    printf '%b' "$damaged" >"$PROPS"
    cp "$PROPS" "$SANDBOX/before"
    for attempt in 'apply tablet' 'reset' 'status'; do
      pline "$attempt"
      [ "$status" -eq 7 ]
      [[ $output == *"markers"* ]]
    done
    cmp "$PROPS" "$SANDBOX/before"
  done
  [ ! -e "$PROPS.dotfiles-termux.bak" ]
  [ "$(reloads)" -eq 0 ]
}

@test "an XDG settings file Termux would stop reading is never hidden by a new primary file" {
  mkdir -p "$HOME/.config/termux"
  printf 'bell-character=ignore\n' >"$HOME/.config/termux/termux.properties"
  profile apply tablet
  [ "$status" -eq 7 ]
  [[ $output == *".config/termux/termux.properties"* ]]
  [ ! -e "$HOME/.termux" ]
  profile status
  [ "$status" -eq 7 ]
  [[ $output == *"state: shadowed"* ]]
  boot
  [ "$status" -eq 0 ]
  [[ $output == *"would hide"* && $output == *".config/termux/termux.properties"* ]]
  [ ! -e "$HOME/.termux/termux.properties" ]
  [ "$(cat "$HOME/.config/termux/termux.properties")" = 'bell-character=ignore' ]
  # Once a primary file exists Termux reads it, so a profile can be applied to it.
  mkdir -p "$HOME/.termux"
  : >"$PROPS"
  profile apply tablet
  [ "$status" -eq 0 ]
}

@test "a failed write leaves the original and no temporary file behind" {
  [ "$(id -u)" -ne 0 ] || skip "directory permissions do not bind root"
  mkdir -p "$HOME/.termux"
  printf 'bell-character=ignore\n' >"$PROPS"
  chmod a-w "$HOME/.termux"
  profile apply tablet
  [ "$status" -eq 1 ]
  [[ $output == *"nothing was changed"* ]]
  chmod u+w "$HOME/.termux"
  [ "$(cat "$PROPS")" = 'bell-character=ignore' ]
  [ -z "$(find "$HOME/.termux" -name '.termux.properties.*')" ]
  [ "$(reloads)" -eq 0 ]
}

@test "a failing reload is a warning: the profile is still written" {
  export FAKE_RELOAD_FAIL=1
  profile apply tablet
  [ "$status" -eq 0 ]
  [[ $output == *"termux-reload-settings failed"* ]]
  assert_layout tablet
}

# --- paths, identity, bootstrap ------------------------------------------

@test "a HOME with spaces, quotes and Unicode works end to end" {
  export HOME="$SANDBOX/ho me ✓ 'q' \$x"
  mkdir -p "$HOME/.termux"
  PROPS=$HOME/.termux/termux.properties
  printf '# ünï\nbell-character=ignore\n' >"$PROPS"
  cp "$PROPS" "$SANDBOX/original"
  profile apply fold-dex
  [ "$status" -eq 0 ]
  assert_layout fold-dex
  profile apply tablet
  [ "$status" -eq 0 ]
  assert_layout tablet
  profile reset
  [ "$status" -eq 0 ]
  cmp "$PROPS" "$SANDBOX/original"
}

@test "a checkout under a hostile path runs the same" {
  root="$SANDBOX/fm roo't ✓"
  make_root "$root"
  run "$root/bin/fm" profile apply fold-cover
  [ "$status" -eq 0 ]
  assert_layout fold-cover
}

@test "profiles never touch the device route, key, ssh state or fm config" {
  write_config
  printf 'ssh-ed25519 pretend\n' >"$HOME/.ssh/device-key.pub"
  mkdir -p "$HOME/.config/fm"
  cp "$FM_CONFIG" "$HOME/.config/fm/config"
  before=$(tree_sum "$HOME" | grep -v '\.termux')
  config_before=$("$FM" config)
  for step in 'apply fold-cover' 'apply tablet' 'apply fold-dex' 'status' 'reset'; do
    pline "$step"
    [ "$status" -eq 0 ]
  done
  [ "$(tree_sum "$HOME" | grep -v '\.termux')" = "$before" ]
  [ "$("$FM" config)" = "$config_before" ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "bootstrap leaves a chosen profile alone, and a fresh bootstrap block can be replaced by a profile" {
  profile apply fold-dex
  [ "$status" -eq 0 ]
  cp "$PROPS" "$SANDBOX/chosen"
  reset_fakes
  for _ in 1 2; do
    boot
    [ "$status" -eq 0 ]
    [[ $output == *"not the intact bootstrap layout"* ]]
    cmp "$PROPS" "$SANDBOX/chosen"
  done
  [ "$(reloads)" -eq 0 ]
  [ "$(block_count)" -eq 1 ]
  # Reset hands the file back to bootstrap, which then restores its default block.
  profile reset
  [ "$status" -eq 0 ]
  boot
  [ "$status" -eq 0 ]
  assert_layout default
}

@test "a block whose markers were converted to Windows line endings is refused, not duplicated" {
  profile apply tablet
  [ "$status" -eq 0 ]
  sed -i 's/$/\r/' "$PROPS"
  cp "$PROPS" "$SANDBOX/crlf"
  for attempt in 'apply fold-dex' 'reset' 'status'; do
    pline "$attempt"
    [ "$status" -eq 7 ]
    [[ $output == *"Windows line endings"* ]]
    cmp "$PROPS" "$SANDBOX/crlf"
  done
}

@test "standalone CR boundaries refuse status and all mutations with exact bytes preserved" {
  # Oracle: java.util.Properties.load(Reader) defines CR, LF and CRLF as
  # natural-line terminators. A comment cannot hide the next CR-delimited key.
  # https://docs.oracle.com/en/java/javase/17/docs/api/java.base/java/util/Properties.html#load(java.io.Reader)
  mkdir -p "$HOME/.termux"
  for owned in no yes; do
    for key in extra-keys hide-soft-keyboard-on-startup; do
      for ending in '\r' '\r\n' '\n'; do
        : >"$PROPS"
        if [ "$owned" = yes ]; then
          profile apply fold-dex
          [ "$status" -eq 0 ]
        fi
        if [ "$key" = extra-keys ]; then value='[["ESC"]]'; else value=false; fi
        printf '# preferences\r%s=%s%b' "$key" "$value" "$ending" >>"$PROPS"
        # The independent consumer model must see the user's actual setting.
        [ "$(props_model get "$PROPS" "$key")" = "$value" ]
        rm -f "$PROPS.dotfiles-termux.bak"
        cp "$PROPS" "$SANDBOX/before"
        reset_fakes
        for attempt in 'status' 'apply fold-cover' 'apply fold-dex' 'apply tablet' 'reset'; do
          pline "$attempt"
          [ "$status" -eq 7 ] || { echo "$owned $key $ending $attempt: $status $output"; return 1; }
          [[ $output == *"standalone carriage returns"* ]]
          cmp "$PROPS" "$SANDBOX/before"
          [ ! -e "$PROPS.dotfiles-termux.bak" ]
        done
        [ "$(reloads)" -eq 0 ]
      done
    done
  done
}

@test "status reports unmanaged conflicts without an owned block" {
  mkdir -p "$HOME/.termux"
  for setting in 'extra-keys=[["ESC"]]' 'hide-soft-keyboard-on-startup=false'; do
    for ending in '\n' '\r\n'; do
      printf '# preferences%b%s%b' "$ending" "$setting" "$ending" >"$PROPS"
      cp "$PROPS" "$SANDBOX/before"
      profile status
      [ "$status" -eq 7 ]
      [[ $output == *"state: conflict"* && $output == *"line 2 sets ${setting%%=*}"* ]]
      if [ "${setting%%=*}" = extra-keys ]; then
        for name in fold-cover fold-dex fold tablet; do
          profile apply "$name"
          [ "$status" -eq 7 ]
        done
      else
        profile apply fold-dex
        [ "$status" -eq 7 ]
      fi
      cmp "$PROPS" "$SANDBOX/before"
      [ ! -e "$PROPS.dotfiles-termux.bak" ]
    done
  done
  [ "$(reloads)" -eq 0 ]
}

@test "temporary-root selection supports TMPDIR, PREFIX and ordinary non-Termux status" {
  unset TMPDIR
  profile apply fold-cover
  [ "$status" -eq 0 ]
  profile status
  [ "$status" -eq 0 ]
  profile reset
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2153 # PREFIX is assigned by make_termux in helpers.bash
  [ -z "$(find "$PREFIX/tmp" -mindepth 1)" ]
  unset PREFIX FAKE_ANDROID
  profile status
  if [ -d /tmp ] && [ -w /tmp ]; then
    [ "$status" -eq 0 ]
    [[ $output == *"state: absent"* ]]
  else
    # No usable /tmp (Android): the /tmp fallback must refuse, never guess.
    [ "$status" -eq 1 ]
    [[ $output == *"cannot create a temporary directory"* ]]
  fi
  export TMPDIR=$SANDBOX/tmp
  profile status
  [ "$status" -eq 0 ]
  [ -z "$(find "$TMPDIR" -mindepth 1)" ]
}


@test "Properties continuations at EOF refuse inspection and mutations without changes" {
  mkdir -p "$HOME/.termux"
  for ending in '' '\n' '\r\n'; do
    printf 'terminal-margin-horizontal=6\\%b' "$ending" >"$PROPS"
    [ "$(props_model get "$PROPS" terminal-margin-horizontal)" = 6 ]
    cp "$PROPS" "$SANDBOX/before"
    reset_fakes
    for attempt in 'status' 'apply fold-cover' 'apply fold-dex' 'apply tablet' 'reset'; do
      pline "$attempt"
      [ "$status" -eq 7 ]
      [[ $output == *"property continuation"* ]]
      cmp "$PROPS" "$SANDBOX/before"
      [ ! -e "$PROPS.dotfiles-termux.bak" ]
    done
    [ "$(reloads)" -eq 0 ]
  done
}

@test "Properties continuation dependencies at either marker or separator are refused" {
  boot
  [ "$status" -eq 0 ]
  cp "$PROPS" "$SANDBOX/legacy"
  for name in legacy fold-cover fold-dex tablet; do
    if [ "$name" = legacy ]; then
      cp "$SANDBOX/legacy" "$SANDBOX/block"
    else
      profile show "$name"
      [ "$status" -eq 0 ]
      printf '%s\n' "$output" >"$SANDBOX/block"
    fi
    for boundary in separator begin end suffix; do
      python3 - "$SANDBOX/block" "$PROPS" "$boundary" <<'FIXTURE'
from pathlib import Path
import sys
block = Path(sys.argv[1]).read_bytes()
boundary = sys.argv[3]
if boundary == "end":
    block = block.replace(b"# <<< dotfiles-termux <<<", b"note=value\\\n# <<< dotfiles-termux <<<")
prefix = b"terminal-margin-horizontal=6\\\n" if boundary in ("separator", "begin") else b"terminal-margin-horizontal=6\n"
if boundary == "separator":
    prefix += b"\n"
suffix = b"bell-character=ignore\n"
if boundary == "suffix":
    suffix += b"note=value\\\n"
Path(sys.argv[2]).write_bytes(prefix + block + suffix)
FIXTURE
      if [ "$boundary" = separator ]; then
        run props_model get "$PROPS" terminal-margin-horizontal
        [ "$status" -eq 3 ]
        [[ $output == *"terminal-margin-horizontal out of range"* ]]
      fi
      rm -f "$PROPS.dotfiles-termux.bak"
      cp "$PROPS" "$SANDBOX/before"
      reset_fakes
      for attempt in 'status' 'apply fold-cover' 'apply fold-dex' 'apply tablet' 'reset'; do
        pline "$attempt"
        [ "$status" -eq 7 ] || { echo "$name $boundary $attempt: $status $output"; return 1; }
        [[ $output == *"property continuation"* ]]
        cmp "$PROPS" "$SANDBOX/before"
        [ ! -e "$PROPS.dotfiles-termux.bak" ]
      done
      [ "$(reloads)" -eq 0 ]
    done
  done
}

@test "complete continuations, escaped backslashes and continued-looking comments remain usable" {
  mkdir -p "$HOME/.termux"
  printf 'terminal-margin-horizontal=\\\n  6\n! comment\\\n# comment\\\nnote=path\\\\\n' >"$PROPS"
  cp "$PROPS" "$SANDBOX/original"
  for name in fold-cover fold-dex fold tablet; do
    profile apply "$name"
    [ "$status" -eq 0 ]
    assert_layout "$name" allow-unknown-keys
    [ "$(props_model get "$PROPS" terminal-margin-horizontal)" = 6 ]
    [ "$(props_model get "$PROPS" note)" = "path\\" ]
  done
  printf 'bell-character=ignore\n' >>"$PROPS"
  profile reset
  [ "$status" -eq 0 ]
  [ "$(props_model get "$PROPS" terminal-margin-horizontal)" = 6 ]
  [ "$(props_model get "$PROPS" bell-character)" = ignore ]
  [ "$(props_model get "$PROPS" note)" = "path\\" ]
  cat "$SANDBOX/original" >"$SANDBOX/expected"
  printf 'bell-character=ignore\n' >>"$SANDBOX/expected"
  cmp "$PROPS" "$SANDBOX/expected"
}

restore_profile_seed() {
  rm -rf "${HOME:?}/.termux"
  cp -Rp "$SANDBOX/seed" "$HOME/.termux"
}

profile_tool_failures() {
  local tool=$1 real_tool count attempt
  shift
  real_tool=$(command -v "$tool")
  ln -s "$SANDBOX/fault-tool" "$SANDBOX/fault-bin/$tool"
  restore_profile_seed
  printf '0\n' >"$SANDBOX/fault-count"
  run env PATH="$SANDBOX/fault-bin:$PATH" PROFILE_REAL_TOOL="$real_tool" PROFILE_TOOL_KIND="$tool" PROFILE_FAIL_AT=0 PROFILE_FAULT_DIR="$SANDBOX" "$FM" profile "$@"
  [ "$status" -eq 0 ] || { echo "baseline $tool $*: $status $output"; return 1; }
  read -r count <"$SANDBOX/fault-count"
  for ((attempt = 1; attempt <= count; attempt++)); do
    restore_profile_seed
    before=$(tree_sum "$HOME/.termux")
    reset_fakes
    printf '0\n' >"$SANDBOX/fault-count"
    rm -f "$SANDBOX/fault-hit"
    run env PATH="$SANDBOX/fault-bin:$PATH" PROFILE_REAL_TOOL="$real_tool" PROFILE_TOOL_KIND="$tool" PROFILE_FAIL_AT="$attempt" PROFILE_FAULT_DIR="$SANDBOX" "$FM" profile "$@"
    [ -f "$SANDBOX/fault-hit" ]
    [ "$status" -eq 1 ] || [ "$status" -eq 7 ] || { echo "$tool $attempt/$count $*: $status $output"; return 1; }
    [ "$(tree_sum "$HOME/.termux")" = "$before" ] || { echo "$tool $attempt/$count $* changed settings"; return 1; }
    [ "$(reloads)" -eq 0 ]
  done
  rm "$SANDBOX/fault-bin/$tool"
}

@test "failed external scans and staging commands never authorize incomplete profile writes" {
  mkdir -p "$SANDBOX/fault-bin" "$SANDBOX/seed" "$HOME/.termux"
  cat >"$SANDBOX/fault-tool" <<'FAULT'
#!/bin/sh
read -r n <"$PROFILE_FAULT_DIR/fault-count"
n=$((n + 1))
printf '%s\n' "$n" >"$PROFILE_FAULT_DIR/fault-count"
if [ "$n" -eq "$PROFILE_FAIL_AT" ]; then
  printf 'hit\n' >"$PROFILE_FAULT_DIR/fault-hit"
  if [ "$PROFILE_TOOL_KIND" = cp ]; then
    destination=
    for argument in "$@"; do destination=$argument; done
    printf 'partial\n' >"$destination"
  else
    printf 'partial\n'
  fi
  exit 1
fi
exec "$PROFILE_REAL_TOOL" "$@"
FAULT
  chmod +x "$SANDBOX/fault-tool"
  for phase in fresh append replace reset status preview; do
    rm -rf "${HOME:?}/.termux" "${SANDBOX:?}/seed"
    mkdir -p "$HOME/.termux" "$SANDBOX/seed"
    if [ "$phase" != fresh ]; then
      printf 'bell-character=ignore\n' >"$PROPS"
      chmod 640 "$PROPS"
      printf 'existing backup\n' >"$PROPS.dotfiles-termux.bak"
    fi
    case $phase in
      replace | reset | status)
        profile apply tablet
        [ "$status" -eq 0 ] ;;
    esac
    cp -Rp "$HOME/.termux/." "$SANDBOX/seed/"
    case $phase in
      reset | status) set -- "$phase" ;;
      preview) set -- show fold-dex ;;
      *) set -- apply fold-dex ;;
    esac
    for tool in awk sed cksum cat cp head tail; do
      profile_tool_failures "$tool" "$@"
    done
  done
}

@test "bootstrap next steps recommend the executable single-ID shortcut interface" {
  [ -z "$(home_listing)" ]
  boot --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"[dry-run] no changes will be made"* ]]
  [[ $output == *"'fm shortcut list'"* && $output == *"'fm shortcut install ID'"* ]]
  [[ $output != *"fm shortcut install --all"* ]]
  [ -z "$(home_listing)" ]
  [ -z "$(tree_sum "$FAKE_STATE")" ]
  [ ! -s "$FAKE_LOG" ]
  [ -z "$(ls -A "$TMPDIR")" ]
  run "$FM" shortcut list
  [ "$status" -eq 0 ]
  [[ $output == *"status"*"available"* ]]
  run "$FM" shortcut install status
  [ "$status" -eq 0 ]
  [ -x "$HOME/.shortcuts/fm-status" ]
  run "$FM" shortcut remove status
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.shortcuts/fm-status" ]
}


@test "bootstrap preserves edited profiles regardless of header placement or spelling" {
  boot
  [ "$status" -eq 0 ]
  for name in fold-cover fold-dex fold tablet; do
    : >"$PROPS"
    profile apply "$name"
    [ "$status" -eq 0 ]
    cp "$PROPS" "$SANDBOX/installed"
    for edit in comment blank moved missing malformed body crlf cr; do
      python3 - "$SANDBOX/installed" "$PROPS" "$edit" <<'FIXTURE'
from pathlib import Path
import sys
lines = Path(sys.argv[1]).read_bytes().splitlines(keepends=True)
lines = [b'extra-keys=[["F1"]]\n' if line.startswith(b'extra-keys') else line for line in lines]
edit = sys.argv[3]
if edit == "comment":
    lines.insert(1, b"# my layout\n")
elif edit == "blank":
    lines.insert(1, b"\n")
elif edit == "moved":
    lines.insert(-1, lines.pop(1))
elif edit == "missing":
    lines.pop(1)
elif edit == "malformed":
    lines[1] = b"# fm-profile header edited by me\n"
text = b"bell-character=ignore\n" + b"".join(lines) + b"terminal-margin-horizontal=6\n"
if edit == "crlf":
    text = text.replace(b"\n", b"\r\n")
elif edit == "cr":
    text = text.replace(b"\n", b"\r")
Path(sys.argv[2]).write_bytes(text)
FIXTURE
      chmod 640 "$PROPS"
      cp "$PROPS" "$SANDBOX/edited"
      cp "$PROPS.dotfiles-termux.bak" "$SANDBOX/backup"
      identity=$(stat -c '%i %a %u %g' "$PROPS")
      before_home=$(tree_sum "$HOME")
      before_paths=$(home_listing)
      before_state=$(tree_sum "$FAKE_STATE")
      reset_fakes
      boot --dry-run
      [ "$status" -eq 0 ]
      [[ $output == *"[dry-run] no changes will be made"* ]]
      [[ $output == *"leaving it untouched"* ]]
      [ "$(tree_sum "$HOME")" = "$before_home" ]
      [ "$(home_listing)" = "$before_paths" ]
      [ "$(tree_sum "$FAKE_STATE")" = "$before_state" ]
      [ ! -s "$FAKE_LOG" ]
      [ -z "$(ls -A "$TMPDIR")" ]
      cmp "$PROPS" "$SANDBOX/edited"
      cmp "$PROPS.dotfiles-termux.bak" "$SANDBOX/backup"
      [ "$(stat -c '%i %a %u %g' "$PROPS")" = "$identity" ]
      for _ in 1 2; do
        boot
        [ "$status" -eq 0 ] || { echo "$name $edit: $status $output"; return 1; }
        [[ $output == *"leaving it untouched"* ]]
        cmp "$PROPS" "$SANDBOX/edited"
        cmp "$PROPS.dotfiles-termux.bak" "$SANDBOX/backup"
        [ "$(stat -c '%i %a %u %g' "$PROPS")" = "$identity" ]
        [ "$(props_model get "$PROPS" extra-keys)" = '[["F1"]]' ]
        [ "$(props_model get "$PROPS" bell-character)" = ignore ]
        [ "$(props_model get "$PROPS" terminal-margin-horizontal)" = 6 ]
      done
      [ "$(reloads)" -eq 0 ]
      [ "$(count_calls '^ssh')" -eq 0 ]
    done
  done
}

@test "bootstrap preserves unknown and edited legacy blocks even with unmanaged conflicts" {
  boot
  [ "$status" -eq 0 ]
  cp "$PROPS" "$SANDBOX/legacy"
  rm -f "$PROPS.dotfiles-termux.bak"
  for edit in body comment missing-begin missing-end duplicated crlf cr; do
    for conflict in none before after; do
      python3 - "$SANDBOX/legacy" "$PROPS" "$edit" "$conflict" <<'FIXTURE'
from pathlib import Path
import sys
lines = Path(sys.argv[1]).read_bytes().splitlines(keepends=True)
lines = [b'extra-keys=[["F1"]]\n' if line.startswith(b'extra-keys') else line for line in lines]
edit, conflict = sys.argv[3:]
if edit == "comment":
    lines.insert(1, b"# custom legacy layout\n")
elif edit == "missing-begin":
    lines.pop(0)
elif edit == "missing-end":
    lines.pop()
elif edit == "duplicated":
    lines += lines
text = b"".join(lines)
setting = b'extra-keys=[["F2"]]\n'
if conflict == "before":
    text = setting + text
elif conflict == "after":
    text += setting
text = b"bell-character=ignore\n" + text
if edit == "crlf":
    text = text.replace(b"\n", b"\r\n")
elif edit == "cr":
    text = text.replace(b"\n", b"\r")
Path(sys.argv[2]).write_bytes(text)
FIXTURE
      cp "$PROPS" "$SANDBOX/edited"
      reset_fakes
      boot
      [ "$status" -eq 0 ]
      [[ $output == *"leaving it untouched"* ]]
      cmp "$PROPS" "$SANDBOX/edited"
      [ ! -e "$PROPS.dotfiles-termux.bak" ]
      if [ "$conflict" = after ]; then expected='[["F2"]]'; else expected='[["F1"]]'; fi
      [ "$(props_model get "$PROPS" extra-keys)" = "$expected" ]
      [ "$(props_model get "$PROPS" bell-character)" = ignore ]
      [ "$(reloads)" -eq 0 ]
    done
  done
}

@test "an ownership inspection failure cannot fall through to bootstrap replacement" {
  boot
  [ "$status" -eq 0 ]
  profile apply fold-dex
  [ "$status" -eq 0 ]
  sed -i '/^# fm-profile:/i # my layout' "$PROPS"
  sed -i "s/'ESC'/'F1'/" "$PROPS"
  cp "$PROPS" "$SANDBOX/edited"
  cp "$PROPS.dotfiles-termux.bak" "$SANDBOX/backup"
  export OWNERSHIP_PROPS=$PROPS
  export OWNERSHIP_AWK
  OWNERSHIP_AWK=$(command -v awk)
  cat >"$FIXTURES/awk" <<'FAULT'
#!/bin/sh
for argument in "$@"; do
  if [ "$argument" = "$OWNERSHIP_PROPS" ]; then
    n=0
    [ ! -f "$FAKE_STATE/ownership-scans" ] || read -r n <"$FAKE_STATE/ownership-scans"
    n=$((n + 1))
    printf '%s\n' "$n" >"$FAKE_STATE/ownership-scans"
    if [ "$n" -eq 2 ]; then
      printf 'partial\n'
      exit 1
    fi
  fi
done
exec "$OWNERSHIP_AWK" "$@"
FAULT
  chmod +x "$FIXTURES/awk"
  reset_fakes
  boot
  [ "$status" -eq 1 ]
  [[ $output == *"cannot scan"* ]]
  cmp "$PROPS" "$SANDBOX/edited"
  cmp "$PROPS.dotfiles-termux.bak" "$SANDBOX/backup"
  [ "$(reloads)" -eq 0 ]
}


@test "Android Character.isWhitespace code points are refused with exact settings preservation" {
  spaces=($'\v' $'\x1c' $'\x1d' $'\x1e' $'\x1f' $'\u1680' $'\u2000' $'\u2001' $'\u2002' $'\u2003' $'\u2004' $'\u2005' $'\u2006' $'\u2008' $'\u2009' $'\u200a' $'\u2028' $'\u2029' $'\u205f' $'\u3000')
  mkdir -p "$HOME/.termux"
  for space in "${spaces[@]}"; do
    for key in extra-keys hide-soft-keyboard-on-startup; do
      if [ "$key" = extra-keys ]; then value='[["ESC"]]'; else value=false; fi
      printf '%s%s=%s\n' "$space" "$key" "$value" >"$PROPS"
      [ "$(props_model get "$PROPS" "$key")" = "$value" ]
      cp "$PROPS" "$SANDBOX/before"
      reset_fakes
      for attempt in 'status' 'apply fold-dex' 'reset'; do
        pline "$attempt"
        [ "$status" -eq 7 ]
        [[ $output == *"Android whitespace unsupported by fm"* ]]
        cmp "$PROPS" "$SANDBOX/before"
        [ ! -e "$PROPS.dotfiles-termux.bak" ]
      done
      [ "$(reloads)" -eq 0 ]
    done
  done
}

@test "Android whitespace in delimiters and continuations is refused with and without owned blocks" {
  mkdir -p "$HOME/.termux"
  for owned in no yes; do
    for key in extra-keys hide-soft-keyboard-on-startup; do
      for position in delimiter value key-continuation value-continuation; do
        : >"$PROPS"
        if [ "$owned" = yes ]; then
          profile apply fold-dex
          [ "$status" -eq 0 ]
        fi
        if [ "$key" = extra-keys ]; then value='[["ESC"]]'; else value=false; fi
        python3 - "$PROPS" "$key" "$value" "$position" <<'FIXTURE'
from pathlib import Path
import sys
path, key, value, position = sys.argv[1:]
if position == "delimiter":
    line = key + "\u2003=" + value
elif position == "value":
    line = key + "=\u2003" + value
elif position == "key-continuation":
    line = key[:3] + "\\\n\u2003" + key[3:] + "=" + value
else:
    line = key + "=\\\n\u2003" + value
with Path(path).open("ab") as handle:
    handle.write((line + "\n").encode())
FIXTURE
        [ "$(props_model get "$PROPS" "$key")" = "$value" ]
        rm -f "$PROPS.dotfiles-termux.bak"
        cp "$PROPS" "$SANDBOX/before"
        reset_fakes
        for attempt in 'status' 'apply fold-cover' 'apply fold-dex' 'apply tablet' 'reset'; do
          pline "$attempt"
          [ "$status" -eq 7 ] || { echo "$owned $key $position $attempt: $status $output"; return 1; }
          [[ $output == *"Android whitespace unsupported by fm"* ]]
          cmp "$PROPS" "$SANDBOX/before"
          [ ! -e "$PROPS.dotfiles-termux.bak" ]
        done
        [ "$(reloads)" -eq 0 ]
      done
    done
  done
}

@test "the Android consumer distinguishes whitespace, non-breaking spaces and natural lines" {
  mkdir -p "$HOME/.termux"
  printf '\342\200\203# extra-keys=[["F1"]]\n\342\200\203! hide-soft-keyboard-on-startup=true\nextra-keys\342\200\203:\342\200\203[["ESC"]]\n' >"$PROPS"
  run props_model keys "$PROPS"
  [ "$status" -eq 0 ]
  [ "$output" = extra-keys ]
  [ "$(props_model get "$PROPS" extra-keys)" = '[["ESC"]]' ]
  for space in $'\u00a0' $'\u2007' $'\u202f' $'\u0085'; do
    printf '%sextra-keys=[["ESC"]]\n' "$space" >"$PROPS"
    run props_model get "$PROPS" extra-keys
    [ "$status" -eq 1 ]
    [ "$(props_model get "$PROPS" "${space}extra-keys")" = '[["ESC"]]' ]
  done
  for separator in $'\v' $'\f' $'\x1c' $'\x1d' $'\x1e' $'\u0085' $'\u2028' $'\u2029'; do
    printf 'note=prefix%sextra-keys=[["ESC"]]\n' "$separator" >"$PROPS"
    run props_model keys "$PROPS"
    [ "$status" -eq 0 ]
    [ "$output" = note ]
    [ "$(props_model get "$PROPS" note)" = "prefix${separator}extra-keys=[[\"ESC\"]]" ]
  done
}

@test "reselection and reset preserve retained suffix bytes including an unterminated EOF" {
  suffixes=('bell-character=ignore' $'# café ✓\nbell-character=ignore' $'\r\nbell-character=ignore\r\n' $'bell-character=ignore\n\n')
  printf 'terminal-margin-horizontal=6\r\n# café ✓\n' >"$SANDBOX/prefix"
  prefix_size=$(wc -c <"$SANDBOX/prefix")
  for source in fold-cover fold-dex tablet legacy; do
    for suffix in "${suffixes[@]}"; do
      rm -rf "${HOME:?}/.termux"
      mkdir -p "$HOME/.termux"
      cp "$SANDBOX/prefix" "$PROPS"
      chmod 640 "$PROPS"
      if [ "$source" = legacy ]; then boot; else profile apply "$source"; fi
      [ "$status" -eq 0 ]
      printf '%s' "$suffix" >"$SANDBOX/suffix"
      cat "$SANDBOX/suffix" >>"$PROPS"
      suffix_size=$(wc -c <"$SANDBOX/suffix")
      for name in fold-cover fold-dex fold tablet; do
        profile apply "$name"
        [ "$status" -eq 0 ]
        assert_layout "$name"
        head -c "$prefix_size" "$PROPS" >"$SANDBOX/retained-prefix"
        tail -c "$suffix_size" "$PROPS" >"$SANDBOX/retained-suffix"
        cmp "$SANDBOX/retained-prefix" "$SANDBOX/prefix"
        cmp "$SANDBOX/retained-suffix" "$SANDBOX/suffix"
        [ "$(props_model get "$PROPS" bell-character)" = ignore ]
        [ "$(stat -c %a "$PROPS")" = 640 ]
      done
      profile reset
      [ "$status" -eq 0 ]
      cat "$SANDBOX/prefix" "$SANDBOX/suffix" >"$SANDBOX/expected"
      cmp "$PROPS" "$SANDBOX/expected"
      cmp "$PROPS.dotfiles-termux.bak" "$SANDBOX/prefix"
      [ "$(stat -c %a "$PROPS")" = 640 ]
    done
  done
}


@test "Android continuations across blank lines cannot bypass unmanaged-settings preservation" {
  mkdir -p "$HOME/.termux"
  for owned in no yes; do
    for key in extra-keys hide-soft-keyboard-on-startup; do
      for position in key value; do
        for gap in $'\n' $' \t\f\n' $'\n \t\n\n' $'\r\n\t\r\n'; do
          : >"$PROPS"
          if [ "$owned" = yes ]; then
            profile apply fold-dex
            [ "$status" -eq 0 ]
          fi
          if [ "$key" = extra-keys ]; then value='[["ESC"]]'; else value=false; fi
          if [ "$position" = key ]; then
            printf '%s\\\n%s%s=%s\n' "${key:0:3}" "$gap" "${key:3}" "$value" >>"$PROPS"
          else
            printf '%s=\\\n%s%s\n' "$key" "$gap" "$value" >>"$PROPS"
          fi
          [ "$(props_model get "$PROPS" "$key")" = "$value" ]
          rm -f "$PROPS.dotfiles-termux.bak"
          cp "$PROPS" "$SANDBOX/before"
          reset_fakes
          for attempt in 'status' 'apply fold-cover' 'apply fold-dex' 'apply tablet' 'reset'; do
            pline "$attempt"
            [ "$status" -eq 7 ] || { echo "$owned $key $position $attempt: $status $output"; return 1; }
            [[ $output == *"property continuation"* ]]
            cmp "$PROPS" "$SANDBOX/before"
            [ ! -e "$PROPS.dotfiles-termux.bak" ]
          done
          [ "$(reloads)" -eq 0 ]
        done
      done
    done
  done
}

@test "Android LineReader keeps blank continuation gaps open through values, comments and EOF" {
  mkdir -p "$HOME/.termux"
  printf 'extra-\\\n\n \t\f\nkeys=[["ESC"]]\nhide-soft-keyboard-on-\\\n\nstartup=\\\n\n false\n' >"$PROPS"
  run props_model keys "$PROPS"
  [ "$status" -eq 0 ]
  [ "$output" = $'extra-keys\nhide-soft-keyboard-on-startup' ]
  [ "$(props_model get "$PROPS" extra-keys)" = '[["ESC"]]' ]
  [ "$(props_model get "$PROPS" hide-soft-keyboard-on-startup)" = false ]
  for gap in $'\n' $' \t\f\n' $'\u2003\n' $'\r\n\r\n'; do
    printf 'note=prefix\\\n%s# literal value\n' "$gap" >"$PROPS"
    [ "$(props_model get "$PROPS" note)" = 'prefix# literal value' ]
    printf 'note=prefix\\\n%s' "$gap" >"$PROPS"
    [ "$(props_model get "$PROPS" note)" = prefix ]
    cp "$PROPS" "$SANDBOX/before"
    profile apply tablet
    [ "$status" -eq 7 ]
    cmp "$PROPS" "$SANDBOX/before"
    [ ! -e "$PROPS.dotfiles-termux.bak" ]
  done
}


@test "empty continuation prefixes cannot hide unmanaged settings behind Android comments" {
  mkdir -p "$HOME/.termux"
  for owned in no yes; do
    for key in extra-keys hide-soft-keyboard-on-startup; do
      for prefix in $'\\\n' $' \t\f\\\n' $'\\\n\t\\\n' $' \t\\\r\n'; do
        for comment in $'# note\\\n' $' \t! note\\\n' $'# note\n' $'! note\\\r\n'; do
          : >"$PROPS"
          if [ "$owned" = yes ]; then
            profile apply fold-dex
            [ "$status" -eq 0 ]
          fi
          if [ "$key" = extra-keys ]; then value='[["ESC"]]'; else value=false; fi
          printf '%s%s%s=%s\n' "$prefix" "$comment" "$key" "$value" >>"$PROPS"
          [ "$(props_model get "$PROPS" "$key")" = "$value" ]
          rm -f "$PROPS.dotfiles-termux.bak"
          cp "$PROPS" "$SANDBOX/before"
          identity=$(stat -c '%i %a %u %g' "$PROPS")
          reset_fakes
          for attempt in 'status' 'apply fold-cover' 'apply fold-dex' 'apply tablet' 'reset'; do
            pline "$attempt"
            [ "$status" -eq 7 ] || { echo "$owned $key $attempt: $status $output"; return 1; }
            [[ $output == *"property continuation"* ]]
            cmp "$PROPS" "$SANDBOX/before"
            [ "$(stat -c '%i %a %u %g' "$PROPS")" = "$identity" ]
            [ ! -e "$PROPS.dotfiles-termux.bak" ]
          done
          [ "$(reloads)" -eq 0 ]
        done
      done
    done
  done
}

@test "Android 35 LineReader recognizes comments only while the logical buffer is empty" {
  mkdir -p "$HOME/.termux"
  for prefix in $'\\\n' $' \t\f\\\n' $'\\\n\\\n' $'\u2003\\\n' $'\\\r\n'; do
    printf '%s# note\\\n! another note\\\nextra-keys=[["ESC"]]\nhide-soft-keyboard-on-startup=false\n' "$prefix" >"$PROPS"
    run props_model keys "$PROPS"
    [ "$status" -eq 0 ]
    [ "$output" = $'extra-keys\nhide-soft-keyboard-on-startup' ]
    [ "$(props_model get "$PROPS" extra-keys)" = '[["ESC"]]' ]
    [ "$(props_model get "$PROPS" hide-soft-keyboard-on-startup)" = false ]
    printf '%s# note\\\n! another note\\\n' "$prefix" >"$PROPS"
    run props_model keys "$PROPS"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
  printf 'note=prefix\\\n# literal\\\nextra-keys=[["ESC"]]\n' >"$PROPS"
  run props_model keys "$PROPS"
  [ "$status" -eq 0 ]
  [ "$output" = note ]
  [ "$(props_model get "$PROPS" note)" = 'prefix# literalextra-keys=[["ESC"]]' ]
  profile apply tablet
  [ "$status" -eq 0 ]
  assert_layout tablet allow-unknown-keys
  profile reset
  [ "$status" -eq 0 ]
  [ "$(props_model get "$PROPS" note)" = 'prefix# literalextra-keys=[["ESC"]]' ]
}
