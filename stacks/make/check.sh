#!/usr/bin/env bash
# The one gate, for a repo with its own Makefile: it runs the repo's make targets, then the
# dependency audit for the stack. install.sh picked the targets; change MAKE_TARGETS to change them.
# The agent runs it before it finishes; the runner runs it before opening a PR, in a box with no
# keys and no docker: targets that need Docker get their services from .ticket-to-pr/compose.yml,
# and tests that need keys belong in scripts/check-live.sh, which runs only after review.
# A target that already fails on the base (old lint debt, a toolchain newer than the repo's) is
# not the change's to fix: it is reported, not judged, and the stack's own check for what that
# target covers runs instead, judging only what the change adds.
set -euo pipefail
# A hook runs with git's own variables set (GIT_DIR is absolute in a linked worktree and beats -C): off,
# so this gate judges the folder it sits in and its copy of the base is a copy. If git, without them, finds
# another git folder than the one this file sits in (a person's own GIT_DIR and work tree), the gate refuses. Not GIT_CONFIG_*.
tp_a=; [ -z "${GIT_DIR:-}" ] || tp_a="$(git rev-parse --absolute-git-dir)" || exit 1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY
unset CDPATH   # set, a cd here can go to another folder, and prints the one it went to
tp_b=; [ -z "$tp_a" ] || tp_b="$(git -C "$(dirname "$0")/.." rev-parse --absolute-git-dir)" || tp_b=
if [ -n "$tp_a" ] && ! [ "$tp_a" -ef "$tp_b" ]; then
  echo "REFUSED: GIT_DIR names $tp_a, which is not the repository of the folder judged (${tp_b:-git found none there, see its message above}). Push from a normal checkout, or run the checks by hand and push with --no-verify." >&2; exit 1
fi
# TP_CHECK_QUIET=1: the local runner sets it for the agent's session, never for the gate that judges
# the change. The whole output goes to ticket-check.log in the git folder (never committed); printed
# are the TP-NOTE lines and one pass line, or the end of the step that failed: each run's full log
# would otherwise stay in the agent's context.
if [ "${TP_CHECK_QUIET:-}" = 1 ]; then
  qlog="$(git -C "$(dirname "$0")" rev-parse --absolute-git-dir 2>/dev/null || echo "${TMPDIR:-/tmp}")/ticket-check.log"; qst=0
  TP_CHECK_QUIET="" "$0" "$@" > "$qlog" 2>&1 || qst=$?
  grep '^TP-NOTE:' "$qlog" || true
  if [ "$qst" = 0 ]; then echo "ALL CHECKS PASSED (full log: $qlog)"; exit 0; fi
  awk '/^== / { n = 0 } { l[n++] = $0 } END { for (i = (n > 60 ? n - 60 : 0); i < n; i++) print l[i] }' "$qlog"
  echo "CHECKS FAILED: exit $qst, in the step above (full log: $qlog)"; exit "$qst"
fi
cd -P "$(dirname "$0")/.."   # -P: through a symlinked path (macOS /tmp, /var) golangci-lint --new-from-rev finds no new issue
# A name git prints is read as a path here: quoted past ASCII (core.quotePath, git's default and the
# runner's), it names no file, and lint and the test checks would skip it. -c beats GIT_CONFIG_*.
git() { env git -c core.quotePath=false "$@"; }   # env, not command: bash 3.2 exits on a failed `command` its caller tests

MAKE_TARGETS="@TARGETS@"
STACK="@STACK@"   # go, python, node, or empty: which dependency audit runs after the targets

# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, every target is judged as it is.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify refs/remotes/origin/HEAD >/dev/null && echo refs/remotes/origin/HEAD || echo refs/remotes/origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
note() { echo "TP-NOTE: $*"; }   # a check skipped or downgraded: the runner copies these lines into the PR's top warning
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
touched() { { [ -z "$base" ] || git diff --name-only "$base" --; git ls-files --others --exclude-standard; } | sort -u; }  # deletions too
is_base() { [ "$(git rev-parse HEAD)" = "$base" ] && [ -z "$(git status --porcelain)" ]; }
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
# new_issues <base issues> <issues now>: the lines now that the base did not have, matched without
# line numbers ("path:12:3: " and "line 12"), so moved code is not new and a second copy is.
new_issues() {
  awk 'function key(s) { sub(/:[0-9]+(:[0-9]+)?: /, ": ", s); gsub(/line [0-9]+/, "line N", s); return s }
       FILENAME == ARGV[1] { n[key($0)]++; next } { if (n[key($0)]-- > 0) next; print }' "$1" "$2"
}
# mirror_into <base copy> [dir...]: what this checkout holds besides the change goes into the base
# copy too, so the two differ only by the change: the files only .git/info/exclude hides (the kit's
# gate and the runner's scratch, which the base commit lacks), that exclude list, and each <dir> the
# gate installs here (node_modules, .venv), linked in and ignored there if it is ignored here.
mirror_into() {
  local b="$1" top ex f d; shift
  top="$(git rev-parse --show-toplevel)"; ex="$(git rev-parse --git-path info/exclude)"
  case "$ex" in /*) ;; *) ex="$PWD/$ex" ;; esac
  if [ -s "$ex" ]; then
    [ ! -d "$b/.git" ] || cat "$ex" >> "$b/.git/info/exclude"
    comm -23 <(git -C "$top" ls-files -o -i --exclude-from="$ex" | sort) <(git -C "$top" ls-files -o -i --exclude-per-directory=.gitignore | sort) \
      | { grep -vE '^(node_modules|\.venv)/' || true; } | while IFS= read -r f; do mkdir -p "$b/$(dirname "$f")"; cp -p "$top/$f" "$b/$f"; done
  fi
  for d in "$@"; do
    [ -d "$d" ] && [ ! -e "$b/$d" ] || continue
    ln -s "$PWD/$d" "$b/$d"
    # git sees none of it here (.gitignore, or uv's .venv/.gitignore); a link, it would see there
    [ -n "$(git ls-files -o --exclude-standard -- "$d" | head -1)" ] || [ ! -d "$b/.git" ] || echo "$d" >> "$b/.git/info/exclude"
  done
}
# base_tree: the base commit checked out in $tmp/base (node_modules and .venv linked in), made
# once: a git checkout (a --shared clone reads this repo's objects and writes nothing to it), so a
# target that runs git (git diff --exit-code, git ls-files) sees the base as it sees the change.
# Where git cannot clone (a shallow checkout), a plain copy through a scratch index.
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  rm -rf "$tmp/b"
  if ! { git clone -q --shared --no-checkout "$(git rev-parse --show-toplevel)" "$tmp/b" \
         && git -C "$tmp/b" checkout -q --detach "$base"; } >/dev/null 2>&1; then
    rm -rf "$tmp/b"
    GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" || return 1
  fi
  mirror_into "$tmp/b" node_modules .venv
  mv "$tmp/b" "$tmp/base"
}
# red_on_base <output file> <command...>: the command fails on the base too, so its failure is
# old, not this change's; its output on the base goes to <output file>. A clean checkout of the
# base (read before the targets ran) is the base: no second run, the output is this run's ($tmp/now).
red_on_base() {
  local out="$1"; shift
  [ -n "$base" ] || return 1
  if [ "$the_base" = 1 ]; then cp "$tmp/now" "$out"; return 0; fi
  base_tree || return 1
  ! (cd "$tmp/base" && "$@") > "$out" 2>&1
}
# fail_names: the names of the failing tests in a test run's output (TAP, node --test, Jest,
# Vitest, go test, pytest, cargo), without durations or TAP numbers.
fail_names() {
  awk '{ gsub(/\033\[[0-9;]*[A-Za-z]/, ""); sub(/^[ \t]+/, ""); n = "" }
       /^not ok [0-9]+/ && !/# *(TODO|SKIP|todo|skip)/ { n = $0; sub(/^not ok [0-9]+ *-? */, "", n) }
       /^(✖|✕|×|●) / && !/failing tests:$/ { n = substr($0, index($0, " ") + 1) }
       /^--- FAIL: / { n = $3 }
       /^(FAILED|ERROR|FAIL)[ \t]+[^ \t]/ { n = $0; sub(/^[A-Z]+[ \t]+/, "", n); sub(/ - .*/, "", n) }
       /^test .* \.\.\. FAILED$/ { n = $2 }
       n != "" { sub(/[ \t]*\([0-9.]+ ?m?s\)$/, "", n); sub(/[ \t]+[0-9.]+m?s$/, "", n); print n }'
}
# fail_count: the failure count a test run's summary gives (the last one), or nothing.
fail_count() {
  awk '{ gsub(/\033\[[0-9;]*[A-Za-z]/, "") }
       /^[ \t]*(ℹ|#) fail [0-9]+/ { c = $3 }
       match($0, /[0-9]+ (failed|failing)/) { c = substr($0, RSTART, RLENGTH); sub(/ .*/, "", c) }
       END { if (c != "") print c }'
}
# tests_compared <target> [names]: the target was red on the base and no stand-in runs its tests: judge
# the failing tests instead (sets $how to what was judged). New failing names, or a higher failure count, fail the gate; output
# that names neither fails it too, since the gate cannot tell. With "names" (a stand-in runs the tests too),
# only new failing names fail it: the stand-in may not run what the target runs (its flags, its packages).
tests_compared() {
  local t="$1" only="${2:-}" now was new cn cw
  now="$(fail_names < "$tmp/now")"; was="$(fail_names < "$tmp/was")"
  cn="$(fail_count < "$tmp/now")"; cw="$(fail_count < "$tmp/was")"
  if [ -n "$now" ]; then
    new="$(new_issues <(printf '%s\n' "$was") <(printf '%s\n' "$now"))"
    if [ -n "$new" ]; then echo "make $t: tests that fail with this change and pass on the base:"; awk '!s[$0]++' <<< "$new"; return 1; fi
    [ -z "$only" ] || { how="its failing tests were compared with the base's (no new failing test), and the stack's own check stands in below"; return 0; }
  elif [ -n "$only" ]; then return 0
  elif [ -z "$cn" ] || [ -z "$cw" ]; then
    echo "make $t is red on the base too, and its output names no failing test and gives no failure count: the gate"
    echo "cannot tell whether this change adds failures. Make the target pass on the default branch, or set MAKE_TARGETS."
    return 1
  fi
  if [ -n "$cn" ] && [ -n "$cw" ] && [ "$cn" -gt "$cw" ]; then echo "make $t: $cn failing tests with this change, $cw on the base"; return 1; fi
  if [ -n "$now" ]; then how="its failing tests were compared with the base's: no new failing test"
  else how="it names no failing test, so only its failure count was compared: $cn, the base's $cw"; fi
}
# Go: the modules the stand-ins judge, as in the kit's go gate: the root module, each one the
# change touches (a nested go.mod is a module of its own that `./...` from the root skips), and
# each one that builds against one of those from this checkout (with_users).
mod_of() {  # mod_of <path>: the directory of the module that holds <path>, or nothing
  local d; d="$(dirname "$1")"
  while :; do
    case "/$d/" in */vendor/*|*/testdata/*) ;; *) [ ! -f "$d/go.mod" ] || { echo "$d"; return; } ;; esac
    [ "$d" != . ] || return 0; d="$(dirname "$d")"
  done
}
go_modules() {  # with nothing changed, or no base, every module
  local f ts
  [ -n "$base" ] && [ "$untouched" != 1 ] || { git ls-files -co --exclude-standard -- go.mod '*/go.mod' | while IFS= read -r f; do mod_of "$f"; done | sort -u; return; }
  ts="$(printf '%s\n' "$touched_files")"
  { [ ! -f go.mod ] || echo .
    printf '%s\n' "$ts" | while IFS= read -r f; do [ -z "$f" ] || mod_of "$f"; done
    # a module's users can break only through its Go code or go.mod, not its README
    printf '%s\n' "$ts" | { grep -E '(\.go|/go\.(mod|sum)|^go\.(mod|sum))$' || true; } | while IFS= read -r f; do mod_of "$f"; done | sort -u | with_users; } | sort -u
}
# rel_dir <dir> <path>: <path>, relative to <dir>, as a directory of this repo ("." for the root), or nothing.
rel_dir() {
  local top d; top="$(pwd -P)"; d="$(cd "$1" 2>/dev/null && cd "$2" 2>/dev/null && pwd -P)" || return 0
  case "$d" in "$top") echo . ;; "$top"/*) echo "${d#"$top"/}" ;; esac
}
# local_paths <file> <directive>: the paths of a go.mod's `replace ... => ./path` (directive replace)
# or a go.work's `use ./path` (directive use), single or in a ( ) block.
local_paths() {
  awk -v d="$2" '{ sub(/\/\/.*/, "") }
       $1 == d && $2 == "(" { b = 1; next } b && $1 == ")" { b = 0; next }
       (b || $1 == d) { s = $0; if (d == "replace") { if (s !~ /=>/) next; sub(/.*=>[ \t]*/, "", s) } else if (!b) sub(/^[ \t]*use[ \t]+/, "", s)
                        sub(/^[ \t]+/, "", s); sub(/[ \t].*/, "", s); gsub(/"/, "", s); if (s ~ /^\.\.?(\/|$)/) print s }' "$1"
}
# with_users: the module directories on stdin, and every other module of the repo that builds
# against one of them from this checkout: its go.mod replaces it with a local path, or a go.work
# uses both. Breaking an API in the root breaks such a module too (zap's exp/: replace => ../).
with_users() {
  local set=" " m g p ms all works grew=1
  while IFS= read -r m; do [ -z "$m" ] || set="$set$m "; done
  all="$(git ls-files -co --exclude-standard -- go.mod '*/go.mod' | while IFS= read -r g; do mod_of "$g"; done | sort -u)"
  works="$(git ls-files -co --exclude-standard -- go.work '*/go.work')"
  while [ "$grew" = 1 ]; do
    grew=0
    for m in $all; do
      case "$set" in *" $m "*) continue ;; esac
      for p in $(local_paths "$m/go.mod" replace); do
        case "$set" in *" $(rel_dir "$m" "$p") "*) set="$set$m "; grew=1; break ;; esac
      done
    done
    for g in $works; do
      ms=""; for p in $(local_paths "$g" use); do ms="$ms $(rel_dir "$(dirname "$g")" "$p")"; done
      for p in $ms; do case "$set" in *" $p "*) ;; *) continue ;; esac
        for m in $ms; do case "$set" in *" $m "*) ;; *) [ ! -f "$m/go.mod" ] || { set="$set$m "; grew=1; } ;; esac; done; break
      done
    done
  done
  for m in $set; do echo "$m"; done | sort -u
}
# gotest_text: `go test -json` on stdin, shown as plain `go test` shows it: each package's own lines
# (ok, FAIL, coverage, build errors, a TestMain's output) and the output of each test that failed.
gotest_text() {
  awk 'BEGIN { U["003c"] = "<"; U["003e"] = ">"; U["0026"] = "&"; U["001b"] = "\033" }
       function str(k,   i, s, o, c) {   # the JSON string field k of this line, unescaped
         i = index($0, "\"" k "\":\""); if (!i) return ""; s = substr($0, i + length(k) + 4); o = ""
         while (match(s, /["\\]/)) {
           o = o substr(s, 1, RSTART - 1); c = substr(s, RSTART, 2); s = substr(s, RSTART + 2)
           if (c ~ /^"/) return o
           c = substr(c, 2)
           if (c == "n") o = o "\n"; else if (c == "t") o = o "\t"; else if (c == "r") o = o ""
           else if (c == "u") { o = o ((substr(s, 1, 4) in U) ? U[substr(s, 1, 4)] : "?"); s = substr(s, 5) }
           else o = o c
         }
         return o s }
       { a = str("Action"); t = str("Test"); o = str("Output"); k = str("Package") " " t
         if (t == "") { if (o != "" && o != "PASS\n" && o !~ /^coverage: .*of statements/) { printf "%s", o; fflush() }; next }
         if (o != "" && o !~ /^=== (RUN|PAUSE|CONT|NAME)/) out[k] = out[k] o
         # A panic, fatal error or race in another goroutine is printed under whichever test was
         # running, which may still pass while the package fails: show it as it comes.
         if (o ~ /^(panic: |fatal error: |WARNING: DATA RACE)/) loud[k] = 1
         if (k in loud) { printf "%s", out[k]; fflush(); out[k] = "" }
         if (a == "fail") { printf "%s", out[k]; fflush() }
         if (a == "pass" || a == "fail" || a == "skip") { delete out[k]; delete loud[k] } }'
}
# name_failed <heading>: names on stdin, one per line: the heading and the first 10 (each once), then how
# many more; nothing when there are none. Printed last, because whoever fixes a failure sees the log's end,
# and a long run prints its failures far above it. The stacks with this function hold the same one.
name_failed() {
  awk -v h="$1" '{ gsub(/[[:cntrl:]]/, "") } NF && !s[$0]++ { if (++n <= 10) l[n] = "  " substr($0, 1, 200) }
       END { if (n) print h; for (i = 1; i <= n && i <= 10; i++) print l[i]; if (n > 10) print "  and " n - 10 " more" }'
}
# go_test <module> <json file> <go test args...>: go test -json in <module>, shown as plain go test
# output; fails when go test fails, and when any test or package failed though it exited 0 (a
# TestMain that calls os.Exit(0) after m.Run prints "--- FAIL" and then "ok pkg").
# A failure that may be a flaky test (not a build failure, a race the detector reported, a go test
# timeout, or a TestMain hiding failures) is rerun, GO_TEST_RERUNS times at most; a pass on rerun
# passes the gate only as flaky_ok allows. Passing packages come from go's test cache. A run whose
# only failures are tests the base's .ticket-to-pr/flaky-tests sets aside is rerun once without
# them instead (quarantine_skips), and that rerun must pass.
GO_TEST_RERUNS="${GO_TEST_RERUNS:-2}"
go_test() {
  local m="$1" out="$2" st f n=0 all="" sk; shift 2
  GO_TEST_RACE=""; case " $* " in *" -race "*) GO_TEST_RACE=-race ;; esac   # built_tests builds as this run did
  while :; do
    set +e; (cd "$m" && go test -json "$@") | tee "$out" | gotest_text; st="${PIPESTATUS[0]}"; set -e
    f="$(failed_tests < "$out")"
    if [ "$st" = 0 ] && [ -z "$f" ]; then
      [ "$n" = 0 ] || flaky_ok "$m" "$n" "$all" || return 1
      return 0
    fi
    if [ "$st" = 0 ]; then
      echo "go test exited 0 in module $m, yet these tests or packages failed (a TestMain that exits 0 after m.Run hides failures):"
      printf '%s\n' "$f" | head -20 | sed 's/^/  /'; return 1
    fi
    if sk="$(quarantine_skips "$out")" && [ -n "$sk" ]; then
      quarantine_rerun "$m" "$out" "$sk" "$@" || return 1
      # an earlier run's other failures passed in this one: a pass on rerun, as flaky_ok allows
      all="$(printf '%s\n' "$all" | grep . | grep -vxF "$QUARANTINED" || true)"
      [ -z "$all" ] || flaky_ok "$m" "$n" "$all" || return 1
      return 0
    fi
    all="$(printf '%s\n%s\n' "$all" "$f" | grep . | sort -u || true)"
    if [ "$n" -ge "$GO_TEST_RERUNS" ] || [ -z "$f" ] || grep -qE '\[(build|setup) failed\]|WARNING: DATA RACE|panic: test timed out' "$out"; then
      echo "go test failed in module $m"
      awk 'NF > 1' <<< "$f" | name_failed "failed in the last run (package and test):"; return "$st"   # a package alone: a build failure, or none was named
    fi
    n=$((n + 1)); echo "go test failed in module $m; rerun $n of $GO_TEST_RERUNS, to tell a flaky test from a real failure"
  done
}
# failed_tests: `go test -json` on stdin: "<package> <Test>" for each top-level test that failed, or
# that was still running when its package failed with none failed (a panic in another goroutine, an
# os.Exit); "<package>" alone for a failed package that names no test.
failed_tests() {
  awk 'function f(k) { return match($0, "\"" k "\":\"[^\"]*\"") ? substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5) : "" }
       { a = f("Action"); p = f("Package"); r = f("Test"); t = r; sub(/\/.*/, "", t) }
       t != "" && a == "fail" { bad[p " " t] = 1 }
       t != "" && t == r && a == "run" { live[p " " t] = 1 }
       t != "" && t == r && (a == "pass" || a == "fail" || a == "skip") { delete live[p " " t] }
       t == "" && a == "fail" { pf[p] = 1 }
       END { for (k in bad) { print k; split(k, x, " "); n[x[1]] = 1 }
             for (k in live) { split(k, x, " "); if ((x[1] in pf) && !(x[1] in n)) { print k; l[x[1]] = 1 } }
             for (p in pf) if (!(p in n) && !(p in l)) print p }' | sort -u
}
# flaky_ok <module> <reruns> <failed tests>: tests that failed and then passed on a rerun pass the
# gate, with a TP-NOTE, only when none is in a test file the change added or edited (a snapshot test
# that writes its file on its first run passes its second) and each fails on the base too, in one
# of 3 runs (a change that is wrong only now and then passes a rerun). A failed package that names
# no test must fail on the base in one of 3 runs of its tests.
flaky_ok() {
  local m="$1" n="$2" fs="$3" why="" f t p ts names
  names="$(printf '%s\n' "$fs" | head -5 | paste -sd, - | sed 's/,/, /g')"
  if [ -n "$base" ] && is_base; then
    note "FLAKY, PASSED ON RERUN $n: go test in module $m failed first ($names), then passed, on the base itself."; return 0
  fi
  while IFS= read -r f; do   # (a) the test files the change added or edited
    [ -f "$f" ] && [ -z "$why" ] || continue
    for t in $(printf '%s\n' "$fs" | awk 'NF > 1 { print $2 }'); do
      ! grep -q "^func $t(" "$f" || { why="$t is in $f, a test file this change added or edited"; break; }
    done
  done <<< "$(touched | grep '_test\.go$' || true)"
  if [ -z "$why" ] && { [ -z "$base" ] || ! base_tree || [ ! -f "$tmp/base/$m/go.mod" ]; }; then why="there is no base to run them on"; fi
  if [ -z "$why" ]; then   # (b) the same tests on the base
    for p in $(printf '%s\n' "$fs" | cut -d' ' -f1 | sort -u); do
      ts="$(printf '%s\n' "$fs" | awk -v p="$p" '$1 == p && NF > 1 { print $2 }' | paste -sd'|' -)"
      (cd "$tmp/base/$m" && go test -json -count=3 ${GO_TEST_RACE:+"$GO_TEST_RACE"} ${ts:+-run "^($ts)\$"} "$p") 2>&1 | failed_tests > "$tmp/flaky-base" || true
      if [ -z "$ts" ]; then grep -qxF "$p" < <(cut -d' ' -f1 "$tmp/flaky-base") || why="package $p passed 3 runs of 3 on the base"
      else for t in $(tr '|' ' ' <<< "$ts"); do grep -qxF "$p $t" "$tmp/flaky-base" || { why="$t passed 3 runs of 3 on the base"; break; }; done; fi
      [ -z "$why" ] || break
    done
  fi
  if [ -z "$why" ]; then
    note "FLAKY, PASSED ON RERUN $n: go test in module $m failed first ($names), then passed; these fail on the base too, now and then. Check that the change did not make it worse."
    return 0
  fi
  echo "go test in module $m: $names failed, then passed on rerun $n. Not taken as a flaky test: $why."
  echo "  A test that fails once and then passes may depend on state the first run left (a file it writes), or the code may be wrong only some of the time."
  return 1
}
# quarantine_list: the base's .ticket-to-pr/flaky-tests, as "<import path> <Test>" (or "* <Test>" for
# any package) lines, a Test, Example, Fuzz or Benchmark name: tests a person found flaky while
# onboarding the repo and set aside. The change's own copy is never read (the guard protects
# .ticket-to-pr/ too). Needs a base.
quarantine_list() {
  at_base .ticket-to-pr/flaky-tests | awk '{ sub(/#.*/, "") }
    NF == 1 && $1 ~ /^(Test|Example|Fuzz|Benchmark)([A-Z0-9_][A-Za-z0-9_]*)?$/ { print "* " $1 }
    NF == 2 && $2 ~ /^(Test|Example|Fuzz|Benchmark)([A-Z0-9_][A-Za-z0-9_]*)?$/ { print $1 " " $2 }' || true
}
# quarantine_skips <go test -json output>: when every failure of that run (failed_tests) is a test the
# base's list names, in no test file the change added or edited, "<package> <Test>[|<Test>...]" per
# failed package, the listed tests to skip in its rerun; status 1 otherwise. A package that crashed
# with no test failed (its running tests named) counts only when the crash's text names a listed
# running test and no other test of the package: the other running tests are rerun, not excused.
quarantine_skips() {
  local q f
  [ -n "$base" ] || return 1
  ! grep -qE '\[(build|setup) failed\]|WARNING: DATA RACE' "$1" || return 1   # never a flaky test's to excuse
  q="$(quarantine_list)"; [ -n "$q" ] || return 1
  awk 'function f(k) { return match($0, "\"" k "\":\"[^\"]*\"") ? substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5) : "" }
       function named(s, w,   i, c) {   # the test name w stands as a word in s
         s = " " s; while ((i = index(s, w)) > 0) { c = substr(s, i - 1, 1) substr(s, i + length(w), 1)
           if (c !~ /[A-Za-z0-9_]/) return 1; s = substr(s, i + length(w)) } return 0 }
       FILENAME == ARGV[1] { if ($1 == "*") anyq[$2] = 1; else pq[$1 " " $2] = 1; next }
       FILENAME == ARGV[2] { mine[$1] = 1; next }
       FILENAME == ARGV[3] { if (NF < 2) bad = 1; else fl[$1] = fl[$1] " " $2; next }
       { a = f("Action"); p = f("Package"); r = f("Test"); t = r; sub(/\/.*/, "", t)
         if (t != "" && a == "fail") xf[p] = 1
         if (t != "" && t == r && a == "run") ran[p] = ran[p] " " t
         i = index($0, "\"Output\":\""); if (!i) next; o = substr($0, i + 10)
         if (o ~ /^(panic: |fatal error: )/) crash[p] = 1
         if (p in crash) { gsub(/\\[nrt]|\\u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]/, " ", o); txt[p] = txt[p] " " o } }
       END { if (bad) exit 1
         for (p in fl) { n = split(fl[p], ts, " "); sk = ""; delete q
           for (i = 1; i <= n; i++) { t = ts[i]
             if ((t in anyq) || ((p " " t) in pq)) { if (t in mine) exit 1; q[t] = 1; sk = sk (sk == "" ? "" : "|") t }
             else if (p in xf) exit 1 }
           if (sk == "") exit 1
           if (!(p in xf)) { hit = 0; n = split(ran[p], rs, " ")
             for (i = 1; i <= n; i++) if (named(txt[p], rs[i])) { if (!(rs[i] in q)) exit 1; hit = 1 }
             if (!hit) exit 1 }
           print p " " sk } }' <(printf '%s\n' "$q") <(touched | grep '_test\.go$' | while IFS= read -r f; do [ ! -f "$f" ] || sed -nE 's/^func ((Test|Example|Fuzz|Benchmark)[A-Za-z0-9_]*)\(.*/\1/p' "$f"; done) <(failed_tests < "$1") "$1"
}
# quarantine_rerun <module> <json file> <skips> <go test args...>: each package quarantine_skips named
# run once more without its listed tests (-skip, Go 1.20+), which must pass; its -json output, and
# its coverage, replace the failed run's for that package.
QUARANTINED=""   # "<import path> <Test>" per line: tests set aside, which later checks do not owe
quarantine_rerun() {
  local m="$1" out="$2" sk="$3" flags=() a v="" cov="" p ts st names
  shift 3
  for a in "$@"; do   # the run's flags, without its package patterns
    if [ -n "$v" ]; then flags+=("$a"); v=""; continue; fi
    case "$a" in
      -coverprofile=*) cov="${a#-coverprofile=}"; case "$cov" in /*) ;; *) cov="$m/$cov" ;; esac; flags+=("-coverprofile=$tmp/quarantine.cov") ;;
      -run|-skip|-timeout|-count|-tags|-cpu|-parallel|-p|-covermode|-coverpkg) flags+=("$a"); v=1 ;;
      -*) flags+=("$a") ;;
    esac
  done
  names="$(awk '{ n = split($2, t, "|"); for (i = 1; i <= n; i++) print $1 " " t[i] }' <<< "$sk")"
  echo "go test failed in module $m only in tests listed in .ticket-to-pr/flaky-tests: rerun without them"
  while read -r p ts; do
    set +e; (cd "$m" && go test -json ${flags[@]+"${flags[@]}"} -skip "^($ts)\$" "$p") | tee "$tmp/quarantine.json" | gotest_text; st="${PIPESTATUS[0]}"; set -e
    if [ "$st" != 0 ] || [ -n "$(failed_tests < "$tmp/quarantine.json")" ]; then
      echo "go test failed in module $m, in $p, with the tests listed in .ticket-to-pr/flaky-tests skipped: a failure they do not excuse"
      failed_tests < "$tmp/quarantine.json" | awk 'NF > 1' | name_failed "failed in the last run (package and test):"; return 1
    fi
    { grep -vF "\"Package\":\"$p\"," "$out" || true; cat "$tmp/quarantine.json"; } > "$tmp/quarantine.all"; mv "$tmp/quarantine.all" "$out"
    if [ -n "$cov" ] && [ -f "$tmp/quarantine.cov" ]; then
      # the failed run's blocks for $p (its own files, not a subpackage's) give way to the rerun's
      if [ -s "$cov" ]; then { awk -v p="$p/" 'NR == 1 || index($0, p) != 1 || substr($0, length(p) + 1) !~ /^[^\/:]+:/' "$cov"; tail -n +2 "$tmp/quarantine.cov"; } > "$tmp/quarantine.cv"; mv "$tmp/quarantine.cv" "$cov"
      else cp "$tmp/quarantine.cov" "$cov"; fi
    fi
  done <<< "$sk"
  QUARANTINED="$(printf '%s\n%s\n' "$QUARANTINED" "$names" | grep . | sort -u)"
  note "QUARANTINED: $(printf '%s\n' "$names" | head -5 | paste -sd, - | sed 's/,/, /g') failed in module $m and are listed in .ticket-to-pr/flaky-tests; the rest of the package passed without them."
}
# skips_new <module> <go test -json output>: the tests and subtests skipped here (t.Skip, or a helper's
# tb.Skip) that pass on the base: a skip the change added checks nothing, and go test says ok. A
# skipped subtest's whole top-level test reruns on the base: go rewrites subtest names (spaces to _)
# and they may hold regexp characters or a "/", so a -run pattern built from one could miss it.
skips_new() {
  local m="$1" sk p t ts bad=""
  sk="$(awk 'function f(k) { return match($0, "\"" k "\":\"[^\"]*\"") ? substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5) : "" }
             f("Action") == "skip" && f("Test") != "" { print f("Package") " " f("Test") }' "$2" | sort -u)"
  [ -n "$sk" ] && [ -n "$base" ] && ! is_base && base_tree && [ -f "$tmp/base/$m/go.mod" ] || return 0
  for p in $(printf '%s\n' "$sk" | cut -d' ' -f1 | sort -u); do
    ts="$(printf '%s\n' "$sk" | awk -v p="$p" '$1 == p { sub(/\/.*/, "", $2); print $2 }' | sort -u | paste -sd'|' -)"
    (cd "$tmp/base/$m" && go test -json -count=1 ${GO_TEST_RACE:+"$GO_TEST_RACE"} -run "^($ts)\$" "$p") > "$tmp/skip-base.json" 2>/dev/null || true
    for t in $(printf '%s\n' "$sk" | awk -v p="$p" '$1 == p { print $2 }'); do
      ! grep -qF "\"Package\":\"$p\",\"Test\":\"$t\"," < <(grep -F '"Action":"pass"' "$tmp/skip-base.json") || bad="$bad  $p $t
