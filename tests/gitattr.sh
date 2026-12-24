# shellcheck shell=bash
# shellcheck disable=SC2154  # fails is the sourcing test file's counter
# Shared by the test files that need a git which reads .gitattributes from a commit (2.43 or later: attr.tree,
# GIT_ATTR_SOURCE). Source it after $ROOT and the counters (fails, ok) exist, then once the runner's or the
# guard's functions are sourced call old_git_pass. With an older git (the runner's box has 2.39) the tests that
# need the real thing are skipped by name (skip_old) and counted, and tests_end's last line says how many.
# CI and a Mac run them all. The rest of the suite goes on as if git_min_ok held: that is this file's only
# place for it. No test fakes a git version; the stop on an old git is tested by stubbing git for one call.

OLD_GIT=0; SKIPPED=0
bash -c '. "$1"; git_min_ok' _ "$ROOT/local/lib/guard.sh" || OLD_GIT=1
GIT_OLD_WHY="git $(git --version | awk '{ print $3 }') is older than 2.43"

# old_git_pass: after (re)sourcing guard.sh. Keeps the real check as real_git_min_ok, for the tests of the stop.
old_git_pass() {
  declare -F real_git_min_ok >/dev/null || eval "real_$(declare -f git_min_ok)"
  # shellcheck disable=SC2329  # called by the sourced guard
  [ "$OLD_GIT" = 0 ] || git_min_ok() { return 0; }
}

# skip_old <name>: a test that needs a git that reads attributes from a commit, not run here.
skip_old() { SKIPPED=$((SKIPPED + 1)); printf 'skip %s: %s\n' "$1" "$GIT_OLD_WHY"; }

# tests_end: the last line.
tests_end() {
  local note=""; [ "$SKIPPED" = 0 ] || note=", $SKIPPED skipped: $GIT_OLD_WHY"
  if [ "$fails" = 0 ]; then echo "all passed$note"; else echo "$fails failed$note"; exit 1; fi
}
