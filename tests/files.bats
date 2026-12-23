#!/usr/bin/env bats

# Files and photos slice: push, pull, pick, share, shot. Every test runs
# against the fake ssh (which executes the remote command string against
# sandbox paths) and fake Termux:API commands. Nothing here touches a real
# host, the Android picker, the share sheet, or device storage.

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
# shellcheck disable=SC2016 # hostile and literal test strings are deliberately unexpanded
load helpers

setup() {
  setup_sandbox
  RH=$SANDBOX/remotehome
  UP=$RH/up
  mkdir -p "$UP"
}

no_tmp_left() {
  # no hidden fm temp files anywhere under the given directory
  [ -z "$(find "$1" \( -name '.fm-*' -o -name 'fm-pick-*' -o -name 'fm-share-*' \) 2>/dev/null)" ]
}

# make_shot STORAGE NAME [DATE]: create a screenshot file with content
# "shot NAME" and an optional explicit mtime.
make_shot() {
  d=$HOME/storage/$1/Screenshots
  mkdir -p "$d"
  printf 'shot %s' "$2" >"$d/$2"
  [ "$#" -ge 3 ] && touch -d "$3" "$d/$2"
}

intercept_publication() {
  cc -shared -fPIC -o "$SANDBOX/renameat2.so" "$REPO/tests/fixtures/renameat2.c" -ldl
  LD_PRELOAD=$(fault_preload "$SANDBOX/renameat2.so")
  export LD_PRELOAD
}

picker_result() {
  python3 - "$FAKE_STATE/picker-path" "$1" <<'PYRESULT'
import pathlib, sys
pending = pathlib.Path(pathlib.Path(sys.argv[1]).read_text())
if sys.argv[2] == "complete":
    pending.write_bytes(b"complete selected photo\x00original")
elif sys.argv[2] == "partial-error":
    pending.write_bytes(b"partial")
    print("Android copy failed after partial write", file=sys.stderr)
elif sys.argv[2] != "cancel":
    raise SystemExit(96)
PYRESULT
}

# --- push ----------------------------------------------------------------

@test "push: one file with spaces, unicode and quotes lands byte-exact over the dedicated route" {
  write_config
  name=$'caf\xc3\xa9 photo \xe2\x9c\x93.txt'
  printf 'hello \xe2\x9c\x93\n\tline $HOME `x` "q"\x00binary' >"$HOME/$name"
  run "$FM" push "$HOME/$name" "$UP"
  [ "$status" -eq 0 ]
  [[ $output == *"pushed $UP/$name"* ]]
  cmp "$HOME/$name" "$UP/$name"
  # source untouched
  [ "$(home_listing | grep -Fc "$name")" -ge 1 ]
  # the route flags are the same dedicated ones status uses
  line=$(grep -m1 '^ssh' "$FAKE_LOG")
  [[ $line == *'|-F|none|'* && $line == *'|--|ct|'* ]]
  [[ $line == *'|-l|device|'* && $line == *"|-i|$HOME/.ssh/device-key|"* ]]
  [[ $line == *'|IdentitiesOnly=yes|'* && $line == *'|IdentityAgent=none|'* && $line == *'|ClearAllForwardings=yes|'* ]]
  no_tmp_left "$UP"
}

@test "push: hostile shell metacharacters in names transfer as literal names, nothing executes" {
  write_config
  mkdir -p "$HOME/src" "$RH/-dashdir"
  hostile=$'$(id > pwned).txt'
  semi='a;b|c&d ; rm -rf .txt'
  tick='it'"'"'s `quoted` "file".txt'
  dash='-leading dash file.txt'
  for f in "$hostile" "$semi" "$tick" "$dash"; do
    printf 'content of %s\n' "$f" >"$HOME/src/$f"
  done
  ( cd "$HOME/src" && "$FM" push "$hostile" "$semi" "$tick" "$dash" "$UP" )
  rc=$?
  [ "$rc" -eq 0 ]
  for f in "$hostile" "$semi" "$tick" "$dash"; do
    [ -f "$UP/$f" ] || { echo "missing: $f"; return 1; }
    cmp "$HOME/src/$f" "$UP/$f"
  done
  [ ! -e "$SANDBOX/pwned" ] && [ ! -e "$RH/pwned" ] && [ ! -e "$HOME/src/pwned" ]
  # a relative destination directory with a leading dash is prefixed, not
  # parsed as an option
  printf 'rel' >"$HOME/src/rel.txt"
  ( cd "$RH" && "$FM" push "$HOME/src/rel.txt" '-dashdir' )
  [ "$(cat "$RH/-dashdir/rel.txt")" = rel ] || { echo "a relative destination with a leading dash was parsed as an option"; return 1; }
  no_tmp_left "$RH"
}

@test "push: multiple files each get their own stream and a one-line result" {
  write_config
  printf 'one' >"$HOME/a.txt"
  printf 'two' >"$HOME/b.txt"
  printf 'three' >"$HOME/c.txt"
  run "$FM" push "$HOME/a.txt" "$HOME/b.txt" "$HOME/c.txt" "$UP"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^pushed ')" -eq 3 ]
  [ "$(count_calls '^ssh[|]')" -eq 3 ]
  [ "$(cat "$UP/a.txt")" = one ]
  [ "$(cat "$UP/b.txt")" = two ]
  [ "$(cat "$UP/c.txt")" = three ]
}

@test "push: a collision never overwrites, is reported, and the other files still go" {
  write_config
  printf 'OLD' >"$UP/b.txt"
  printf 'NEW-b' >"$HOME/b.txt"
  printf 'NEW-a' >"$HOME/a.txt"
  run "$FM" push "$HOME/a.txt" "$HOME/b.txt" "$UP"
  [ "$status" -eq 7 ]
  [[ $output == *"already exists on ct and was not overwritten"* ]]
  [[ $output == *"pushed $UP/a.txt"* ]]
  [ "$(cat "$UP/b.txt")" = OLD ]
  [ "$(cat "$UP/a.txt")" = NEW-a ]
  if cmp -s "$HOME/b.txt" "$UP/b.txt"; then return 1; fi
  [ "$(cat "$HOME/b.txt")" = NEW-b ]
  no_tmp_left "$UP"
}

@test "push: a missing remote directory fails cleanly with no files left behind" {
  write_config
  printf 'x' >"$HOME/a.txt"
  run "$FM" push "$HOME/a.txt" "$RH/nodir"
  [ "$status" -eq 1 ]
  [[ $output == *"pushing $HOME/a.txt failed"* ]]
  # the remote shell's own message passes through; dash and bash word it differently
  [[ $output == *"cannot create"* || $output == *"No such file or directory"* ]] || { echo "neither dash's nor bash's own message passed through: $output"; return 1; }
  [ ! -e "$RH/nodir" ]
  no_tmp_left "$RH"
}