"
    done
  done
  [ -n "$bad" ] || return 0
  echo "tests or subtests that pass on the base are skipped with this change (a t.Skip, or a helper that calls tb.Skip):"; printf '%s' "$bad"
  echo "  a skipped test checks nothing: remove the skip and fix the code or the test."; return 1
}
# new_skipped <module> <go test -json output>: a test the change adds (one its package's test files do
# not define on the base) skipped here, or with a subtest skipped, or in a test file this build leaves
# out (a //go:build tag the gate never sets), in a package where a test the base defines is gone
# (removed or renamed), fails: a renamed test behind a skip or a build tag checks nothing in place of
# the one it replaced. With no test gone there, a TP-NOTE. The packages: those with a skipped test, and
# those whose test files the change touched.
new_skipped() {
  local m="$1" sk ps tp=() p t d bd top now was gone nb bad="" seen=""
  sk="$(awk 'function f(k) { return match($0, "\"" k "\":\"[^\"]*\"") ? substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5) : "" }
             f("Action") == "skip" && f("Test") != "" { t = f("Test"); sub(/\/.*/, "", t); print f("Package") " " t }' "$2" | sort -u)"
  [ -n "$base" ] && ! is_base && base_tree || return 0
  while IFS= read -r p; do [ -z "$p" ] || tp+=("$p"); done <<< "$(test_pkgs_of "$m")"
  ps="$(printf '%s\n' "$sk" | cut -d' ' -f1)"
  [ "${#tp[@]}" = 0 ] || ps="$ps
