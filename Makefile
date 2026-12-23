# Source checks only. Nothing here touches a device, a host, or Herdr; passing
# proves the scripts behave against fakes, not that Android works (see README).
SHELL_SOURCES := bootstrap.sh bin/fm bin/fm-askpass lib/fm-common.sh lib/fm-profile.sh libexec/fm-attach libexec/fm-status libexec/fm-config libexec/fm-clip libexec/fm-port libexec/fm-push libexec/fm-pull libexec/fm-pick libexec/fm-share libexec/fm-shot libexec/fm-note libexec/fm-profile libexec/fm-shortcut libexec/fm-boot scripts/check-no-ai-coauthor

.PHONY: check lint test test-bash test-guidance check-trailers

check: lint test-guidance test test-bash

lint:
	shellcheck -s sh $(SHELL_SOURCES) tests/fixtures/bin/* tests/fixtures/libexec/* tests/fixtures/python3
	shellcheck -s bash tests/helpers.bash
	shellcheck -s bats tests/*.bats
	sh -n bootstrap.sh
	@if command -v zsh >/dev/null 2>&1; then zsh -n config/zshrc; else echo "zsh not installed: skipping zsh -n config/zshrc" >&2; exit 1; fi

# The scripts run under Termux's sh; exercise them under dash and bash.
test:
	bats tests

test-bash:
	FM_TEST_SH=bash bats tests

test-guidance:
	python3 -B -m unittest discover -s scripts/guidance -p 'test_*.py'

# Scans only the commits in RANGE (BASE..HEAD); CI passes the pull request's or
# push's new commits so old history is never judged. Not part of `check`
# because the range depends on where the commits will land.
# $(value) keeps RANGE as typed. Make exports command-line variables after
# expanding them, which would turn a $ in a revision into Make syntax (even
# $(shell ...)), so RANGE itself is not exported.
unexport RANGE
export TRAILER_RANGE = $(value RANGE)
check-trailers:
	@test -n "$$TRAILER_RANGE" || { echo "usage: make check-trailers RANGE=BASE..HEAD" >&2; exit 2; }
	scripts/check-no-ai-coauthor "$$TRAILER_RANGE"
