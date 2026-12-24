#!/usr/bin/env bats

# shellcheck disable=SC2030,SC2031 # bats runs each test in a subshell on purpose
load helpers

setup() {
  setup_sandbox
  RH=$SANDBOX/remotehome
  UP=$RH/up
  mkdir -p "$UP"
  export XDG_DATA_HOME=$HOME/.local/share
  NOTES=$XDG_DATA_HOME/fm/notes
}

speak() { printf '%s' "$1" >"$FAKE_STATE/speech"; }
note_files() { find "$NOTES" -type f 2>/dev/null | LC_ALL=C sort; }
saved_path() { printf '%s\n' "$output" | sed -n 's/^saved //p'; }

run_until_background_children_exit() {
  local seen left eof=0
  exec {left}< <(exec sh -c '"$@" 9>&1 >"$0" 2>&1; echo "$?"' "$BATS_TEST_TMPDIR/out" "$@" 3>&-)
  IFS= read -r -t 20 -d '' seen <&"$left" || eof=$?
  exec {left}<&-
  [ "$eof" -eq 1 ] || {
    if [ -z "$seen" ]; then
      echo "the command did not return within 20 seconds" >&2
    else
      echo "a background child outlived the command by 20 seconds" >&2
    fi
    return 1
  }
  status=${seen%$'\n'}
  output=$(cat "$BATS_TEST_TMPDIR/out")
}

fixed_clock() {
  printf '#!/bin/sh\necho 20260102-030405\n' >"$FIXTURES/date"
  chmod +x "$FIXTURES/date"
}