$(cd "$m" && go list -e -f '{{.ImportPath}}' "${tp[@]}" 2>/dev/null)"
  top="$(cd "$m" && pwd -P)"
  for p in $(printf '%s\n' "$ps" | grep . | sort -u); do
    d="$(cd "$m" && go list -e -f '{{.Dir}}' "$p" 2>/dev/null)" || continue
    case "$d" in "$top") bd="$tmp/base/$m" ;; "$top"/*) bd="$tmp/base/$m/${d#"$top"/}" ;; *) continue ;; esac
    now="$(test_names "$d"/*_test.go)"; was=""; [ ! -d "$bd" ] || was="$(test_names "$bd"/*_test.go)"
    gone="$(comm -23 <(printf '%s\n' "$was") <(printf '%s\n' "$now") | grep . | paste -sd' ' - || true)"
    # tests the change adds that this build does not compile: they cannot run
    nb="$(comm -23 <(printf '%s\n' "$now") <(built_tests "$m" "$p") | comm -23 - <(printf '%s\n' "$was") | grep . || true)"
    for t in $(printf '%s\n' "$sk" | awk -v p="$p" '$1 == p { print $2 }') $nb; do
      ! grep -qxF "$t" <<<"$was" || continue   # the base has it: skips_new judges it
      case " $nb " in *" $t "*) t="$t (not built: a build tag leaves its file out)" ;; *) t="$t (skipped)" ;; esac
      if [ -n "$gone" ]; then bad="$bad  $p $t, in place of: $gone
"; else seen="$seen $p ${t% (skipped)}"; fi
    done
  done
  [ -z "$seen" ] || note "new test(s) skipped in the gate's run (no test the base defines is gone from their package, so not judged):$seen"
  [ -n "$bad" ] || return 0
  echo "tests this change adds were skipped or not built, and tests the base defines are gone from the same package:"; printf '%s' "$bad" | cut -c1-300
  echo "  a new test stands in for a removed one only if it runs: remove the skip or the build tag (an env var or a tag the gate never sets is one) and fix the code."; return 1
}
# race_left_out <module> <go test -json output of a -race run>: the tests a -race build leaves out
# (test files tagged //go:build !race) run once without -race: they must pass, skip nothing the base
# runs, and count as ran (their output joins the -race run's).
race_left_out() {
  local m="$1" json="$2" st=0 ip f ts ps=() fs=()
  local fl='{{range .TestGoFiles}}{{$.ImportPath}} {{$.Dir}}/{{.}}{{"\n"}}{{end}}{{range .XTestGoFiles}}{{$.ImportPath}} {{$.Dir}}/{{.}}{{"\n"}}{{end}}'
  while IFS=' ' read -r ip f; do
    [ -n "$f" ] || continue; fs+=("$f"); case " ${ps[*]-} " in *" $ip "*) ;; *) ps+=("$ip") ;; esac
  done <<< "$(comm -23 <(cd "$m" && go list -e -f "$fl" ./... 2>/dev/null | sort) <(cd "$m" && go list -e -race -f "$fl" ./... 2>/dev/null | sort))"
  ts="$(test_names ${fs[@]+"${fs[@]}"} | paste -sd'|' -)"
  [ -n "$ts" ] || return 0
  echo "-- tests that a -race build leaves out (//go:build !race), run without -race: $(tr '|' ' ' <<< "$ts" | cut -c1-200)"
  go_test "$m" "$tmp/norace.json" -run "^($ts)\$" "${ps[@]}" || st=$?
  [ "$st" != 0 ] || skips_new "$m" "$tmp/norace.json" || st=1
  GO_TEST_RACE=-race; cat "$tmp/norace.json" >> "$json"
  return "$st"
}
# ran_tests <import path>: the top-level tests `go test -json` on stdin started in that package.
ran_tests() { grep -F '"Action":"run"' | grep -F "\"Package\":\"$1\"," | sed -n 's/.*"Test":"\([^"/]*\)".*/\1/p' | sort -u; }
# test_names <file>...: the Test functions the files define (func TestXxx(t *testing.T)).
test_names() {
  [ $# = 0 ] || grep -hoE '^func Test[A-Za-z0-9_]*\([A-Za-z0-9_]+ \*testing\.T\)' "$@" 2>/dev/null \
    | sed 's/^func //; s/(.*//' | grep -v '^Test[a-z]' | sort -u || true
}
# built_tests <module dir> <./pkg>: the Test functions of the package's test files that this build
# compiles; after a -race run, also those a -race build leaves out, which race_left_out ran.
GO_TEST_RACE=""
built_tests() {
  local fs=() f r
  for r in "" ${GO_TEST_RACE:+"$GO_TEST_RACE"}; do
    while IFS= read -r f; do [ -z "$f" ] || fs+=("$f"); done <<< "$(cd "$1" && go list -e ${r:+"$r"} \
      -f '{{range .TestGoFiles}}{{$.Dir}}/{{.}}{{"\n"}}{{end}}{{range .XTestGoFiles}}{{$.Dir}}/{{.}}{{"\n"}}{{end}}' "$2" 2>/dev/null)"
  done
  test_names ${fs[@]+"${fs[@]}"}
}
# standin_json <module>: where the stand-in go test keeps its -json output for <module>.
standin_json() { echo "$tmp/standin-$(printf '%s' "$1" | tr '/.' '__').json"; }
# go_pkgs_of <module> <regex>: the packages of <module> (./dir patterns) with files matching <regex>
# that the change added, edited or deleted, that still exist. test_pkgs_of: those with test files.
test_pkgs_of() { go_pkgs_of "$1" '_test\.go$'; }
go_pkgs_of() {
  local f
  printf '%s\n' "$touched_files" | { grep "$2" || true; } | while IFS= read -r f; do
    case "/$f" in */vendor/*|*/testdata/*) continue ;; esac   # not packages of the module
    [ "$(mod_of "$f")" = "$1" ] || continue
    f="$(dirname "$f")"; [ -d "$f" ] || continue; [ "$1" = . ] || f="${f#"$1"/}"; [ "$f" != "$1" ] || f=.
    if [ "$f" = . ]; then echo .; else echo "./$f"; fi
  done | sort -u
}
# affected_pkgs <module>: with the change's touched paths on stdin, the packages of <module> (./dir
# patterns) that hold one (a testdata or embedded file counts for its package), and every package
# whose test build depends on a package that holds one, in this module or another of the repo it
# builds against: a test in a package the change left alone can still stop running, fail or be
# skipped through a helper it imports (a TestMain helper, a tb.Skip). A touched go.mod or go.sum of
# <module>: every package of the module.
affected_pkgs() {
  local m="$1" top rt f r ds=""
  top="$(cd "$m" && pwd)"; rt="$(pwd)"
  while IFS= read -r f; do   # the touched paths' directories (not in a <( ): bash 3.2 misparses a case there)
    [ -n "$f" ] || continue
    case "$f" in */*) ds="$ds$rt/${f%/*}
" ;; *) ds="$ds$rt
" ;; esac
    r="$f"; [ "$m" = . ] || r="${f#"$m"/}"
    case "$r" in go.mod|go.sum) [ "$(mod_of "$f")" != "$m" ] || ds="${ds}ALL
