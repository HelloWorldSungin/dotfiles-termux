#!/usr/bin/env bats

# Intent: "Never add an AI agent as a commit co-author" (standing direction),
# enforced on new commits only by scripts/check-no-ai-coauthor. Each test builds
# a throwaway git repository, so no real history is read or rewritten.

# The shared sandbox hides git, which this test needs; a private repo under
# the per-test temp directory is isolated enough.
REPO=$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)

setup() {
  R=$BATS_TEST_TMPDIR/repo
  git init -q "$R"
  git -C "$R" config user.name Tester
  git -C "$R" config user.email tester@example.com
  commit "chore: base"
  BASE=$(git -C "$R" rev-parse HEAD)
}

# commit MESSAGE: add an empty commit with the given full message.
commit() {
  git -C "$R" commit -q --allow-empty -m "$1"
}

run_check() {
  (cd "$R" && "$REPO/scripts/check-no-ai-coauthor" "$1")
}

@test "a planted Claude co-author trailer fails and names the commit" {
  commit "$(printf 'feat: add thing\n\nbody\n\nCo-authored-by: Claude Opus 5.5 <noreply@anthropic.com>')"
  run run_check "$BASE..HEAD"
  [ "$status" -eq 1 ]
  [[ $output == *"AI co-author trailer in"*"feat: add thing"* ]]
  [[ $output == *"1 commit(s)"* ]]
}

@test "the trailer is caught in any case and by tool name or address" {
  commit "$(printf 'a\n\nco-authored-by: GitHub Copilot <copilot@users.noreply.github.com>')"
  commit "$(printf 'b\n\nCo-Authored-By: Someone <x@y.test>\nCo-authored-by: Codex <codex@openai.com>')"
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

@test "commits outside the range are not scanned" {
  git -C "$R" commit -q --allow-empty --amend -m "$(printf 'old\n\nCo-authored-by: Claude <noreply@anthropic.com>')"
  OLD=$(git -C "$R" rev-parse HEAD)
  commit "feat: clean new work"
  run run_check "$OLD..HEAD"
  [ "$status" -eq 0 ]
  run run_check "HEAD"
  [ "$status" -eq 1 ]
}

@test "a bad range is a usage error, not a pass" {
  run run_check "nosuchref..HEAD"
  [ "$status" -eq 2 ]
}