@test "push: every file is validated before the first connection, so nothing partial happens" {
  write_config
  printf 'good' >"$HOME/a.txt"
  run "$FM" push "$HOME/a.txt" "$HOME/missing.txt" "$UP"
  [ "$status" -eq 2 ]
  [[ $output == *"not a regular file: $HOME/missing.txt"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
  [ -z "$(ls -A "$UP")" ]

  chmod 000 "$HOME/a.txt"
  run "$FM" push "$HOME/a.txt" "$UP"
  [ "$status" -eq 2 ]
  [[ $output == *"not readable (permission denied)"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]

  mkdir -p "$HOME/adir"
  run "$FM" push "$HOME/adir" "$UP"
  [ "$status" -eq 2 ]
  [[ $output == *"not a regular file"* ]]

  nl=$'bad\nname.txt'
  printf 'x' >"$HOME/$nl"
  run "$FM" push "$HOME/$nl" "$UP"
  [ "$status" -eq 2 ]
  [[ $output == *"control characters"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
  [ -z "$(ls -A "$UP")" ]
}

@test "push: usage errors and a missing route fail before any connection" {
  write_config
  for args in "" "onlyone"; do
    # shellcheck disable=SC2086 # exercising the raw argument shapes
    run "$FM" push $args
    [ "$status" -eq 2 ] || { echo "accepted: '$args'"; return 1; }
  done
  [ "$(count_calls '^ssh')" -eq 0 ]
  printf 'x' >"$HOME/a.txt"
  run "$FM" push "$HOME/a.txt" $'up\tbad'
  [ "$status" -eq 2 ]
  rm "$HOME/.ssh/device-key"
  run "$FM" push "$HOME/a.txt" "$UP"
  [ "$status" -eq 2 ]
  [[ $output == *"device key"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "push: transport failure stops the run and reports the attempted destination as unknown" {
  write_config
  printf 'a' >"$HOME/a.txt"
  printf 'b' >"$HOME/b.txt"
  FAKE_FILE_MODE=255 run "$FM" push "$HOME/a.txt" "$HOME/b.txt" "$UP"
  [ "$status" -eq 4 ]
  [[ $output == *"could not reach ct over SSH"* ]]
  [[ $output == *"outcome unknown for $UP/a.txt (it may already exist)"* ]]
  [[ $output == *"later files were not attempted"* ]]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ -z "$(ls -A "$UP")" ]
}

@test "push: remote refusal outcomes map to collision and failure exits" {
  write_config
  printf 'a' >"$HOME/a.txt"
  FAKE_FILE_MODE=10 run "$FM" push "$HOME/a.txt" "$UP"
  [ "$status" -eq 7 ]
  [ -z "$(ls -A "$UP")" ]
  FAKE_FILE_MODE=11 run "$FM" push "$HOME/a.txt" "$UP"
  [ "$status" -eq 1 ]
  [[ $output == *"failed (status 11)"* ]]
  [ -z "$(ls -A "$UP")" ]
}

@test "push: never deletes or moves the source files" {
  write_config
  printf 'data' >"$HOME/keep me.txt"
  before=$(home_listing)
  FAKE_FILE_MODE=255 run "$FM" push "$HOME/keep me.txt" "$UP"
  [ "$status" -eq 4 ]
  [ "$(home_listing)" = "$before" ]
  run "$FM" push "$HOME/keep me.txt" "$UP"
  [ "$status" -eq 0 ]
  [ "$(home_listing)" = "$before" ]
}

@test "push: OpenSSH pipe EOF on disconnect never publishes a truncated payload" {
  write_config
  printf 'complete source payload' >"$HOME/source.txt"
  FAKE_FILE_MODE=short-eof run "$FM" push "$HOME/source.txt" "$UP"
  [ "$status" -eq 4 ]
  [ "$(cat "$FAKE_STATE/remote-status")" -eq 11 ]
  [ ! -e "$UP/source.txt" ]
  [ "$(cat "$HOME/source.txt")" = 'complete source payload' ]
  no_tmp_left "$UP"
}

@test "shot: OpenSSH pipe EOF on disconnect never publishes a partial screenshot or suffix" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot pictures scroll.png '2023-01-01 00:00'
  FAKE_FILE_MODE=short-eof run "$FM" shot
  [ "$status" -eq 4 ]
  [ "$(cat "$FAKE_STATE/remote-status")" -eq 11 ]
  [ -z "$(ls -A "$UP")" ]
  [ "$(cat "$HOME/storage/pictures/Screenshots/scroll.png")" = 'shot scroll.png' ]
}

@test "push: an empty regular file is a complete payload" {
  write_config
  : >"$HOME/empty.bin"
  run "$FM" push "$HOME/empty.bin" "$UP"
  [ "$status" -eq 0 ]
  [ -f "$UP/empty.bin" ]
  [ ! -s "$UP/empty.bin" ]
  no_tmp_left "$UP"
}

# --- push --recent-download ---------------------------------------------

# make_download NAME AGE_MINUTES: a file in ~/storage/downloads with content
# "dl NAME", modified AGE_MINUTES ago.
make_download() {
  mkdir -p "$HOME/storage/downloads"
  printf 'dl %s' "$1" >"$HOME/storage/downloads/$1"
  touch -d "@$(($(date +%s) - $2 * 60))" "$HOME/storage/downloads/$1"
}

@test "push --recent-download: newest download goes to FM_UPLOAD_DIR by default" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_download old.pdf 30
  make_download 'new file.png' 1
  make_download mid.txt 10
  run "$FM" push --recent-download
  [ "$status" -eq 0 ]
  [[ $output == *"pushed $UP/new file.png"* ]]
  [ "$(cat "$UP/new file.png")" = 'dl new file.png' ]
  [ ! -e "$UP/mid.txt" ] && [ ! -e "$UP/old.pdf" ]
}

@test "push --recent-download --count N: the N newest, skipping dirs, hidden and partial files" {
  write_config
  make_download a.txt 40
  make_download b.txt 30
  make_download c.txt 20
  make_download .hidden 1
  make_download going.crdownload 1
  make_download going.part 1
  mkdir -p "$HOME/storage/downloads/termux-download" "$HOME/storage/downloads/Chrome"
  printf 'nested' >"$HOME/storage/downloads/Chrome/nested.txt"
  dest=$RH/explicit
  mkdir -p "$dest"
  run "$FM" push --recent-download --count 2 "$dest"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^pushed ')" -eq 2 ]
  [ -e "$dest/c.txt" ] && [ -e "$dest/b.txt" ] && [ ! -e "$dest/a.txt" ]
  [ "$(find "$dest" -type f | wc -l)" -eq 2 ]
  # more than available: pushes what exists and says so; collisions are exit 7
  run "$FM" push --recent-download --count=5 "$dest"
  [ "$status" -eq 7 ]
  [[ $output == *"only 3 recent download(s) found"* ]]
  [[ $output == *"pushed $dest/a.txt"* ]]
  [[ $output == *"$dest/c.txt already exists"* ]]
}

@test "push --recent-download: usage errors and missing downloads fail before ssh" {
  write_config
  make_download a.txt 1
  for args in '--recent-download --count 0' '--recent-download --count abc' \
    '--recent-download --count 51' '--recent-download --count' '--count 2 a.txt up' \
    '--recent-download up extra'; do
    # shellcheck disable=SC2086 # word splitting is the point
    run "$FM" push $args
    [ "$status" -eq 2 ]
  done
  # no DEST_DIR and no FM_UPLOAD_DIR
  run "$FM" push --recent-download
  [ "$status" -eq 2 ]
  [[ $output == *"FM_UPLOAD_DIR is unset"* ]]
  rm -rf "$HOME/storage"
  run "$FM" push --recent-download "$UP"
  [ "$status" -eq 5 ]
  [[ $output == *"termux-setup-storage"* ]]
  mkdir -p "$HOME/storage/downloads/sub"
  run "$FM" push --recent-download "$UP"
  [ "$status" -eq 5 ]
  [[ $output == *"no downloads found"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

# --- pull ----------------------------------------------------------------

@test "pull: binary and unicode content lands byte-exact with mode 644 and no leftovers" {
  write_config
  name=$'data \xe2\x9c\x93 file.bin'
  printf 'bin\x00\n caf\xc3\xa9 \xe2\x9c\x93\r\n' >"$UP/$name"
  run "$FM" pull "$UP/$name" "$HOME/out.bin"
  [ "$status" -eq 0 ]
  [[ $output == *"pulled $UP/$name -> $HOME/out.bin"* ]]
  cmp "$UP/$name" "$HOME/out.bin"
  [ "$(stat -c %a "$HOME/out.bin")" = 644 ]
  no_tmp_left "$HOME"
}

@test "pull: default destination is Downloads/termux-download, created on first use" {
  write_config
  printf 'x' >"$UP/f.txt"
  mkdir -p "$HOME/storage/downloads" "$HOME/dest"
  run "$FM" pull "$UP/f.txt"
  [ "$status" -eq 0 ]
  dl=$HOME/storage/downloads/termux-download
  [[ $output == *"pulled $UP/f.txt -> $dl/f.txt"* ]]
  [ "$(cat "$dl/f.txt")" = x ]
  # the current directory is no longer the default
  ( cd "$HOME/dest" && "$FM" pull "$UP/f.txt" ) || [ "$?" -eq 7 ]
  [ ! -e "$HOME/dest/f.txt" ]
  # pulling the same thing again collides, never overwrites
  run "$FM" pull "$UP/f.txt"
  [ "$status" -eq 7 ]
  no_tmp_left "$dl"
}

@test "pull: without LOCAL and without ~/storage/downloads refuses before ssh" {
  write_config
  printf 'x' >"$UP/f.txt"
  run "$FM" pull "$UP/f.txt"
  [ "$status" -eq 2 ]
  [[ $output == *"termux-setup-storage"* ]]
  [ ! -e "$HOME/storage" ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "pull: an existing local file is never overwritten or truncated" {
  write_config
  printf 'NEW' >"$UP/f.txt"
  printf 'OLD-and-longer' >"$HOME/f.txt"
  run "$FM" pull "$UP/f.txt" "$HOME/f.txt"
  [ "$status" -eq 7 ]
  [[ $output == *"already exists and was not overwritten"* ]]
  [ "$(cat "$HOME/f.txt")" = OLD-and-longer ]
  no_tmp_left "$HOME"
}

@test "pull: a missing remote file, and a remote directory as REMOTE, fail with nothing written" {
  write_config
  run "$FM" pull "$UP/nope.txt" "$HOME/nope.txt"
  [ "$status" -eq 1 ]
  [[ $output == *"could not read $UP/nope.txt"* ]]
  [[ $output == *"No such file"* ]]
  [ ! -e "$HOME/nope.txt" ]
  no_tmp_left "$HOME"
  run "$FM" pull "$UP/" "$HOME/x"
  [ "$status" -eq 2 ]
  run "$FM" pull "$UP" "$HOME/x"
  [ "$status" -eq 1 ] # cat of a directory fails remotely
  [ ! -e "$HOME/x" ]
}

@test "pull: transport failure, bad paths and a missing destination directory" {
  write_config
  printf 'x' >"$UP/f.txt"
  FAKE_FILE_MODE=255 run "$FM" pull "$UP/f.txt" "$HOME/f.txt"
  [ "$status" -eq 4 ]
  [ ! -e "$HOME/f.txt" ]
  no_tmp_left "$HOME"
  reset_fakes
  run "$FM" pull "$UP/f.txt" "$HOME/nodir/f.txt"
  [ "$status" -eq 2 ]
  [[ $output == *"destination directory does not exist"* ]]
  run "$FM" pull $'a\tb' "$HOME/x"
  [ "$status" -eq 2 ]
  run "$FM" pull "$UP/f.txt" extra1 extra2
  [ "$status" -eq 2 ]
  run "$FM" pull "" "$HOME/x"
  [ "$status" -eq 2 ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "pull: hostile remote names come back as literal local names" {
  write_config
  evil="shot \$(id > pwned2); rm -rf ~.png"
  printf 'payload' >"$UP/$evil"
  run "$FM" pull "$UP/$evil" "$HOME/evil out.png"
  [ "$status" -eq 0 ]
  cmp "$UP/$evil" "$HOME/evil out.png"
  [ ! -e "$UP/pwned2" ] && [ ! -e "$HOME/pwned2" ]
}

@test "pull: a leading-dash local name and a leading-dash relative remote path are safe" {
  write_config
  printf 'dash' >"$UP/-weird.txt"
  ( cd "$HOME" && "$FM" pull "$UP/-weird.txt" ./ )
  [ "$(cat "$HOME/-weird.txt")" = dash ]
  mkdir -p "$HOME/storage/downloads"
  "$FM" pull "$UP/-weird.txt"
  [ "$(cat "$HOME/storage/downloads/termux-download/-weird.txt")" = dash ]
  mkdir -p "$RH/-dd"
  printf 'relremote' >"$RH/-dd/-r.txt"
  ( cd "$RH" && "$FM" pull '-dd/-r.txt' "$HOME/r.txt" )
  [ "$(cat "$HOME/r.txt")" = relremote ]
}

# --- pick ----------------------------------------------------------------

@test "pick save: delayed StorageGetAPI selection survives CLI exit without automatic upload" {
  run "$FM" pick save "$HOME/chosen name.jpg"
  [ "$status" -eq 0 ]
  pending=$(cat "$FAKE_STATE/picker-path")
  [[ $output == *"pending picker path: $pending"* ]]
  [[ $output == *"copy completion unconfirmed; nothing uploaded"* ]]
  [ ! -e "$pending" ]
  [ -d "${pending%/*}" ]
  [ "$(stat -c %a "${pending%/*}")" = 700 ]
  [ "$(count_calls '^ssh')" -eq 0 ]
  picker_result complete
  [ -s "$pending" ]
  [ "${pending##*/}" = 'chosen name.jpg' ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "pick save: explicit push of a user-verified completed local copy preserves the source" {
  write_config
  run "$FM" pick save "$HOME/photo.jpg"
  [ "$status" -eq 0 ]
  picker_result complete
  pending=$(cat "$FAKE_STATE/picker-path")
  run "$FM" push "$pending" "$UP"
  [ "$status" -eq 0 ]
  cmp "$pending" "$UP/photo.jpg"
  python3 - "$UP/photo.jpg" <<'PYRESULT'
import pathlib, sys
assert pathlib.Path(sys.argv[1]).read_bytes() == b"complete selected photo\x00original"
PYRESULT
}

@test "pick save: cancellation and failed partial copies give no completion signal or upload" {
  for result in cancel partial-error; do
    run "$FM" pick save "$HOME/$result.jpg"
    [ "$status" -eq 0 ]
    [[ $output == *"selection, cancellation and copy completion cannot be confirmed"* ]]
    pending=$(cat "$FAKE_STATE/picker-path")
    picker_result "$result"
    [ -d "${pending%/*}" ]
    if [ "$result" = cancel ]; then
      [ ! -e "$pending" ]
    else
      [ "$(cat "$pending")" = partial ]
    fi
    [ "$(count_calls '^ssh')" -eq 0 ]
    [ -z "$(ls -A "$UP")" ]
  done
}

@test "pick save: launch errors and timeouts retain the disclosed pending directory" {
  FAKE_PICK=fail run "$FM" pick save "$HOME/fail.jpg"
  [ "$status" -eq 1 ]
  pending=$(cat "$FAKE_STATE/picker-path")
  [ -d "${pending%/*}" ]
  [[ $output == *"pending staging retained"* ]]
  FAKE_TIMEOUT=1 run "$FM" pick save "$HOME/timeout.jpg"
  [ "$status" -eq 5 ]
  [[ $output == *"timed out after 300s"* ]]
  [ "$(find "$HOME" -name 'fm-pick-*' -type d | wc -l)" -eq 2 ]
  FAKE_PICK=permission run "$FM" pick save "$HOME/denied.jpg"
  [ "$status" -eq 0 ]
  [[ $output == *"ERROR: file parent directory permission denied"* ]]
  [[ $output == *"copy completion unconfirmed"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "pick save: interrupted launch leaves the disclosed path available for a later copy" {
  FAKE_PICK=interrupt run "$FM" pick save "$HOME/photo.jpg"
  [ "$status" -eq 143 ]
  pending=$(cat "$FAKE_STATE/picker-path")
  [[ $output == *"pending picker path: $pending"* ]]
  [ -d "${pending%/*}" ]
  picker_result complete
  [ -s "$pending" ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "pick save: invalid arguments and missing app never create staging" {
  run "$FM" pick push remote
  [ "$status" -eq 2 ]
  run "$FM" pick save
  [ "$status" -eq 2 ]
  for name in '' "$HOME/" "$HOME/." "$HOME/.." "$HOME/missing/file" $'bad\nname'; do
    run "$FM" pick save "$name"
    [ "$status" -eq 2 ]
  done
  hide_fixture termux-storage-get
  run "$FM" pick save "$HOME/file.jpg"
  [ "$status" -eq 5 ]
  [ -z "$(find "$HOME" -name 'fm-pick-*')" ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

# --- share ---------------------------------------------------------------

@test "share: ShareAPI delayed recipient gets original JPEG filename, MIME and bytes after CLI exit" {
  write_config
  name=$'caf\xc3\xa9 photo.JPG'
  printf 'photo\x00original\n' >"$UP/$name"
  mkdir "$HOME/retained photos"
  run "$FM" share "$UP/$name" "$HOME/retained photos"
  [ "$status" -eq 0 ]
  [[ $output == *"retained $HOME/retained photos/$name; remove it manually"* ]]
  [[ $output == *"recipient delivery is unconfirmed"* ]]
  [ "$(cat "$FAKE_STATE/share-default-receiver")" = false ]
  [ "$(cat "$FAKE_STATE/share-mime")" = image/jpeg ]
  [ "$(cat "$FAKE_STATE/share-file")" = "$HOME/retained photos/$name" ]
  cmp "$UP/$name" "$(cat "$FAKE_STATE/share-file")"
  no_tmp_left "$SANDBOX/tmp"
}

@test "share: a failed, interrupted or missing download never opens the sheet" {
  write_config
  run "$FM" share "$UP/missing.txt" "$HOME"
  [ "$status" -eq 1 ]
  [[ $output == *"could not read $UP/missing.txt"* ]]
  [ "$(count_calls '^termux-share')" -eq 0 ]
  no_tmp_left "$HOME"
  FAKE_FILE_MODE=255 run "$FM" share "$UP/missing.txt" "$HOME"
  [ "$status" -eq 4 ]
  [ "$(count_calls '^termux-share')" -eq 0 ]
  [ ! -e "$HOME/missing.txt" ]
}

@test "share: API failure and timeout retain disclosed copies, missing app downloads nothing" {
  write_config
  printf 'x' >"$UP/d.txt"
  FAKE_SHARE=fail run "$FM" share "$UP/d.txt" "$HOME"
  [ "$status" -eq 1 ]
  [[ $output == *"share request failed"* ]]
  [[ $output == *"retained $HOME/d.txt; remove it manually"* ]]
  cmp "$UP/d.txt" "$HOME/d.txt"
  printf 'timeout payload' >"$UP/t.txt"
  FAKE_SHARE=timeout run "$FM" share "$UP/t.txt" "$HOME"
  [ "$status" -eq 5 ]
  [[ $output == *"share request timed out after 300s"* ]]
  [[ $output == *"retained $HOME/t.txt; remove it manually"* ]]
  cmp "$UP/t.txt" "$HOME/t.txt"
  no_tmp_left "$SANDBOX/tmp"
  hide_fixture termux-share
  printf 'x' >"$UP/e.txt"
  reset_fakes
  run "$FM" share "$UP/e.txt" "$HOME"
  [ "$status" -eq 5 ]
  [[ $output == *"Termux:API"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
  [ ! -e "$HOME/e.txt" ]
}

@test "share: interruption during the API request preserves the disclosed copy" {
  write_config
  printf 'original photo' >"$UP/photo.jpg"
  FAKE_SHARE=interrupt run "$FM" share "$UP/photo.jpg" "$HOME"
  [ "$status" -eq 143 ]
  [[ $output == *"retained $HOME/photo.jpg; remove it manually"* ]]
  cmp "$UP/photo.jpg" "$HOME/photo.jpg"
}

@test "share: existing retained files and directories never reach the chooser" {
  write_config
  printf 'remote' >"$UP/photo.jpg"
  printf 'previous download' >"$HOME/photo.jpg"
  run "$FM" share "$UP/photo.jpg" "$HOME"
  [ "$status" -eq 7 ]
  [ "$(cat "$HOME/photo.jpg")" = 'previous download' ]
  [ "$(count_calls '^termux-share')" -eq 0 ]
  rm "$HOME/photo.jpg"
  mkdir "$HOME/photo.jpg"
  run "$FM" share "$UP/photo.jpg" "$HOME"
  [ "$status" -eq 7 ]
  [ -z "$(ls -A "$HOME/photo.jpg")" ]
  [ "$(count_calls '^termux-share')" -eq 0 ]
}

@test "share: explicit local directory, valid remote basename and arity are required" {
  write_config
  for args in 'share' 'share remote' 'share a b c'; do
    # shellcheck disable=SC2086
    run "$FM" $args
    [ "$status" -eq 2 ]
  done
  for local_dir in '' "$HOME/missing" $'bad\npath'; do
    run "$FM" share "$UP/photo.jpg" "$local_dir"
    [ "$status" -eq 2 ]
  done
  for remote in '' "$UP/" "$UP/." "$UP/.."; do
    run "$FM" share "$remote" "$HOME"
    [ "$status" -eq 2 ]
  done
  [ "$(count_calls '^ssh')" -eq 0 ]
  [ "$(count_calls '^termux-share')" -eq 0 ]
}

@test "share: leading-dash local directory keeps the original filename" {
  write_config
  printf 'png bytes' >"$UP/photo.png"
  mkdir "$HOME/-retained"
  ( cd "$HOME" && "$FM" share "$UP/photo.png" -retained )
  [ "$(cat "$FAKE_STATE/share-mime")" = image/png ]
  cmp "$UP/photo.png" "$HOME/-retained/photo.png"
}

# --- shot ----------------------------------------------------------------

@test "shot: uploads the newest screenshot across both storage folders and all formats, to the sub-second" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot pictures old.png '2000-01-01 00:00'
  # Explicit mtimes define the newest-file contract across directories and
  # formats, rejecting first-directory-only scans and second-level rounding.
  make_shot pictures newest.png '2020-01-01 00:00:00.100'
  make_shot pictures $'caf\xc3\xa9 shot.png' '2010-01-01 00:00'
  make_shot dcim older.JPG '2020-01-01 00:00:00.050'
  make_shot dcim 'newest shot.JpEg' '2020-01-01 00:00:00.200'
  d=$HOME/storage/pictures/Screenshots
  printf 'not an image' >"$d/zz-newest.txt"
  touch -d '2030-01-01 00:00' "$d/zz-newest.txt"
  mkdir -p "$d/subdir"
  printf 'nested newer' >"$d/subdir/deep.png"
  touch -d '2040-01-01 00:00' "$d/subdir/deep.png"
  run "$FM" shot
  [ "$status" -eq 0 ]
  [[ $output == *"uploaded $HOME/storage/dcim/Screenshots/newest shot.JpEg -> $UP/newest shot.JpEg"* ]]
  cmp "$HOME/storage/dcim/Screenshots/newest shot.JpEg" "$UP/newest shot.JpEg"
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [ ! -e "$UP/zz-newest.txt" ]
  [ ! -e "$UP/deep.png" ]
  no_tmp_left "$UP"
}

@test "shot: falls back to the DCIM screenshots directory" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot dcim only.png '2021-06-01 00:00'
  run "$FM" shot
  [ "$status" -eq 0 ]
  [[ $output == *"dcim/Screenshots/only.png -> $UP/only.png"* ]]
}

@test "shot: REMOTE_DIR argument overrides FM_UPLOAD_DIR; config and env are honored" {
  write_config
  make_shot pictures s.png '2022-01-01 00:00'
  mkdir -p "$RH/argdir"
  run "$FM" shot
  [ "$status" -eq 2 ]
  [[ $output == *"FM_UPLOAD_DIR is unset or empty"* ]]
  run "$FM" shot "$RH/argdir"
  [ "$status" -eq 0 ]
  [ -f "$RH/argdir/s.png" ]
  write_config "FM_UPLOAD_DIR=$RH/fromconf"
  mkdir -p "$RH/fromconf"
  run "$FM" shot
  [ "$status" -eq 0 ]
  [ -f "$RH/fromconf/s.png" ]
  mkdir -p "$RH/fromenv"
  FM_UPLOAD_DIR="$RH/fromenv" run "$FM" shot
  [ "$status" -eq 0 ]
  [ -f "$RH/fromenv/s.png" ]
}

@test "shot: FM_UPLOAD_DIR validation" {
  write_config
  run env FM_UPLOAD_DIR= "$FM" shot
  [ "$status" -eq 2 ]
  [[ $output == *"FM_UPLOAD_DIR is unset or empty"* ]]
  run "$FM" shot
  [ "$status" -eq 2 ]
  [[ $output == *"FM_UPLOAD_DIR is unset or empty"* ]]
  make_shot pictures s.png '2022-01-01 00:00'
  FM_UPLOAD_DIR=$'a\tb' run "$FM" shot
  [ "$status" -eq 2 ]
  [[ $output == *"control characters"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
  write_config 'FM_UPLOAD_DIR="shots dir"'
  run "$FM" config
  [ "$status" -eq 0 ]
  [[ $output == *"FM_UPLOAD_DIR=shots dir"* ]]
}

@test "shot: a collision renames to name-1.ext instead of overwriting" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot pictures 'scroll.png' '2023-01-01 00:00'
  printf 'OLD' >"$UP/scroll.png"
  run "$FM" shot
  [ "$status" -eq 0 ]
  [[ $output == *"-> $UP/scroll-1.png"* ]]
  [ "$(cat "$UP/scroll.png")" = OLD ]
  cmp "$HOME/storage/pictures/Screenshots/scroll.png" "$UP/scroll-1.png"
  no_tmp_left "$UP"
}

@test "shot: hostile screenshot names transfer literally" {
  write_config "FM_UPLOAD_DIR=$UP"
  d=$HOME/storage/pictures/Screenshots
  mkdir -p "$d"
  evil="shot \$(id > pwned3).png"
  printf 'img' >"$d/$evil"
  touch -d '2025-01-01 00:00' "$d/$evil"
  run "$FM" shot
  [ "$status" -eq 0 ]
  [ -f "$UP/$evil" ]
  cmp "$d/$evil" "$UP/$evil"
  [ ! -e "$UP/pwned3" ] && [ ! -e "$d/pwned3" ]
}

@test "shot: no storage or no screenshots is a dependency failure with the setup hint" {
  write_config "FM_UPLOAD_DIR=$UP"
  run "$FM" shot
  [ "$status" -eq 5 ]
  [[ $output == *"termux-setup-storage"* ]]
  mkdir -p "$HOME/storage/pictures/Screenshots"
  run "$FM" shot
  [ "$status" -eq 5 ]
  [[ $output == *"no screenshots found"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "shot: transport failure and usage errors" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot pictures s.png '2022-01-01 00:00'
  FAKE_FILE_MODE=255 run "$FM" shot
  [ "$status" -eq 4 ]
  [ -z "$(ls -A "$UP")" ]
  run "$FM" shot a b
  [ "$status" -eq 2 ]
}

# --- shared config surface ----------------------------------------------

@test "file commands do not require FM_SESSION" {
  cfg=$SANDBOX/nosession.conf
  printf 'FM_HOST=ct\nFM_HOSTNAME=ct110.twingate.test\nFM_SSH_USER=device\nFM_KEY_NAME=device-key\nFM_UPLOAD_DIR=%s\n' "$UP" >"$cfg"
  mkdir -p "$HOME/.ssh"
  : >"$HOME/.ssh/device-key"
  make_shot pictures s.png '2022-01-01 00:00'
  FM_CONFIG=$cfg run "$FM" shot
  [ "$status" -eq 0 ]
  [[ $output == *"-> $UP/s.png"* ]]
}

@test "help lists the file commands and the new exit codes" {
  run "$FM" help
  [ "$status" -eq 0 ]
  for word in push pull pick share shot; do
    [[ $output == *"$word"* ]] || { echo "help missing: $word"; return 1; }
  done
  [[ $output == *"6 unsupported"* && $output == *"7 name collision"* ]]
}

@test "the private key file is never read, written or echoed" {
  write_config
  printf 'FAKE-KEY-MATERIAL' >"$HOME/.ssh/device-key"
  chmod 600 "$HOME/.ssh/device-key"
  printf 'x' >"$HOME/a.txt"
  FAKE_FILE_MODE=255 run "$FM" push "$HOME/a.txt" "$UP"
  [ "$status" -eq 4 ]
  run "$FM" push "$HOME/a.txt" "$UP"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.ssh/device-key")" = FAKE-KEY-MATERIAL ]
  refute grep -F 'FAKE-KEY-MATERIAL' "$FAKE_LOG"
  refute grep -F 'FAKE-KEY-MATERIAL' "$FAKE_STATE/ssh-effective"
}

@test "publication: native Linux no-replace rejects racing files, directories and all symlink targets in both directions" {
  write_config
  intercept_publication
  printf 'source bytes' >"$HOME/source.jpg"
  printf 'remote bytes' >"$UP/remote.jpg"
  printf 'link target bytes' >"$SANDBOX/referent"
  mkdir "$SANDBOX/link-dir"
  for direction in push pull; do
    for kind in file directory symlink-file symlink-dir symlink-dangling; do
      mode=$kind
      case $kind in
        symlink-file) mode=symlink; link=$SANDBOX/referent ;;
        symlink-dir) mode=symlink; link=$SANDBOX/link-dir ;;
        symlink-dangling) mode=symlink; link=$SANDBOX/absent ;;
        *) link= ;;
      esac
      if [ "$direction" = push ]; then
        target=$UP/source.jpg
        FAKE_RENAME_MODE=$mode FAKE_RENAME_TARGET=$target FAKE_RENAME_LINK=$link run "$FM" push "$HOME/source.jpg" "$UP"
      else
        target=$HOME/download.jpg
        FAKE_RENAME_MODE=$mode FAKE_RENAME_TARGET=$target FAKE_RENAME_LINK=$link run "$FM" pull "$UP/remote.jpg" "$target"
      fi
      [ "$status" -eq 7 ] || { echo "$direction/$kind: $output"; return 1; }
      case $kind in
        file) [ "$(cat "$target")" = rival ]; rm "$target" ;;
        directory) [ -z "$(ls -A "$target")" ]; rmdir "$target" ;;
        symlink-*) [ "$(readlink "$target")" = "$link" ]; rm "$target" ;;
      esac
      [ "$(cat "$HOME/source.jpg")" = 'source bytes' ]
      [ "$(cat "$UP/remote.jpg")" = 'remote bytes' ]
      [ "$(cat "$SANDBOX/referent")" = 'link target bytes' ]
      [ -z "$(ls -A "$SANDBOX/link-dir")" ]
      [ ! -e "$SANDBOX/absent" ]
      no_tmp_left "$HOME"
      no_tmp_left "$UP"
    done
  done
}

@test "publication: two concurrent CLI uploads have exactly one winner without replacing either source" {
  write_config
  mkdir "$HOME/a" "$HOME/b"
  printf 'first writer' >"$HOME/a/photo.jpg"
  printf 'second writer' >"$HOME/b/photo.jpg"
  python3 - "$FM" "$HOME/a/photo.jpg" "$HOME/b/photo.jpg" "$UP" <<'PYRACE'
import pathlib, subprocess, sys
processes = [subprocess.Popen([sys.argv[1], "push", source, sys.argv[4]], stdout=subprocess.PIPE, stderr=subprocess.PIPE) for source in sys.argv[2:4]]
results = [process.communicate() for process in processes]
assert sorted(process.returncode for process in processes) == [0, 7], results
assert pathlib.Path(sys.argv[4], "photo.jpg").read_bytes() in (b"first writer", b"second writer")
assert pathlib.Path(sys.argv[2]).read_bytes() == b"first writer"
assert pathlib.Path(sys.argv[3]).read_bytes() == b"second writer"
PYRACE
  no_tmp_left "$UP"
}

@test "publication: native no-replace rejects existing dangling links without following them" {
  write_config
  printf 'payload' >"$HOME/photo.jpg"
  ln -s "$UP/absent" "$UP/photo.jpg"
  run "$FM" push "$HOME/photo.jpg" "$UP"
  [ "$status" -eq 7 ]
  [ "$(readlink "$UP/photo.jpg")" = "$UP/absent" ]
  ln -s "$HOME/absent" "$HOME/download.jpg"
  run "$FM" pull "$HOME/photo.jpg" "$HOME/download.jpg"
  [ "$status" -eq 7 ]
  [ "$(readlink "$HOME/download.jpg")" = "$HOME/absent" ]
  [ ! -e "$UP/absent" ]
  [ ! -e "$HOME/absent" ]
}

@test "publication: unsupported kernel or filesystem refuses in both directions without a weaker fallback" {
  write_config "FM_UPLOAD_DIR=$UP"
  intercept_publication
  printf 'keep source' >"$HOME/photo.jpg"
  printf 'keep remote' >"$UP/remote.jpg"
  make_shot pictures scroll.png '2023-01-01 00:00'
  for mode in unsupported no-syscall invalid-flags; do
    FAKE_RENAME_MODE=$mode run "$FM" push "$HOME/photo.jpg" "$UP"
    [ "$status" -eq 6 ]
    [[ $output == *"strict atomic no-replace publication"* ]]
    [ ! -e "$UP/photo.jpg" ]
    FAKE_RENAME_MODE=$mode run "$FM" pull "$UP/remote.jpg" "$HOME/download.jpg"
    [ "$status" -eq 6 ]
    [ ! -e "$HOME/download.jpg" ]
    FAKE_RENAME_MODE=$mode run "$FM" shot
    [ "$status" -eq 6 ]
    [ ! -e "$UP/scroll.png" ]
    [ ! -e "$UP/scroll-1.png" ]
    [ "$(cat "$HOME/photo.jpg")" = 'keep source' ]
    [ "$(cat "$UP/remote.jpg")" = 'keep remote' ]
    no_tmp_left "$UP"
    no_tmp_left "$HOME"
  done
}

@test "publication: permission failures are errors rather than collisions or screenshot retries" {
  write_config "FM_UPLOAD_DIR=$UP"
  intercept_publication
  printf 'source' >"$HOME/photo.jpg"
  printf 'remote' >"$UP/remote.jpg"
  make_shot pictures scroll.png '2023-01-01 00:00'
  FAKE_RENAME_MODE=permission run "$FM" push "$HOME/photo.jpg" "$UP"
  [ "$status" -eq 1 ]
  FAKE_RENAME_MODE=permission run "$FM" pull "$UP/remote.jpg" "$HOME/download.jpg"
  [ "$status" -eq 1 ]
  [[ $output == *"Permission denied"* ]]
  FAKE_RENAME_MODE=permission run "$FM" shot
  [ "$status" -eq 1 ]
  [ "$(count_calls '^ssh')" -eq 3 ]
  [ ! -e "$UP/scroll-1.png" ]
  [ ! -e "$HOME/download.jpg" ]
  no_tmp_left "$UP"
  no_tmp_left "$HOME"
}

@test "shot: authoritative late collision retries the suffix for every destination type" {
  write_config "FM_UPLOAD_DIR=$UP"
  intercept_publication
  make_shot pictures scroll.png '2023-01-01 00:00'
  mkdir "$SANDBOX/link-dir"
  for mode in file directory symlink; do
    FAKE_RENAME_MODE=$mode FAKE_RENAME_TARGET=$UP/scroll.png FAKE_RENAME_LINK=$SANDBOX/link-dir run "$FM" shot
    [ "$status" -eq 0 ]
    cmp "$HOME/storage/pictures/Screenshots/scroll.png" "$UP/scroll-1.png"
    case $mode in
      file) [ "$(cat "$UP/scroll.png")" = rival ]; rm "$UP/scroll.png" ;;
      directory) [ -z "$(ls -A "$UP/scroll.png")" ]; rmdir "$UP/scroll.png" ;;
      symlink) [ "$(readlink "$UP/scroll.png")" = "$SANDBOX/link-dir" ]; rm "$UP/scroll.png" ;;
    esac
    rm "$UP/scroll-1.png"
  done
}

@test "share: racing destination directory and unsupported publication never request the chooser" {
  write_config
  intercept_publication
  printf 'original photo' >"$UP/photo.jpg"
  FAKE_RENAME_MODE=directory FAKE_RENAME_TARGET=$HOME/photo.jpg run "$FM" share "$UP/photo.jpg" "$HOME"
  [ "$status" -eq 7 ]
  [ -z "$(ls -A "$HOME/photo.jpg")" ]
  [ "$(count_calls '^termux-share')" -eq 0 ]
  rmdir "$HOME/photo.jpg"
  FAKE_RENAME_MODE=unsupported run "$FM" share "$UP/photo.jpg" "$HOME"
  [ "$status" -eq 6 ]
  [ ! -e "$HOME/photo.jpg" ]
  [ "$(count_calls '^termux-share')" -eq 0 ]
  [ "$(cat "$UP/photo.jpg")" = 'original photo' ]
}

@test "pull: transport loss after a prefix never publishes partial download bytes" {
  write_config
  printf 'complete remote payload' >"$UP/photo.jpg"
  FAKE_FILE_MODE=short-read run "$FM" pull "$UP/photo.jpg" "$HOME/photo.jpg"
  [ "$status" -eq 4 ]
  [ ! -e "$HOME/photo.jpg" ]
  [ "$(cat "$UP/photo.jpg")" = 'complete remote payload' ]
  no_tmp_left "$HOME"
}

@test "publication: missing Python runtime refuses upload and download without installing anything" {
  write_config
  printf 'source' >"$HOME/photo.jpg"
  printf 'remote' >"$UP/remote.jpg"
  minimal=$SANDBOX/no-python
  mkdir "$minimal"
  for tool in sh cat cksum mktemp sed tr rm chmod dirname readlink grep mkdir; do
    ln -s "$(command -v "$tool")" "$minimal/$tool"
  done
  ln -s "$FIXTURES/ssh" "$minimal/ssh"
  PATH=$minimal run "$FM" push "$HOME/photo.jpg" "$UP"
  [ "$status" -eq 6 ]
  [[ $output == *"requires an existing python3 runtime"* ]]
  PATH=$minimal run "$FM" pull "$UP/remote.jpg" "$HOME/download.jpg"
  [ "$status" -eq 6 ]
  [[ $output == *"requires an existing python3 runtime"* ]]
  [ ! -e "$UP/photo.jpg" ]
  [ ! -e "$HOME/download.jpg" ]
  [ "$(cat "$HOME/photo.jpg")" = source ]
  [ "$(cat "$UP/remote.jpg")" = remote ]
  no_tmp_left "$UP"
  no_tmp_left "$HOME"
}

@test "push: publication errors dominate collisions regardless of file order" {
  write_config
  intercept_publication
  printf 'source collision' >"$HOME/taken.jpg"
  printf 'source failure' >"$HOME/fail.jpg"
  printf 'original destination' >"$UP/taken.jpg"
  FAKE_RENAME_MODE=permission FAKE_RENAME_TARGET=$UP/fail.jpg run "$FM" push "$HOME/taken.jpg" "$HOME/fail.jpg" "$UP"
  [ "$status" -eq 1 ]
  FAKE_RENAME_MODE=permission FAKE_RENAME_TARGET=$UP/fail.jpg run "$FM" push "$HOME/fail.jpg" "$HOME/taken.jpg" "$UP"
  [ "$status" -eq 1 ]
  [ "$(cat "$UP/taken.jpg")" = 'original destination' ]
  [ ! -e "$UP/fail.jpg" ]
  [ "$(cat "$HOME/taken.jpg")" = 'source collision' ]
  [ "$(cat "$HOME/fail.jpg")" = 'source failure' ]
}

@test "pull: local ENOSPC and EDQUOT refuse publication despite a successful remote status" {
  write_config
  cc -shared -fPIC -o "$SANDBOX/write-error.so" "$REPO/tests/fixtures/write-error.c" -ldl
  printf 'complete remote payload' >"$UP/photo.jpg"
  for error in space quota; do
    for destination in path directory default existing; do
      mkdir "$HOME/$error-$destination"
      dir=$HOME/$error-$destination
      case $destination in
        path) target=$dir/renamed.jpg; args=("$target") ;;
        directory) target=$dir/photo.jpg; args=("$dir") ;;
        default)
          dir=$HOME/storage/downloads/termux-download
          mkdir -p "$dir"
          target=$dir/photo.jpg
          args=()
          ;;
        existing) target=$dir/photo.jpg; printf 'existing destination' >"$target"; args=("$target") ;;
      esac
      (
        cd "$dir"
        LD_PRELOAD=$(fault_preload "$SANDBOX/write-error.so") FAKE_WRITE_ROOT=$HOME FAKE_WRITE_ERROR=$error FAKE_FILE_MODE=local-write-error run "$FM" pull "$UP/photo.jpg" "${args[@]}"
        [ "$status" -eq 1 ]
        [[ $output == *"could not write download to local staging"* ]]
        [ "$(cat "$FAKE_STATE/remote-status")" -eq 0 ]
      )
      if [ "$destination" = existing ]; then
        [ "$(cat "$target")" = 'existing destination' ]
      else
        [ ! -e "$target" ]
      fi
      no_tmp_left "$dir"
      [ "$(cat "$UP/photo.jpg")" = 'complete remote payload' ]
    done
  done
}

@test "share: local ENOSPC and EDQUOT never offer incomplete attachments" {
  write_config
  cc -shared -fPIC -o "$SANDBOX/write-error.so" "$REPO/tests/fixtures/write-error.c" -ldl
  printf 'complete photo payload' >"$UP/photo.jpg"
  for error in space quota; do
    LD_PRELOAD=$(fault_preload "$SANDBOX/write-error.so") FAKE_WRITE_ROOT=$HOME FAKE_WRITE_ERROR=$error FAKE_FILE_MODE=local-write-error run "$FM" share "$UP/photo.jpg" "$HOME"
    [ "$status" -eq 1 ]
    [ "$(cat "$FAKE_STATE/remote-status")" -eq 0 ]
    [ ! -e "$HOME/photo.jpg" ]
    [ "$(count_calls '^termux-share')" -eq 0 ]
    no_tmp_left "$HOME"
    [ "$(cat "$UP/photo.jpg")" = 'complete photo payload' ]
  done
}

@test "push: loss of status after publication distinguishes confirmed, unknown and unattempted files" {
  write_config
  printf 'first' >"$HOME/a.jpg"
  printf 'second' >"$HOME/b.jpg"
  printf 'third' >"$HOME/c.jpg"
  FAKE_FILE_MODE=lost-status FAKE_LOST_STATUS_CALL=2 run "$FM" push "$HOME/a.jpg" "$HOME/b.jpg" "$HOME/c.jpg" "$UP"
  [ "$status" -eq 4 ]
  [[ $output == *"pushed $UP/a.jpg"* ]]
  [[ $output == *"outcome unknown for $UP/b.jpg (it may already exist)"* ]]
  [[ $output == *"earlier 'pushed' results are confirmed; later files were not attempted"* ]]
  [[ $output == *"Check the destination before retrying"* ]]
  [ "$(cat "$FAKE_STATE/remote-status")" -eq 0 ]
  cmp "$HOME/a.jpg" "$UP/a.jpg"
  cmp "$HOME/b.jpg" "$UP/b.jpg"
  [ ! -e "$UP/c.jpg" ]
  [ "$(cat "$HOME/a.jpg")" = first ]
  [ "$(cat "$HOME/b.jpg")" = second ]
  [ "$(cat "$HOME/c.jpg")" = third ]
  [ "$(count_calls '^ssh[|]')" -eq 2 ]
  no_tmp_left "$UP"
}

@test "shot: loss of status after publication names the actual suffix and warns before retry" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot pictures scroll.png '2023-01-01 00:00'
  printf 'existing screenshot' >"$UP/scroll.png"
  FAKE_FILE_MODE=lost-status FAKE_LOST_STATUS_CALL=2 run "$FM" shot
  [ "$status" -eq 4 ]
  [[ $output == *"outcome unknown for $UP/scroll-1.png (it may already exist)"* ]]
  [[ $output == *"check the destination before retrying to avoid a duplicate suffix"* ]]
  [ "$(cat "$FAKE_STATE/remote-status")" -eq 0 ]
  [ "$(cat "$UP/scroll.png")" = 'existing screenshot' ]
  cmp "$HOME/storage/pictures/Screenshots/scroll.png" "$UP/scroll-1.png"
  [ ! -e "$UP/scroll-2.png" ]
  [ "$(count_calls '^ssh[|]')" -eq 2 ]
  no_tmp_left "$UP"
}