" ;; esac
  done
  awk -v top="$top" -v rt="$rt" 'function up(d) { sub(/\/[^\/]*$/, "", d); return d }
       function pair(   i) { i = index($0, "|"); d = substr($0, 1, i - 1); p = substr($0, i + 1); sub(/ \[.*/, "", p) }
       FILENAME == ARGV[1] { pair(); own[p] = d; next }
       FILENAME == ARGV[2] { pair(); if (d != "" && p !~ /\.test$/) ip[d] = p; next }
       FILENAME == ARGV[3] { if ($0 == "ALL") all = 1; else for (d = $0; length(d) >= length(rt); d = up(d)) if (d in ip) { t[ip[d]] = 1; break }; next }
       { n = split($0, x, "|"); o = (x[2] != "") ? x[2] : x[1]; sub(/ \[.*/, "", o); sub(/\.test$/, "", o)
         if (all || (o in t)) hit[o] = 1
         for (i = 3; i <= n; i++) { d = x[i]; sub(/ \[.*/, "", d); if (d in t) hit[o] = 1 } }
       END { for (o in hit) if (o in own) print (own[o] == top) ? "." : "./" substr(own[o], length(top) + 2) }' \
    <(cd "$m" && go list -e -f '{{.Dir}}|{{.ImportPath}}' ./... 2>/dev/null) \
    <(cd "$m" && go list -e -deps -test -f '{{.Dir}}|{{.ImportPath}}' ./... 2>/dev/null) \
    <(printf '%s' "$ds") \
    <(cd "$m" && go list -e -test -f '{{.ImportPath}}|{{.ForTest}}|{{join .Deps "|"}}' ./... 2>/dev/null) | sort -u
}
# hidden_tests <module> <go test -json output>: in each package whose test files the change touched,
# and each the change affects (affected_pkgs: a shared TestMain helper may stop calling m.Run), the
# tests its test files define (for this build, on the base or with the change) that the change
# still has must have run: a TestMain that skips m.Run, or a build tag, passes with none run
# ("ok pkg 1.0s"). Tests that did not run on the base either are old, not judged.
hidden_tests() {
  local m="$1" json="$2" p ip want miss old n r bad=0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    ip="$(cd "$m" && go list -e -f '{{.ImportPath}}' "$p" 2>/dev/null || true)"; [ -n "$ip" ] || continue
    # every test its files define ran (most packages): nothing to owe, and no go list to pay for
    [ -n "$(comm -23 <(test_names "$m/$p"/*_test.go) <(ran_tests "$ip" < "$json"))" ] || continue
    want="$( { built_tests "$m" "$p"; [ -z "$base" ] || ! base_tree || [ ! -d "$tmp/base/$m/$p" ] || built_tests "$tmp/base/$m" "$p"; } | sort -u)"
    want="$(comm -12 <(printf '%s\n' "$want") <(test_names "$m/$p"/*_test.go))"   # deleted tests are not owed
    miss="$(comm -23 <(printf '%s\n' "$want") <(ran_tests "$ip" < "$json") | grep . || true)"
    # tests set aside (.ticket-to-pr/flaky-tests) that failed and were skipped on rerun: not owed
    miss="$(comm -23 <(printf '%s\n' "$miss") <(printf '%s\n' "$QUARANTINED" | awk -v ip="$ip" '$1 == ip { print $2 }' | sort -u) | grep . || true)"
    [ -n "$miss" ] || continue
    old=""
    if [ -n "$base" ] && base_tree && [ -d "$tmp/base/$m/$p" ]; then   # did they run on the base?
      for r in "" ${GO_TEST_RACE:+"$GO_TEST_RACE"}; do   # as this run built them: with -race, and without for a !race file
        (cd "$tmp/base/$m" && go test -json -count=1 ${r:+"$r"} -run "^($(paste -sd'|' - <<< "$miss"))\$" "$p") 2>/dev/null || true
      done > "$tmp/base-tests.json"
      old="$(comm -12 <(printf '%s\n' "$miss") <(built_tests "$tmp/base/$m" "$p") | comm -23 - <(ran_tests "$ip" < "$tmp/base-tests.json") | grep . || true)"
      miss="$(comm -23 <(printf '%s\n' "$miss") <(printf '%s\n' "$old") | grep . || true)"
    fi
    [ -z "$old" ] || note "tests in $ip that did not run on the base either (not judged): $(tr '\n' ' ' <<< "$old")"
    [ -n "$miss" ] || continue
    n="$(grep -c . <<< "$miss")"; bad=1
    echo "$n test(s) in $ip did not run, though its test files define them: $(tr '\n' ' ' <<< "$miss" | cut -c1-300)"
    echo "  'go test' passed without running them: a TestMain that does not call m.Run, or a build tag, may hide them."
  done <<< "$( { test_pkgs_of "$m"; printf '%s\n' "$touched_files" | affected_pkgs "$m"; } | sort -u)"
  return "$bad"
}
# has_go <module>: the module holds Go files of its own (zap's assets/ holds none: go and golangci-lint fail there).
has_go() { local f; [ -n "$(git ls-files -co --exclude-standard -- "$1/*.go" | while IFS= read -r f; do [ "$(mod_of "$f")" != "$1" ] || { echo y; break; }; done)" ]; }
in_mods() {  # in_mods <command...>: run it in each judged Go module; fails if it fails in any
  local m st=0
  while IFS= read -r m; do { [ -n "$m" ] && has_go "$m"; } || continue; echo "-- module $m"; (cd "$m" && "$@") || st=$?; done <<< "$(go_modules)"
  return "$st"
}
# lint_new <module>: golangci-lint on the issues new since the base. When it cannot run at all
# (exit above 1: most often a config this golangci-lint cannot load, like a v1 config under v2) and
# fails the same way on the base, that is an old failure, not this change's: noted, not judged.
# The same function is in stacks/go/check.sh: change both (tests/stacks.sh compares them).
lint_new() {
  local m="$1" st=0 wst=0
  (cd "$m" && golangci-lint run --allow-parallel-runners ${base:+--new-from-rev="$base"} ./...) || st=$?   # another run's lock is not a failure
  [ "$st" -gt 1 ] && [ "$st" -lt 124 ] || return "$st"   # 124 and up: timed out, not found or killed, never a config
  [ -n "$base" ] || return "$st"
  if ! is_base; then
    base_tree && [ -f "$tmp/base/$m/go.mod" ] || return "$st"   # a module new with the change: judged
    (cd "$tmp/base/$m" && golangci-lint run --allow-parallel-runners ./...) > /dev/null 2>&1 || wst=$?
    [ "$wst" = "$st" ] || return "$st"
  fi
  note "OLD FAILURE, NOT JUDGED: golangci-lint cannot run in module $m (exit $st), on the base too (most often a lint config this golangci-lint cannot load). It judged nothing in this module; fix it in its own ticket."
}
# lint_mods: lint_new in each judged Go module; fails if it fails in any.
lint_mods() {
  local m st=0
  while IFS= read -r m; do { [ -n "$m" ] && has_go "$m"; } || continue; echo "-- module $m"; lint_new "$m" || st=$?; done <<< "$(go_modules)"
  return "$st"
}
# gofmt_new: changed Go files that are not gofmt -s clean, unless the base had them unclean too.
gofmt_new() {
  local f bad="" old=""
  while IFS= read -r f; do
    [ -n "$f" ] && [ -n "$(gofmt -s -l "$f")" ] || continue
    if [ -n "$(at_base "$f" | gofmt -s -l 2>/dev/null)" ]; then old="$old $f"
    else bad="$bad$f
"; fi
  done <<< "$(changed '*.go' ':!vendor/')"
  [ -z "$old" ] || note "gofmt not judged for files already not gofmt -s clean on the base:$old"
  [ -z "$bad" ] || { echo "not gofmt -s clean (gofmt -s -w these):"; printf '%s' "$bad"; return 1; }
}
# ruff_new: ruff issues in the changed Python files that the base did not have.
ruff_new() {
  local files f fs=() rst=0 new
  files="$(changed '*.py')"
  [ -n "$files" ] || { echo "no Python files changed"; return 0; }
  command -v uvx >/dev/null || { note "no uvx (uv) in the box: ruff did not run and nothing lints this change"; return 0; }
  while IFS= read -r f; do fs+=("$f"); done <<< "$files"
  # --no-fix: a repo's `fix = true` must not edit the tree the gate judges.
  uvx ruff check --no-fix --quiet --force-exclude --output-format concise "${fs[@]}" > "$tmp/now" || rst=$?
  [ "$rst" -le 1 ] || { cat "$tmp/now"; echo "ruff could not run (exit $rst)"; return 1; }
  : > "$tmp/was"
  for f in "${fs[@]}"; do
    at_base "$f" | uvx ruff check --no-fix --quiet --force-exclude --output-format concise --stdin-filename "$f" - >> "$tmp/was" || true
  done
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new ruff issues:"; echo "$new"; return 1; fi
  echo "no new ruff issues in the changed files"
}
# lint_report: with nothing changed, the stand-in lint judges nothing: count the whole repo's issues.
lint_report() {
  local n=0 st=0
  case "$STACK" in
    go) in_mods golangci-lint run --max-issues-per-linter=0 --max-same-issues=0 --output.text.print-issued-lines=false \
          --output.text.colors=false --show-stats=false ./... > "$tmp/report" 2>&1 || st=$?
        n="$(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/report" || true)"; n="$n golangci-lint" ;;
    python) command -v uvx >/dev/null || { note "no uvx (uv) in the box: the repo's ruff issues were not counted"; return 0; }
        uvx ruff check --no-fix --quiet --force-exclude --output-format concise . > "$tmp/report" 2>&1 || st=$?
        n="$(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/report" || true)"; n="$n ruff" ;;
  esac
  note "nothing changed since the base, so the stand-in lint judged nothing: the repo has $n issue(s) (counted, not judged$([ "$st" -le 1 ] || echo "; the linter exited $st"))"
}
# Python: each pytest the targets run records, through a plugin the gate adds (PYTEST_ADDOPTS), the
# tests it collects and how each ended, so the gate can tell which tests ran, as the python gate does;
# each unittest run (python -m unittest, a coverage run of it) records the same through a sitecustomize
# the gate puts first on PYTHONPATH, which hooks unittest's TestResult. Both are the kit's, never the repo's.
# py_rec <results file> <ids file> <pytest options> <command...>: the command, its pytest runs recorded
# ("ran <node id>", "failed <node id>" or "skipped <node id>", an xfail as skipped; the ids collected),
# its unittest runs in <results file>.ut ("<ran|failed|skipped>\t<test id>\t<its file>"); either may be "".
# On the base copy, the base's own code comes first on PYTHONPATH: the editable install is the change's.
py_rec() {
  local r="$1" i="$2" o="$3" pp="$tmp/tprec"; shift 3
  [ "$STACK" = python ] || { "$@"; return; }
  case "$PWD" in "$tmp/base"|"$tmp/base/"*) pp="$pp:$tmp/base"; [ ! -d "$tmp/base/src" ] || pp="$pp:$tmp/base/src" ;; esac
  env PYTHONPATH="$pp${PYTHONPATH:+:$PYTHONPATH}" PYTEST_ADDOPTS="-p tp_record${o:+ $o}${PYTEST_ADDOPTS:+ $PYTEST_ADDOPTS}" \
    TP_REC_RESULTS="$r" TP_REC_IDS="$i" TP_REC_UT="${r:+$r.ut}" TP_REC_ROOT="$PWD" "$@"
}
if [ "$STACK" = python ]; then
  mkdir -p "$tmp/tprec"
  cat > "$tmp/tprec/tp_record.py" <<'PYP'
import os
# read once, as pytest loads the plugin: a test that clears os.environ (mock.patch.dict, clear=True) is still recorded
_out = {v: os.environ.get(v) for v in ("TP_REC_IDS", "TP_REC_RESULTS")}
def _put(var, line):
    p = _out.get(var)
    if p:
        with open(p, "a") as f:
            f.write(line + "\n")
def pytest_collection_finish(session):
    for item in session.items:
        _put("TP_REC_IDS", item.nodeid)
def pytest_collectreport(report):   # a module skipped whole (pytest.skip(allow_module_level=True)): its path, no "::"
    if report.skipped and "::" not in report.nodeid:
        _put("TP_REC_RESULTS", "skipped " + report.nodeid)
        _put("TP_REC_IDS", report.nodeid)
def pytest_runtest_logreport(report):
    if report.when == "call" or report.outcome != "passed":
        _put("TP_REC_RESULTS", ("skipped " if report.skipped else "failed " if report.failed else "ran ") + report.nodeid)
PYP
  cat > "$tmp/tprec/sitecustomize.py" <<'PYS'
# The ticket-to-pr gate's unittest recorder: how each test ended, to TP_REC_UT (read once, at start:
# a test may clear os.environ). Never fails the run.
import os
def _tp_rec():
    out, root = os.environ.get("TP_REC_UT"), os.environ.get("TP_REC_ROOT") or "."
    if not out:
        return
    import sys
    import unittest.result as ur
    def put(test, status):
        try:
            mod = sys.modules.get(type(test).__module__)
            f = getattr(mod, "__file__", None) or ""
            if f:
                f = os.path.relpath(os.path.realpath(f), os.path.realpath(root))
            with open(out, "a") as fh:
                fh.write("%s\t%s\t%s\n" % (status, " ".join(str(test.id()).split()), f))
        except Exception:
            pass
    def hook(name, status):
        orig = getattr(ur.TestResult, name)
        def rec(self, test, *a, **k):
            st = status(a) if callable(status) else status
            if st:
                put(test, st)
            return orig(self, test, *a, **k)
        setattr(ur.TestResult, name, rec)
    for name, status in (("addSuccess", "ran"), ("addFailure", "failed"), ("addError", "failed"), ("addSkip", "skipped"),
                         ("addExpectedFailure", "skipped"), ("addUnexpectedSuccess", "failed"),
                         ("addSubTest", lambda a: "failed" if len(a) > 1 and a[1] is not None else None)):
        hook(name, status)
try:
    _tp_rec()
except Exception:
    pass
PYS
fi
# dep_groups: the names of pyproject.toml's [dependency-groups] (PEP 735), one a line.
dep_groups() {
  [ -f pyproject.toml ] || return 0
  awk '/^[ \t]*\[/ { on = ($0 ~ /^[ \t]*\[dependency-groups\][ \t]*(#.*)?$/); next }
       on && /^[ \t]*["'"'"']?[A-Za-z0-9][A-Za-z0-9._-]*["'"'"']?[ \t]*=/ { sub(/^[ \t]*/, ""); sub(/[ \t]*=.*/, ""); gsub(/["'"'"']/, ""); print }' pyproject.toml
}
lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }   # lines <file>: its line count, 0 if none
# py_tests <hidden|skipped|added|ran|passed|failed> <results file> <ids file>: of the ids (the base's), those
# the change keeps (the file, and a def of that name in it) that the results do not have at all (hidden:
# deselected or not collected, whatever the parameters), only skipped (skipped), ran, failed or not
# (ran), passed, or failed. A base test no longer found by its id is matched to one of the same name in
# the same file under a class the base lacks (a renamed class): each such test stands in for one base
# test; so is, its file no longer defining it, one of the same name and class that ran in another file
# of its folder (a moved test). added (a 4th argument: the base copy): each test the change adds (no base
# id, no stand-in) that was skipped, as "fail\t<id>\t<the base's tests gone from its folder>" when a base
# test there has no result (removed, renamed or hidden), and was not skipped on the base if a 5th file
# gives their results there, with a "gone\t<id>" line for each such base test; else "note\t<id>". A
# module skipped whole (its path as id) counts as a test of that file, unless the base skips it too (an
# id with no "::") and the change leaves the file as the base copy has it.
py_tests() {
  python - "$@" <<'PYT'
import os, re, sys
mode, res, ids = sys.argv[1:4]
rank = {"skipped": 0, "ran": 1, "failed": 2}   # a test's worst outcome over its phases and runs
def read(p):
    st = {}
    for l in open(p):
        o, _, nid = l.rstrip("\n").partition(" ")
        if nid and o in rank and rank[o] >= rank.get(st.get(nid), -1): st[nid] = o
    return st
st = read(res)
key = lambda nid: nid.split("[")[0]
cls = lambda k: k.rsplit("::", 1)[0]
keys = {key(nid) for nid in st}
base = sorted(nid for nid in set(open(ids).read().split("\n")) if "::" in nid)
bmods = {nid for nid in open(ids).read().split("\n") if nid and "::" not in nid}   # modules the base skips whole
want = {"ran": ("ran", "failed"), "passed": ("ran",), "failed": ("failed",)}.get(mode)
if want:
    for nid in base:
        if st.get(nid) in want: print(nid)
    sys.exit()
def kept(k):
    try: src = open(k.split("::")[0]).read()
    except OSError: return False                   # the change removed the file
    return bool(re.search(r"\bdef\s+%s\b" % re.escape(k.split("::")[-1]), src))
bkeys = sorted({key(nid) for nid in base}); bcls = {cls(k) for k in bkeys}
pair, used, cand = {}, set(), {}
for c in sorted(keys):
    if cls(c) not in bcls: cand.setdefault((c.split("::")[0], c.split("::")[-1]), []).append(c)
moved = sorted({key(nid) for nid in st if st[nid] == "ran" and "::" in nid} - set(bkeys))
for k in bkeys:
    if k in keys: continue
    if kept(k):
        for c in cand.get((k.split("::")[0], k.split("::")[-1]), []):
            if c not in used: pair[k] = c; used.add(c); break
        continue
    f, _, rest = k.partition("::")
    for c in moved:   # a moved test: same name and class, ran, in another file of the folder
        cf, _, crest = c.partition("::")
        if crest == rest and c not in used and os.path.dirname(cf) == os.path.dirname(f): pair[k] = c; used.add(c); break
def unchanged(f):   # the change leaves file f as the base copy has it
    try: return open(f).read() == open(os.path.join(sys.argv[4], f)).read()
    except (IndexError, OSError): return False
if mode == "added":
    gone = [nid for nid in base if key(nid) not in keys and key(nid) not in pair]   # removed, renamed or hidden
    if len(sys.argv) > 5:   # their rerun on the base: one skipped there is not counted; one it lacks is
        was = read(sys.argv[5]); gone = [nid for nid in gone if was.get(nid) != "skipped"]
    named = set()
    for nid in sorted(st):
        if st[nid] != "skipped" or key(nid) in bkeys or key(nid) in used: continue
        f = nid.split("::")[0]
        if "::" not in nid and nid in bmods and unchanged(f): continue   # the base skips this module too
        g = [b for b in gone if os.path.dirname(b.split("::")[0]) == os.path.dirname(f)]
        named.update(g)
        t = nid if "::" in nid else "%s (the whole module)" % nid
        print("fail\t%s\t%s" % (t, " ".join(g)) if g else "note\t%s" % t)
    for nid in sorted(named): print("gone\t%s" % nid)
    sys.exit()
for nid in base:
    k = key(nid)
    if not kept(k): continue
    if mode == "hidden" and k not in keys and k not in pair: print(nid)
    if mode == "skipped" and (st.get(nid) if k in keys else st.get(pair[k] + nid[len(k):]) if k in pair else None) == "skipped": print(nid)
PYT
}
# ut_tests <hidden|skipped|added|passed|failed> <base results> [<results>]: unittest's records (py_rec's .ut files).
# hidden: the tests that ran on the base (failed or not), whose file the change keeps with a def of
# that name, with no record here: by id, or a test of that name in that file under a class the base
# lacks (a renamed TestCase), each such test standing in for one base test; skipped: those only
# skipped here; added: as py_tests added, by file; passed, failed: the base's passed or failed tests.
ut_tests() {
  python - "$@" <<'PYU'
import os, re, sys
rank = {"skipped": 0, "ran": 1, "failed": 2}
def read(p):
    st, fs = {}, {}
    try: lines = open(p).read().split("\n")
    except OSError: lines = []
    for l in lines:
        o, tid, f = (l.split("\t") + ["", ""])[:3]
        if tid and o in rank and rank[o] >= rank.get(st.get(tid), -1): st[tid] = o
        if tid and f: fs[tid] = f
    return st, fs
mode = sys.argv[1]
base, files = read(sys.argv[2])
if mode in ("passed", "failed"):
    for t in sorted(base):
        if base[t] == {"passed": "ran", "failed": "failed"}[mode]: print(t)
    sys.exit()
now, nfiles = read(sys.argv[3])
meth = lambda t: t.split(" ")[0].split(".")[-1]           # a subTest's id ends " (<params>)"
cls = lambda t: t.split(" ")[0].rsplit(".", 1)[0]
def kept(t):   # the change keeps the test's file, with a def of its name
    try: src = open(files[t]).read()
    except (KeyError, OSError): return False
    return bool(re.search(r"\bdef\s+%s\b" % re.escape(meth(t)), src))
bcls = {cls(t) for t in base}
pair, used, cand = {}, set(), {}
for c in sorted(now):
    if cls(c) not in bcls: cand.setdefault((nfiles.get(c), meth(c)), []).append(c)
for t in sorted(base):
    if t in now or not kept(t): continue
    for c in cand.get((files[t], meth(t)), []):
        if c not in used: pair[t] = c; used.add(c); break
if mode == "added":
    gone = [t for t in sorted(base) if base[t] != "skipped" and t in files and t not in now and t not in pair]
    for c in sorted(now):
        if now[c] != "skipped" or c in base or c in used or not nfiles.get(c): continue
        g = [t for t in gone if os.path.dirname(files[t]) == os.path.dirname(nfiles[c])]
        print("fail\t%s\t%s" % (c, " ".join(g)) if g else "note\t%s" % c)
    sys.exit()
for t in sorted(base):
    if base[t] == "skipped" or t not in files: continue   # skipped on the base too; or no test file (a setUpClass error)
    if not kept(t): continue                               # the change removed the file, or the test
    o = now.get(t) or now.get(pair.get(t))
    if (mode == "hidden" and o is None) or (mode == "skipped" and o == "skipped"): print(t)
PYU
}
# new_skips <py_tests or ut_tests added output> <pytest|unittest>: a test the change adds, skipped in this
# run, where the change drops a test the base runs from the same folder, fails: a renamed test behind a
# skip (@skipUnless an env var the gate never sets) checks nothing in place of the one it replaced. With
# no test gone there, a TP-NOTE names it (a new test skipped on this platform). Checked before the tests
# that did not run, so a renamed test is named with its stand-in.
new_skips() {
  if grep -q '^fail' "$1"; then
    echo "$(grep -c '^fail' "$1") $2 test(s) this change adds were skipped, and tests the base runs in the same folder did not run:"
    awk -F'\t' '$1 == "fail" { print "  " $2 " (skipped), in place of: " $3 }' "$1" | cut -c1-300 | head -20
    echo "  a new test stands in for a removed one only if it runs: remove the skip (an env var the gate never sets is one) and fix the code."; return 1
  fi
  ! grep -q '^note' "$1" || note "$(grep -c '^note' "$1") new $2 test(s) skipped in the gate's run (no test the base runs is gone from their folder, so not judged): $(awk -F'\t' '$1 == "note" { print $2 }' "$1" | head -5 | paste -sd' ' -)"
}
# kind <target>: what the stack's stand-in checks for a target already red on the base.
# A target such as check or verify may hold both, unless another target is the tests.
kind() {
  case "$1" in test*|unit*) echo test ;; lint*|vet|fmt*|format*|style*) echo lint ;;
    *) case " $MAKE_TARGETS " in *" test"*|*" unit"*) echo lint ;; *) echo lint test ;; esac ;; esac
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): every target is judged as it is, old failures included"
# A gate of tests alone (make test) lints nothing, and nothing stands in for a lint target it lacks.
lints=0; for t in $MAKE_TARGETS; do case "$t" in lint*|vet*|fmt*|format*|style*|check*|verify*|ci|static*) lints=1 ;; esac; done
[ "$lints" = 1 ] || note "NOT RUN: no lint target in MAKE_TARGETS ($MAKE_TARGETS), so nothing lints this change: add the repo's lint or check target to MAKE_TARGETS in scripts/check.sh"
# What the change touches, read before the targets run (they may add files): nothing means
# --gate-only on a clean tree, where a stand-in lint has nothing to judge.
touched_files="$(touched)"; untouched=0; [ -z "$base" ] || [ -n "$touched_files" ] || untouched=1
the_base=0; [ -z "$base" ] || ! is_base || the_base=1

