#!/usr/bin/env bash
# test-ci-concurrency.sh -- a newer push to a pull request cancels its older
# CI run, and nothing else is ever cancelled.
#
# A superseded run's answer is about a commit nobody will merge, and until it
# is cancelled it holds its place in the queue for a hosted runner. Two kinds
# of run must survive a later one:
#
# - The run of a pull request titled "red:". It holds only its failing test
#   and its run is the red evidence, so the push that adds the fix must not
#   cancel it. Each such push is a group of its own commit: GitHub keeps one
#   pending run per group even with cancelling off, so a second push sharing
#   the group would replace a red run still waiting for a runner.
# - Every run that is not a pull request's, such as a push to main. Each is a
#   group of its own run, for the same reason.
#
# Usage: scripts/test-ci-concurrency.sh   (from anywhere; exits non-zero on failure)

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

# The lines of ci.yml's top-level concurrency block.
block="$(awk '/^concurrency:$/ { p = 1; next } /^[^ \t]/ { p = 0 } p' "$ROOT/.github/workflows/ci.yml")"

holds() { # description, text the block must contain
  if [[ "$block" == *"$2"* ]]; then ok "$1"; else fail "$1"; fi
}

if [[ -n "$block" ]]; then
  ok "ci.yml has a top-level concurrency block"
else
  fail "ci.yml has no top-level concurrency block, so a newer push never cancels an older run"
fi
# shellcheck disable=SC2016 # GitHub's expressions, not the shell's
{
  holds "only a pull request's run is cancelled, and never a red: one" \
    'cancel-in-progress: ${{ github.event_name == '\''pull_request'\'' && !startsWith(github.event.pull_request.title, '\''red:'\'') }}'
  holds "each push to a red: pull request is a group of its own commit" \
    'startsWith(github.event.pull_request.title, '\''red:'\'') && format('\''-red-{0}'\'', github.event.pull_request.head.sha) || '\'\'
  holds "a pull request is one group, and every other run is its own" \
    'group: ci-${{ github.event_name == '\''pull_request'\'' && github.ref || github.run_id }}'
}

if (( fails > 0 )); then
  printf '%s: %d check(s) failed\n' "$(basename "$0")" "$fails"
  exit 1
fi
printf '%s: all checks passed\n' "$(basename "$0")"