@test "dictation saves the recognized text to a private, timestamped local note" {
  speak 'buy milk; check the "deploy" ✓'
  run "$FM" note
  [ "$status" -eq 0 ]
  p=$(saved_path)
  [[ $p == "$NOTES"/note-[0-9]*-[0-9]*.txt ]]
  [ "$(cat "$p")" = 'buy milk; check the "deploy" ✓' ]
  [ "$(stat -c %a "$p")" = 600 ]
  [ "$(stat -c %a "$NOTES")" = 700 ]
  [ "$(count_calls '^termux-speech-to-text -p$')" -eq 1 ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "only the final partial result is kept (real -p output shape)" {
  speak $'hello\nhello hello\nhello hello how\nhello hello how is it going\n\n'
  run "$FM" note
  [ "$status" -eq 0 ]
  [ "$(cat "$(saved_path)")" = 'hello hello how is it going' ]
}

@test "a Termux:API error object is refused, never saved as a note" {
  speak $'{\n  "error": "RECOGNIZER_ERROR_INSUFFICIENT_PERMISSIONS"\n}'
  run "$FM" note
  [ "$status" -eq 1 ]
  [[ $output == *"returned an error instead of a transcript"*"INSUFFICIENT_PERMISSIONS"*"nothing saved"* ]]
  [ -z "$(note_files)" ]
}

@test "--stdin saves typed text without the recognizer or any config" {
  run sh -c 'printf "line one\nline two\n" | "$1" note --stdin' _ "$FM"
  [ "$status" -eq 0 ]
  [ "$(cat "$(saved_path)")" = $'line one\nline two' ]
  [ "$(count_calls '^termux-speech-to-text')" -eq 0 ]
  [ "$(count_calls '^ssh')" -eq 0 ]
}

@test "an empty or blank result saves nothing" {
  run "$FM" note
  [ "$status" -eq 1 ]
  [[ $output == *"nothing saved"* ]]
  speak $'  \n\t'
  run "$FM" note
  [ "$status" -eq 1 ]
  run sh -c 'printf "" | "$1" note --stdin' _ "$FM"
  [ "$status" -eq 1 ]
  [ -z "$(note_files)" ]
}

@test "recognizer missing, failing or timing out saves nothing and names the fix" {
  speak 'lost'
  FAKE_SPEECH_RC=1 run "$FM" note
  [ "$status" -eq 1 ]
  [[ $output == *"termux-speech-to-text failed (status 1); nothing saved"* ]]
  FAKE_TIMEOUT=1 run "$FM" note
  [ "$status" -eq 5 ]
  [[ $output == *"did not answer within 120s"* ]]
  hide_fixture termux-speech-to-text
  run "$FM" note
  [ "$status" -eq 5 ]
  [[ $output == *"Termux:API"* && $output == *"fm note --stdin"* ]]
  [ -z "$(note_files)" ]
}

@test "same-second notes get numbered names and never overwrite" {
  fixed_clock
  mkdir -p "$NOTES"
  printf 'old\n' >"$NOTES/note-20260102-030405.txt"
  printf 'old1\n' >"$NOTES/note-20260102-030405-1.txt"
  speak 'new'
  run "$FM" note
  [ "$status" -eq 0 ]
  [ "$(saved_path)" = "$NOTES/note-20260102-030405-2.txt" ]
  [ "$(cat "$NOTES/note-20260102-030405.txt")" = old ]
  [ "$(cat "$NOTES/note-20260102-030405-1.txt")" = old1 ]
  [ "$(cat "$NOTES/note-20260102-030405-2.txt")" = new ]
}

@test "a symlinked notes directory is refused" {
  mkdir -p "$XDG_DATA_HOME/fm" "$SANDBOX/elsewhere"
  ln -s "$SANDBOX/elsewhere" "$NOTES"
  speak 'x'
  run "$FM" note
  [ "$status" -eq 1 ]
  [[ $output == *"not a plain directory"* ]]
  [ -z "$(find "$SANDBOX/elsewhere" -type f)" ]
}

@test "--upload sends the saved note over the dedicated route and keeps the local copy" {
  write_config "FM_UPLOAD_DIR=$UP"
  speak 'ship it'
  run "$FM" note --upload
  [ "$status" -eq 0 ]
  p=$(saved_path)
  n=${p##*/}
  [[ $output == *"uploaded $p -> $UP/$n"* ]]
  cmp "$p" "$UP/$n"
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  grep -q -- '-F|none' "$FAKE_LOG"
  [ -z "$(find "$UP" -name '.fm-*')" ]
}

@test "--upload REMOTE_DIR overrides FM_UPLOAD_DIR; a remote collision gets a suffix" {
  write_config
  fixed_clock
  mkdir -p "$RH/argdir"
  speak 'first'
  run "$FM" note --upload
  [ "$status" -eq 2 ]
  [[ $output == *"FM_UPLOAD_DIR is unset or empty"* ]]
  [ "$(count_calls '^termux-speech-to-text')" -eq 0 ]
  printf 'theirs\n' >"$RH/argdir/note-20260102-030405.txt"
  run "$FM" note --upload "$RH/argdir"
  [ "$status" -eq 0 ]
  [[ $output == *"saved $NOTES/note-20260102-030405.txt"* ]]
  [[ $output == *"-> $RH/argdir/note-20260102-030405-1.txt"* ]]
  [ "$(cat "$RH/argdir/note-20260102-030405.txt")" = theirs ]
  [ "$(cat "$RH/argdir/note-20260102-030405-1.txt")" = first ]
  speak 'second'
  run "$FM" note --upload "$RH/argdir"
  [ "$status" -eq 0 ]
  [[ $output == *"saved $NOTES/note-20260102-030405-1.txt"* ]]
  [[ $output == *"-> $RH/argdir/note-20260102-030405-1-1.txt"* ]]
  [ "$(cat "$RH/argdir/note-20260102-030405-1.txt")" = first ]
  [ "$(cat "$RH/argdir/note-20260102-030405-1-1.txt")" = second ]
}

@test "upload route problems are refused before dictation starts" {
  speak 'never heard'
  run "$FM" note --upload "$UP"
  [ "$status" -eq 2 ]
  write_config
  rm "$HOME/.ssh/device-key"
  run "$FM" note --upload "$UP"
  [ "$status" -eq 2 ]
  write_config
  run "$FM" note --upload $'bad\ndir'
  [ "$status" -eq 2 ]
  [ "$(count_calls '^termux-speech-to-text')" -eq 0 ]
  [ -z "$(note_files)" ]
}

@test "a failed upload keeps the local note and says where it is" {
  write_config "FM_UPLOAD_DIR=$UP"
  speak 'keep me'
  FAKE_FILE_MODE=255 run_until_background_children_exit "$FM" note --upload
  [ "$status" -eq 4 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [[ $output == *"outcome unknown"*"kept at $NOTES/note-"* ]]
  reset_fakes
  FAKE_FILE_MODE=11 run_until_background_children_exit "$FM" note --upload
  [ "$status" -eq 1 ]
  [ "$(count_calls '^ssh[|]')" -eq 1 ]
  [[ $output == *"kept at $NOTES/note-"* ]]
  [ "$(note_files | wc -l)" -eq 2 ]
  [ -z "$(find "$UP" -type f)" ]
}

@test "usage mistakes are exit 2 with no effects" {
  speak 'x'
  for args in "extra" "--frobnicate" "$UP --upload" "--upload a b" "-"; do
    # shellcheck disable=SC2086 # deliberate word split
    run "$FM" note $args
    [ "$status" -eq 2 ] || { echo "$args: $status"; return 1; }
  done
  [ "$(count_calls '^termux-speech-to-text')" -eq 0 ]
  [ -z "$(note_files)" ]
}