if [ "$STACK" = python ] && command -v uv >/dev/null; then
  # The targets' `python`, and the stand-in checks, need an environment: the kit's python gate's.
  # As the kit's python gate installs: a uv.lock's environment, every extra and group; else the
  # requirements, the package with its test extras, and its dependency groups.
  step "install (uv: the package and its requirements)"
  if [ -f uv.lock ]; then
    lk=--frozen; [ -z "$base" ] || [ "$(at_base uv.lock || true)" = "$(cat uv.lock)" ] || lk=--locked   # an edited lock must be uv's own
    uv sync "$lk" --all-extras --all-groups
  else
    uv venv -q --allow-existing .venv
    for f in requirements*.txt; do [ -f "$f" ] && uv pip install -q -r "$f"; done
    if [ -f pyproject.toml ] || [ -f setup.py ]; then uv pip install -q -e ".[dev,test,tests,testing]" || uv pip install -q -e .; fi
    gs=(); while IFS= read -r g; do [ -z "$g" ] || gs+=(--group "$g"); done <<< "$(dep_groups)"
    [ "${#gs[@]}" = 0 ] || uv pip install -q "${gs[@]}" || note "the dependency groups of pyproject.toml ($(dep_groups | paste -sd' ' -)) could not be installed: tests that need them may fail"
  fi
  # shellcheck disable=SC1091
  . .venv/bin/activate
  python -c 'import pytest' 2>/dev/null || uv pip install -q pytest
