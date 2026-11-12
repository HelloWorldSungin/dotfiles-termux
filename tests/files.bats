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
  [ "$(cat "$RH/-dashdir/rel.txt")" = rel ]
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
  [[ $output == *"cannot create"* || $output == *"No such file or directory"* ]]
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

@test "push: transport failure stops the run and reports which files went" {
  write_config
  printf 'a' >"$HOME/a.txt"
  printf 'b' >"$HOME/b.txt"
  FAKE_FILE_MODE=255 run "$FM" push "$HOME/a.txt" "$HOME/b.txt" "$UP"
  [ "$status" -eq 4 ]
  [[ $output == *"could not reach ct over SSH"* ]]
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

@test "pull: default destination is the basename in the current directory" {
  write_config
  printf 'x' >"$UP/f.txt"
  mkdir -p "$HOME/dest"
  ( cd "$HOME/dest" && "$FM" pull "$UP/f.txt" )
  [ "$(cat "$HOME/dest/f.txt")" = x ]
  # pulling the same thing again into the directory collides, never overwrites
  run "$FM" pull "$UP/f.txt" "$HOME/dest"
  [ "$status" -eq 7 ]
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
  ( cd "$HOME" && "$FM" pull "$UP/-weird.txt" )
  [ "$(cat "$HOME/-weird.txt")" = dash ]
  mkdir -p "$RH/-dd"
  printf 'relremote' >"$RH/-dd/-r.txt"
  ( cd "$RH" && "$FM" pull '-dd/-r.txt' "$HOME/r.txt" )
  [ "$(cat "$HOME/r.txt")" = relremote ]
}

# --- pick ----------------------------------------------------------------

@test "pick push: uploads the picked payload to the exact remote path and cleans up" {
  write_config
  printf 'picked bytes \xe2\x9c\x93\n' >"$FAKE_STATE/pickdata"
  run "$FM" pick push "$UP/chosen name.png"
  [ "$status" -eq 0 ]
  [[ $output == *"pushed picked file -> $UP/chosen name.png"* ]]
  cmp "$FAKE_STATE/pickdata" "$UP/chosen name.png"
  [[ $(calls) == 'termux-storage-get|'*'/fm-pick-'* ]]
  no_tmp_left "$SANDBOX/tmp"
  no_tmp_left "$UP"
}

@test "pick push: cancellation and empty answers never open a connection" {
  write_config
  FAKE_PICK=cancel run "$FM" pick push "$UP/x.png"
  [ "$status" -eq 8 ]
  [[ $output == *"picker cancelled"* ]]
  FAKE_PICK=noop run "$FM" pick push "$UP/x.png"
  [ "$status" -eq 8 ]
  [[ $output == *"returned no file"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
  [ -z "$(ls -A "$UP")" ]
  no_tmp_left "$SANDBOX/tmp"
}

@test "pick push: timeout, missing app and unreadable pick are distinct failures" {
  write_config
  FAKE_TIMEOUT=1 run "$FM" pick push "$UP/x.png"
  [ "$status" -eq 5 ]
  [[ $output == *"did not answer within 300s"* ]]
  FAKE_PICK=unreadable run "$FM" pick push "$UP/x.png"
  [ "$status" -eq 1 ]
  [[ $output == *"not readable (permission denied)"* ]]
  [ "$(count_calls '^ssh')" -eq 0 ]
  hide_fixture termux-storage-get
  run "$FM" pick push "$UP/x.png"
  [ "$status" -eq 5 ]
  [[ $output == *"Termux:API"* ]]
}

@test "pick push: collision and usage errors" {
  write_config
  printf 'OLD' >"$UP/taken.png"
  run "$FM" pick push "$UP/taken.png"
  [ "$status" -eq 7 ]
  [[ $output == *"already exists on ct and was not overwritten"* ]]
  [ "$(cat "$UP/taken.png")" = OLD ]
  no_tmp_left "$SANDBOX/tmp"
  reset_fakes
  for args in "pick" "pick pull" "pick push"; do
    # shellcheck disable=SC2086
    run "$FM" $args
    [ "$status" -eq 2 ] || { echo "accepted: $args"; return 1; }
  done
  run "$FM" pick push a b
  [ "$status" -eq 2 ]
  run "$FM" pick push ""
  [ "$status" -eq 2 ]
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

@test "shot: uploads the newest screenshot from either storage location" {
  write_config "FM_UPLOAD_DIR=$UP"
  make_shot pictures old.png '2000-01-01 00:00'
  make_shot pictures newest.png '2020-01-01 00:00'
  make_shot pictures $'caf\xc3\xa9 shot.png' '2010-01-01 00:00'
  d=$HOME/storage/pictures/Screenshots
  printf 'not an image' >"$d/zz-newest.txt"
  touch -d '2030-01-01 00:00' "$d/zz-newest.txt"
  mkdir -p "$d/subdir"
  printf 'nested newer' >"$d/subdir/deep.png"
  touch -d '2040-01-01 00:00' "$d/subdir/deep.png"
  run "$FM" shot
  [ "$status" -eq 0 ]
  [[ $output == *"uploaded $d/newest.png -> $UP/newest.png"* ]]
  cmp "$d/newest.png" "$UP/newest.png"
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
  [[ $output == *"7 name collision"* && $output == *"8 cancelled"* ]]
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
