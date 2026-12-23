#!/usr/bin/env bats

# shellcheck disable=SC2016 # a literal dollar sign in a revision is the point of one test
REPO=$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)

cut_off_caller_git_settings() {
  # shellcheck disable=SC2046 # one word per git-local variable name
  unset $(git rev-parse --local-env-vars)
  export HOME=$BATS_TEST_TMPDIR/home
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TEMPLATE_DIR=/dev/null
  export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.com
  export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.com
}

setup() {
  cut_off_caller_git_settings
  R=$BATS_TEST_TMPDIR/repo
  git init -q "$R"
  only_test_repository
  commit "chore: base"
  BASE=$(git -C "$R" rev-parse HEAD)
}

only_test_repository() {
  [ "$(git -C "$R" rev-parse --absolute-git-dir)" = "$(cd "$R" && pwd -P)/.git" ] || {
    echo "git would commit to the caller's repository, not the test's" >&2
    return 1
  }
}

commit() {
  git -C "$R" commit -q --allow-empty -m "$1"
}

run_check() {
  (cd "$R" && "${FM_TEST_SH:-sh}" "$REPO/scripts/check-no-ai-coauthor" "$1")
}

@test "a planted Claude co-author trailer fails and names the commit" {
  commit "$(printf 'feat: add thing\n\nbody\n\nCo-authored-by: Claude Opus 5.5 <noreply@anthropic.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
  [[ $output == *"AI co-author trailer in"*"feat: add thing"* ]]
  [[ $output == *"1 commit(s)"* ]]
}

@test "a trailer is caught by the tool's name alone" {
  commit "$(printf 'a\n\nCo-authored-by: Claude <dev@example.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
}

@test "a trailer is caught by the tool's name alone in any key case" {
  commit "$(printf 'a\n\nco-authored-by: GitHub Copilot <dev@example.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
}

@test "a trailer is caught by the tool's address alone" {
  commit "$(printf 'a\n\nCo-authored-by: Pair Helper <noreply@anthropic.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
}

@test "every offending commit in the range is counted" {
  commit "$(printf 'a\n\nCo-authored-by: Codex <dev@example.com>')"
  commit "$(printf 'b\n\nSigned-off-by: Tester <tester@example.com>\nCo-authored-by: Gemini <dev@example.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
  [[ $output == *"2 commit(s)"* ]]
}

@test "human co-authors and commits without trailers pass" {
  commit "$(printf 'fix: x\n\nCo-authored-by: Ada Lovelace <ada@example.com>')"
  commit "chore: mentions Claude in the subject only"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 0 ]
}

@test "a body that quotes the trailer syntax is not a trailer" {
  commit "$(printf 'docs: explain the rule\n\nWrite lines like\nCo-authored-by: Claude <noreply@anthropic.com>\nand the check fails.\n\nSee the guide for details.')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 0 ]
}

@test "a prose divider line in the body does not hide a real trailer" {
  commit "$(printf 'feat: x\n\nIntro\n---\nmore prose\n\nCo-authored-by: Claude <dev@example.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
}

@test "people and bots that only share a word with an AI tool pass" {
  commit "$(printf 'a\n\nCo-authored-by: Devin Smith <devin@example.com>\nCo-authored-by: Cursor Jones <cj@example.com>\nCo-authored-by: dependabot[bot] <49699333+dependabot[bot]@users.noreply.github.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 0 ]
}

@test "a person who shares a tool's first name, or a lookalike address, passes" {
  commit "$(printf 'a\n\nCo-authored-by: Claude Monet <monet@example.com>\nCo-authored-by: Gemini Rivera <g@example.com>\nCo-authored-by: Sam <sam@openai.com.example.test>\nCo-authored-by: Sam <sam@notanthropic.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 0 ]
}

@test "recognized model-name forms are caught by name alone" {
  commit "$(printf 'a\n\nCo-authored-by: Gemini 2.5 Pro <g@example.com>')"
  commit "$(printf 'b\n\nCo-authored-by: Claude Fable 5.2 <x@example.com>')"
  commit "$(printf 'c\n\nCo-authored-by: aider (gpt-4o) <a@example.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
  [[ $output == *"3 commit(s)"* ]]
}

@test "a numbered Copilot bot account is caught by address alone" {
  commit "$(printf 'a\n\nCo-authored-by: Pair Helper <198982749+Copilot@users.noreply.github.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
}

@test "a recognized AI bot account is caught by its address" {
  commit "$(printf 'a\n\nCo-authored-by: Devin <158243242+devin-ai-integration[bot]@users.noreply.github.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
}

@test "commits before the range start are not scanned" {
  git -C "$R" commit -q --allow-empty -m "$(printf 'old\n\nCo-authored-by: Claude <noreply@anthropic.com>')"
  OLD=$(git -C "$R" rev-parse HEAD)
  commit "feat: clean new work"
  run run_check "$OLD..HEAD"
  [ "$status" -eq 0 ]
  run run_check "HEAD"
  [ "$status" -eq 1 ]
}

@test "an unreadable range is a scan error, not a pass" {
  run run_check "nosuchref..HEAD"
  [ "$status" -eq 2 ]
}

@test "make hands the checker a revision containing a dollar sign unchanged" {
  git -C "$R" tag 'v$1'
  mkdir -p "$R/scripts"
  cp "$REPO/Makefile" "$R/Makefile"
  cp "$REPO/scripts/check-no-ai-coauthor" "$R/scripts/"
  run bash -c 'cd "$1" && make check-trailers RANGE='"'"'v$1..HEAD'"'"'' _ "$R"
  [ "$status" -eq 0 ]
  [[ $output == *'no AI co-author trailer in v$1..HEAD'* ]]
}

@test "make never runs Make syntax inside the range" {
  mkdir -p "$R/scripts"
  cp "$REPO/Makefile" "$R/Makefile"
  cp "$REPO/scripts/check-no-ai-coauthor" "$R/scripts/"
  run bash -c 'cd "$1" && make check-trailers RANGE='"'"'$(shell touch injected)..HEAD'"'"'' _ "$R"
  [ "$status" -eq 2 ]
  [ ! -e "$R/injected" ]
}

@test "a range that looks like a git option is refused" {
  run run_check "--all"
  [ "$status" -eq 2 ]
}

@test "make passes the range to the checker as data, not shell source" {
  mkdir -p "$R/scripts"
  cp "$REPO/Makefile" "$R/Makefile"
  cp "$REPO/scripts/check-no-ai-coauthor" "$R/scripts/"
  run bash -c 'cd "$1" && make check-trailers RANGE='\''x"; touch injected; echo "'\'' ' _ "$R"
  [ "$status" -ne 0 ]
  [ ! -e "$R/injected" ]
}

@test "a caller's exported GIT_DIR, as in a git hook, never receives the test commits" {
  other=$BATS_TEST_TMPDIR/caller.git
  git init -q --bare "$other"
  export GIT_DIR=$other
  run only_test_repository
  [ "$status" -eq 1 ]
  rm -rf "$BATS_TEST_TMPDIR/repo"
  setup
  [ "$(git -C "$R" log --format=%s)" = "chore: base" ]
  [ -z "$(git --git-dir="$other" rev-list --all)" ]
}