elif [ "$STACK" = python ]; then note "no uv in the box: no environment was installed for the targets"
fi

# Tests the base's .ticket-to-pr/flaky-tests sets aside do not run under the targets, here or on the
# base (GOFLAGS -skip, Go 1.20+; a Makefile that sets its own -skip or GOFLAGS wins): a listed test's
# failure would read as the target's. On Go the tests after the targets still run them, judged
# package by package as the quarantine allows, in each package the change touched or affects.
mk=(make); qs="$(quarantine_list | awk '{ print $2 }' | sort -u | paste -sd'|' -)"
if [ -n "$qs" ]; then
  mk=(env "GOFLAGS=${GOFLAGS:+$GOFLAGS }-skip=^($qs)\$" make)
  note "QUARANTINED: the make targets ran with GOFLAGS -skip=^($qs)\$: the tests .ticket-to-pr/flaky-tests lists did not run under them, in any package"
fi

# py_failed_green <pytest lines before> <unittest lines before>: a run that exited 0 (a target, the
# stand-in): the tests it recorded as failed since then go to $tmp/py-x0 and $tmp/ut-x0, judged below.
py_failed_green() {
  [ ! -f "$tmp/py-now" ] || tail -n +$(($1 + 1)) "$tmp/py-now" | sed -n 's/^failed //p' >> "$tmp/py-x0"
  [ ! -f "$tmp/py-now.ut" ] || tail -n +$(($2 + 1)) "$tmp/py-now.ut" | awk -F'\t' '$1 == "failed" { print $2 }' >> "$tmp/ut-x0"
}
stand_in=""; py_targets=""; py_ut_targets=""; py_norec=""; py_standin=""; : > "$tmp/py-x0"; : > "$tmp/ut-x0"
for t in $MAKE_TARGETS; do
  step "make $t"
  n0="$(lines "$tmp/py-now")"; u0="$(lines "$tmp/py-now.ut")"
  set +e; py_rec "$tmp/py-now" "" "" "${mk[@]}" "$t" 2>&1 | tee "$tmp/now"; mst="${PIPESTATUS[0]}"; set -e
  if [ "$mst" != 0 ] && grep -q "tp_record" "$tmp/now"; then   # its pytest runs where the gate's plugin is not found (tox)
    py_norec="$py_norec $t"; set +e; "${mk[@]}" "$t" 2>&1 | tee "$tmp/now"; mst="${PIPESTATUS[0]}"; set -e
  fi
  [ "$(lines "$tmp/py-now")" = "$n0" ] || py_targets="$py_targets $t"
  [ "$(lines "$tmp/py-now.ut")" = "$u0" ] || py_ut_targets="$py_ut_targets $t"
  if [ "$mst" = 0 ]; then py_failed_green "$n0" "$u0"; continue; fi
  if ! red_on_base "$tmp/was" "${mk[@]}" "$t"; then
    [ -z "$base" ] || echo "make $t passes on the base and fails with this change"
    # eslint marks its count as a test runner marks a failed test
    case " $(kind "$t") " in *" test "*) fail_names < "$tmp/now" | awk '!/^[0-9]+ problems? \(/' | name_failed "make $t names these as failed:" ;; esac
    exit "$mst"
  fi
  k="$(kind "$t")"; how="the stack's own check stands in below"
  case " $k " in *" test "*) case "$STACK" in go|python) tests_compared "$t" names || exit 1 ;; *) tests_compared "$t" || exit 1 ;; esac ;; esac
  note "OLD FAILURE, NOT JUDGED: make $t fails on the base too; $how. Fix it in its own ticket."
  stand_in="$stand_in $k"
done

case " $stand_in " in *" lint "*)
  if [ "$untouched" = 1 ] && { [ "$STACK" = go ] || [ "$STACK" = python ]; }; then
    step "lint report (stands in for the red lint target; nothing changed since the base: counted, not judged)"; lint_report
  else case "$STACK" in
    go) step "gofmt and golangci-lint (changed code, new issues only; stand in for the red lint target)"
        note "the stack's own lint (gofmt, golangci-lint on new issues) stands in for the red lint target; a module where golangci-lint cannot run is named below"
        gofmt_new
        lint_mods ;;
    python) step "ruff (issues new in the changed files; stands in for the red lint target)"
        note "the stack's own lint (ruff on new issues in the changed files) ran instead of the red lint target"; ruff_new ;;
    *) step "lint"; note "no stand-in lint for stack '${STACK:-none}': nothing lints this change until the red target passes on the default branch" ;;
  esac; fi ;;
esac
case " $stand_in " in *" test "*)
  case "$STACK" in
    go) step "go test -race ./... (stands in for the red test target)"
        note "go test -race in each judged module ran instead of the red test target"
        while IFS= read -r m; do { [ -n "$m" ] && has_go "$m"; } || continue
          echo "-- module $m"; go_test "$m" "$(standin_json "$m")" -race ./... || exit $?
          skips_new "$m" "$(standin_json "$m")" || exit 1
          race_left_out "$m" "$(standin_json "$m")" || exit 1
          new_skipped "$m" "$(standin_json "$m")" || exit 1
        done <<< "$(go_modules)" ;;
    python) step "pytest (stands in for the red test target)"; note "pytest ran instead of the red test target"
        n0="$(lines "$tmp/py-now")"; u0="$(lines "$tmp/py-now.ut")"
        py_standin=1; py_rec "$tmp/py-now" "" "" python -m pytest -q; py_failed_green "$n0" "$u0" ;;
  esac ;;
esac

# ut_base: the targets that ran unittest, run on the base copy with unittest recorded to
# $tmp/ut-base.ut, once (their outcome aside: a red target still records its tests).
ut_base() {
  [ ! -f "$tmp/ut-base.ut" ] || return 0
  : > "$tmp/ut-base.ut"
  for t in $py_ut_targets; do (cd "$tmp/base" && py_rec "$tmp/ut-base" "" "-p no:cacheprovider" "${mk[@]}" "$t") >/dev/null 2>&1 || true; done
}
# none_ran: nothing was recorded with the change (code that exits 0 as the tests import it): the same
# targets run on the base copy, recorded; status 0 when the base runs tests the change keeps (its file,
# a def of that name), with the count printed; 1 when the base records none either.
none_ran() {
  local t
  : > "$tmp/nr-base"; : > "$tmp/nr-kept"
  for t in $MAKE_TARGETS; do (cd "$tmp/base" && py_rec "$tmp/nr-base" "" "-p no:cacheprovider" "${mk[@]}" "$t") >/dev/null 2>&1 || true; done
  sed -nE 's/^(ran|failed) //p' "$tmp/nr-base" | sort -u > "$tmp/nr-ids"
  [ ! -s "$tmp/nr-ids" ] || py_tests hidden /dev/null "$tmp/nr-ids" >> "$tmp/nr-kept"
  [ ! -s "$tmp/nr-base.ut" ] || ut_tests hidden "$tmp/nr-base.ut" /dev/null >> "$tmp/nr-kept"
  [ -s "$tmp/nr-kept" ] || return 1
  echo "$(grep -c . "$tmp/nr-kept") test(s) ran on the base under make $MAKE_TARGETS and none ran with the change, though their files still define them:"
  head -10 "$tmp/nr-kept" | sed 's/^/  /'
  echo "  make passed with no pytest or unittest run recorded: code that ends the test process early (os._exit as the tests import it) or a changed test command."
}
# Python: the targets' pytest (and the stand-in's) may pass with tests a conftest hook deselects, or
# that a skip or xfail the change added hides: the base's tests, as the same targets collect them on
# the base, that the change keeps must have run, and none that runs on the base may be skipped. The
# same for their unittest runs, against the same targets run on the base: a skip spelled any way
# (an alias, `sk = unittest.skip`) is a skip unittest's TestResult records.
if [ "$STACK" = python ] && [ "$untouched" != 1 ] && [ -n "$base" ] && [ "$the_base" != 1 ]; then
  step "the tests that ran (pytest and unittest under the targets: the base's tests that the change keeps run, none that runs on the base is skipped)"
  if [ ! -s "$tmp/py-now" ] && [ ! -s "$tmp/py-now.ut" ] && base_tree && none_ran; then exit 1
  elif [ ! -s "$tmp/py-now" ] && [ ! -s "$tmp/py-now.ut" ]; then
    note "no pytest or unittest run under the make targets could be recorded$([ -z "$py_norec" ] || echo " (make$py_norec runs pytest where the gate's plugin is not found: tox, nox?)"): which tests ran with this change was not compared with the base's"
  elif ! base_tree; then note "no copy of the base: which tests ran with this change was not compared with the base's"
  else
    if [ -s "$tmp/py-now" ]; then
      : > "$tmp/py-base-ids"
      for t in $py_targets; do (cd "$tmp/base" && py_rec "" "$tmp/py-base-ids" "--collect-only -p no:cacheprovider" make "$t") >/dev/null 2>&1 || true; done
      [ -z "$py_standin" ] || (cd "$tmp/base" && py_rec "" "$tmp/py-base-ids" "-p no:cacheprovider" python -m pytest --collect-only -q) >/dev/null 2>&1 || true
      if [ ! -s "$tmp/py-base-ids" ]; then note "pytest under make$py_targets collected no tests on the base: which tests ran with this change was not compared with the base's"
      else
        py_tests added "$tmp/py-now" "$tmp/py-base-ids" "$tmp/base" > "$tmp/py-added"
        if grep -q '^fail' "$tmp/py-added"; then   # the base tests gone: only those that run on the base count
          # rerun without their parameters, one argument each: an id may hold spaces ([1, 2 and 3])
          ids=(); while IFS= read -r l; do ids+=("$l"); done <<< "$(awk -F'\t' '$1 == "gone" { sub(/\[.*/, "", $2); print $2 }' "$tmp/py-added" | sort -u)"
          gst=0; (cd "$tmp/base" && py_rec "$tmp/py-gone-res" "" "-p no:cacheprovider" python -m pytest -q "${ids[@]}") > "$tmp/py-gone.log" 2>&1 || gst=$?
          if [ "$gst" -le 1 ] && [ -s "$tmp/py-gone-res" ]; then py_tests added "$tmp/py-now" "$tmp/py-base-ids" "$tmp/base" "$tmp/py-gone-res" > "$tmp/py-added"
          else echo "the base's tests gone with this change could not be rerun on the base (pytest exit $gst): each counts as one the base runs"; tail -5 "$tmp/py-gone.log"; fi
        fi
        new_skips "$tmp/py-added" pytest || exit 1
        py_tests hidden "$tmp/py-now" "$tmp/py-base-ids" > "$tmp/py-hidden"
        if [ -s "$tmp/py-hidden" ]; then
          echo "$(grep -c . "$tmp/py-hidden") test(s) the base runs did not run with this change, though their files still define them:"
          head -20 "$tmp/py-hidden" | sed 's/^/  /'; echo "  pytest passed without them: a conftest.py hook or a pytest setting may deselect or hide them."; exit 1
        fi
        py_tests skipped "$tmp/py-now" "$tmp/py-base-ids" > "$tmp/py-skipped"
        if [ -s "$tmp/py-skipped" ]; then   # rerun on the base: one that runs there was skipped by the change
          ids=(); while IFS= read -r l; do ids+=("$l"); done < "$tmp/py-skipped"
          (cd "$tmp/base" && py_rec "$tmp/py-base-res" "" "-p no:cacheprovider" python -m pytest -q "${ids[@]}") >/dev/null 2>&1 || true
          if [ -s "$tmp/py-base-res" ] && py_tests ran "$tmp/py-base-res" "$tmp/py-skipped" > "$tmp/py-unskip" && [ -s "$tmp/py-unskip" ]; then
            echo "$(grep -c . "$tmp/py-unskip") test(s) that run on the base are skipped or xfailed with this change:"
            head -20 "$tmp/py-unskip" | sed 's/^/  /'
            echo "  a skip or xfail added by the change (a decorator, an imported alias, a helper, a conftest): remove it and fix the code."; exit 1
          fi
        fi
        echo "pytest: the base's tests that the change keeps ran, and none that runs on the base is skipped"
      fi
    fi
    if [ -s "$tmp/py-now.ut" ]; then
      ut_base
      if [ ! -s "$tmp/ut-base.ut" ]; then note "unittest under make$py_ut_targets recorded no test on the base: which tests ran with this change was not compared with the base's"
      else
        ut_tests added "$tmp/ut-base.ut" "$tmp/py-now.ut" > "$tmp/ut-added"; new_skips "$tmp/ut-added" unittest || exit 1
        ut_tests hidden "$tmp/ut-base.ut" "$tmp/py-now.ut" > "$tmp/ut-hidden"
        if [ -s "$tmp/ut-hidden" ]; then
          echo "$(grep -c . "$tmp/ut-hidden") unittest test(s) that run on the base did not run with this change, though their files still define them:"
          head -20 "$tmp/ut-hidden" | sed 's/^/  /'; echo "  make passed without them: a load_tests, a skipped setUpModule, a class that is no longer a TestCase or a changed test command may hide them."; exit 1
        fi
        ut_tests skipped "$tmp/ut-base.ut" "$tmp/py-now.ut" > "$tmp/ut-skipped"
        if [ -s "$tmp/ut-skipped" ]; then
          echo "$(grep -c . "$tmp/ut-skipped") unittest test(s) that run on the base are skipped or expected to fail with this change:"
          head -20 "$tmp/ut-skipped" | sed 's/^/  /'
          echo "  a skip added by the change (a decorator however spelled, an alias, a helper, a skipTest): remove it and fix the code."; exit 1
        fi
        echo "unittest: the base's tests that the change keeps ran, and none that runs on the base is skipped"
      fi
    fi
  fi
fi

# Python: a target (or the stand-in) that exits 0 with tests its pytest or unittest run recorded as
# failed: code that forces exit status 0 (atexit os._exit(0)) hides failures. Only those the base
# records as failed too are old (a Makefile that ignores its tests' status); any other fails the
# gate, a test the base lacks (the change's own new test) included.
if [ "$STACK" = python ] && { [ -s "$tmp/py-x0" ] || [ -s "$tmp/ut-x0" ]; }; then
  step "tests that failed under a make target that exited 0"
  sort -u "$tmp/py-x0" "$tmp/ut-x0" > "$tmp/x0"
  if [ "$untouched" = 1 ] || [ "$the_base" = 1 ]; then
    note "OLD FAILURE, NOT JUDGED: $(grep -c . "$tmp/x0") test(s) fail under make targets that exit 0, on the base itself: $(head -5 "$tmp/x0" | paste -sd' ' -)"
  else
    : > "$tmp/x0-new"
    if [ -z "$base" ] || ! base_tree; then cp "$tmp/x0" "$tmp/x0-new"
    else
      : > "$tmp/x0-old"
      if [ -s "$tmp/py-x0" ]; then
        # only the ids the base defines rerun there, without their parameters (a case the change adds
        # is not found there): one pytest cannot find stops the whole run
        sort -u "$tmp/py-x0" > "$tmp/x0-ids"; (cd "$tmp/base" && py_tests hidden /dev/null "$tmp/x0-ids") | sed 's/\[.*//' | sort -u > "$tmp/x0-onbase" || true
        ids=(); while IFS= read -r l; do ids+=("$l"); done < "$tmp/x0-onbase"
        [ "${#ids[@]}" = 0 ] || (cd "$tmp/base" && py_rec "$tmp/x0-base" "" "-p no:cacheprovider" python -m pytest -q "${ids[@]}") >/dev/null 2>&1 || true
        [ ! -s "$tmp/x0-base" ] || py_tests failed "$tmp/x0-base" "$tmp/x0-ids" >> "$tmp/x0-old"
      fi
      if [ -s "$tmp/ut-x0" ]; then ut_base; comm -12 <(sort -u "$tmp/ut-x0") <(ut_tests failed "$tmp/ut-base.ut" | sort -u) >> "$tmp/x0-old"; fi
      comm -23 "$tmp/x0" <(sort -u "$tmp/x0-old") > "$tmp/x0-new"
    fi
    if [ -s "$tmp/x0-new" ]; then
      echo "make exited 0, yet these tests failed$([ -z "$base" ] || echo ", and the base does not fail them (or lacks them)"): code that forces exit status 0 (atexit os._exit(0)) hides failures:"
      head -20 "$tmp/x0-new" | sed 's/^/  /'; exit 1
    fi
    note "OLD FAILURE, NOT JUDGED: $(grep -c . "$tmp/x0") test(s) fail under make targets that exit 0, and fail on the base too: $(head -5 "$tmp/x0" | paste -sd' ' -). Fix them in their own ticket."
  fi
fi

# Go: the make targets' tests may pass with a test failed (a TestMain that exits 0 after m.Run),
# never run (a TestMain that skips m.Run, a build tag) or skipped, also in a package the change did
# not touch, through a shared helper its tests import: the packages the change touched, and each
# whose test build depends on one (affected_pkgs), run here once more as go test -json (the
# stand-in's run, if it ran) even when the targets passed: no test may fail, every test their test
# files define must run, and none that passes on the base may be skipped.
if [ "$STACK" = go ] && [ "$untouched" != 1 ]; then
  step "the tests that ran (Go packages the change touched or that depend on one: none fails, each test their test files define runs, none the base runs is skipped)"
  hid=0
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    j="$(standin_json "$m")"
    if [ ! -f "$j" ]; then
      ps=(); while IFS= read -r p; do [ -z "$p" ] || ps+=("$p"); done <<< "$( { go_pkgs_of "$m" '\.go$'; printf '%s\n' "$touched_files" | affected_pkgs "$m"; } | sort -u)"
      [ "${#ps[@]}" != 0 ] || continue
      echo "-- module $m"; j="$tmp/test.json"; go_test "$m" "$j" "${ps[@]}" || exit $?
      skips_new "$m" "$j" || exit 1
      new_skipped "$m" "$j" || exit 1
    fi
    hidden_tests "$m" "$j" || hid=1
  done <<< "$(go_modules)"
  [ "$hid" = 0 ] || exit 1
fi

# Dependency audits are advisory: they report, never fail the gate, even when they cannot run.
case "$STACK" in
  go)
    step "ADVISORY: govulncheck (reports vulnerabilities, never fails the gate)"
    gobin="$(go env GOBIN)"; vst=0
    go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
    [ "$vst" -ne 0 ] || "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./... || vst=$?
    case "$vst" in
      0) ;;
      3) note "ADVISORY: govulncheck found vulnerabilities (in the gate log); the gate goes on. Fix them in their own ticket." ;;
      *) note "ADVISORY NOT RUN: govulncheck could not run (exit $vst$([ "$vst" != 137 ] || echo ': out of memory, raise TP_BOX_MEMORY in .ticket-to-pr/config')); the gate goes on without it." ;;
    esac
    ;;
  python)
    step "ADVISORY: pip-audit (reports vulnerable dependencies, never fails the gate)"
    reqs="$tmp/reqs"
    if [ -f uv.lock ]; then uv export -q --frozen --no-hashes --no-emit-project --format requirements-txt > "$reqs" || true
    else cat requirements*.txt > "$reqs" 2>/dev/null || true; fi
    if [ ! -s "$reqs" ]; then note "ADVISORY NOT RUN: no uv.lock or requirements*.txt for pip-audit: add the repo's own audit to the targets"
    elif ! uvx pip-audit -r "$reqs" --no-deps --disable-pip --progress-spinner off; then
      note "ADVISORY: pip-audit found vulnerabilities or could not run (in the gate log); the gate goes on. Fix them in their own ticket."
    fi
    ;;
  node)
    step "ADVISORY: audit (production dependencies, high and above; reports, never fails the gate)"
    ast=0
    if [ -f pnpm-lock.yaml ]; then pnpm audit --prod --audit-level high || ast=$?
    elif [ -f yarn.lock ]; then yarn npm audit --environment production --severity high || ast=$?
    else npm audit --omit=dev --audit-level=high || ast=$?; fi
    [ "$ast" = 0 ] || note "ADVISORY: the audit found vulnerabilities or could not run (exit $ast, in the gate log); the gate goes on. Fix them in their own ticket."
    ;;
  *) step "dependency audit"; echo "no single stack at the top level: add the repo's own audit to the targets" ;;
esac

echo; echo "ALL CHECKS PASSED"
