#!/usr/bin/env bash
# The one gate. The agent runs it before it finishes; the ticket workflow runs it
# before opening a PR; CI runs it on every PR. Same list everywhere.
# The ticket and @claude workflows set TICKET_AUTHOR_CHECK=quick for the authoring agent. A repo
# whose full run is slow may read it to test only the packages that changed: the gate job and CI
# still run everything.
# Lint and format judge only what the change adds: issues the base already had are not the
# change's to fix (an agent made to fix them rewrites code nobody asked it to touch).
set -euo pipefail
cd "$(dirname "$0")/.."

COVERAGE_MIN="${COVERAGE_MIN:-0}"   # optional floor on total unit coverage; the real check is that every criterion has a test
# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, lint and format judge the whole repo.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"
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
# mod_of <path>: the directory of the Go module that holds <path> (nearest go.mod; vendor/ and
# testdata/ hold no modules of their own), or nothing.
mod_of() {
  local d; d="$(dirname "$1")"
  while :; do
    case "/$d/" in */vendor/*|*/testdata/*) ;; *) [ ! -f "$d/go.mod" ] || { echo "$d"; return; } ;; esac
    [ "$d" != . ] || return 0; d="$(dirname "$d")"
  done
}
# go_modules: the modules the gate judges: the root one, each one the change touches, and each one
# that builds from this checkout against one whose Go code the change touches (with_users). A nested go.mod is a module of
# its own that `./...` from the root skips. With nothing changed, or no base, every module.
go_modules() {
  local f ts
  [ -n "$base" ] && [ "$untouched" != 1 ] || { git ls-files -co --exclude-standard -- go.mod '*/go.mod' | while IFS= read -r f; do mod_of "$f"; done | sort -u; return; }
  ts="$(touched)"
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
in_mod() { echo "-- module $1"; }
# pkgs_of <module>: the changed packages of <module>, as ./dir patterns.
pkgs_of() {
  local f
  changed '*.go' ':!vendor/' | while IFS= read -r f; do
    [ "$(mod_of "$f")" = "$1" ] || continue
    f="$(dirname "$f")"; [ "$1" = . ] || f="${f#"$1"/}"; [ "$f" != "$1" ] || f=.
    if [ "$f" = . ]; then echo .; else echo "./$f"; fi
  done | sort -u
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
# base_tree: the base commit checked out in $tmp/base, made once: a git checkout (a --shared clone
# reads this repo's objects and writes nothing to it), so a check that runs git (git diff, git
# ls-files) sees the base as it sees the change. Where git cannot clone (a shallow checkout), a
# plain copy through a scratch index.
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  rm -rf "$tmp/b"
  if ! { git clone -q --shared --no-checkout "$(git rev-parse --show-toplevel)" "$tmp/b" \
         && git -C "$tmp/b" checkout -q --detach "$base"; } >/dev/null 2>&1; then
    rm -rf "$tmp/b"
    GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" || return 1
  fi
  mirror_into "$tmp/b"
  mv "$tmp/b" "$tmp/base"
}
# was_red <module> <command...>: the command fails in <module> on the base too, so its failure is
# old, not this change's. A clean checkout of the base is the base: no second run.
was_red() {
  local m="$1"; shift
  [ -n "$base" ] || return 1
  ! is_base || return 0
  base_tree && [ -f "$tmp/base/$m/go.mod" ] || return 1   # a module new with the change was not red
  ! (cd "$tmp/base/$m" && "$@") >/dev/null 2>&1
}
# judged <module> <command...>: a whole-module check; a failure fails the gate only when the base passes it.
judged() {
  local m="$1" st=0; shift
  (cd "$m" && "$@") || st=$?
  [ "$st" != 0 ] || return 0
  if was_red "$m" "$@"; then note "OLD FAILURE, NOT JUDGED: '$*' in module $m fails on the base too. Fix it in its own ticket."; return 0; fi
  [ -z "$base" ] || echo "'$*' in module $m passes on the base and fails with this change"; return "$st"
}
# compared <module> <command...>: a whole-module check that fails the gate when its output has
# lines the base's lacks (line numbers aside), or when only the base passes it.
compared() {
  local m="$1" st=0 wst=0 new; shift
  (cd "$m" && "$@") > "$tmp/now" 2>&1 || st=$?
  cat "$tmp/now"; [ "$st" != 0 ] || return 0
  if [ -n "$base" ] && is_base; then note "OLD FAILURE, NOT JUDGED: '$*' in module $m fails on the base. Fix it in its own ticket."; return 0; fi
  : > "$tmp/was"   # no base, or a module new with the change: every line is new
  if [ -n "$base" ] && base_tree && [ -f "$tmp/base/$m/go.mod" ]; then
    (cd "$tmp/base/$m" && "$@") 2>&1 | sed "s#$tmp/base#$PWD#g" > "$tmp/was" || wst=$?
  fi
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new since the base ('$*' in module $m):"; echo "$new"; return 1; fi
  [ "$wst" != 0 ] || { echo "'$*' in module $m passes on the base and fails with this change"; return 1; }
  note "OLD FAILURE, NOT JUDGED: '$*' in module $m fails on the base too, with nothing new. Fix it in its own ticket."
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
# go_test <module> <json file> <go test args...>: go test -json in <module>, shown as plain go test
# output; fails when go test fails, and when any test or package failed though it exited 0 (a
# TestMain that calls os.Exit(0) after m.Run prints "--- FAIL" and then "ok pkg").
# A failure that may be a flaky test (not a build failure, not a race the detector reported, not a
# TestMain hiding failures) is rerun, twice at most: if a rerun passes, the gate passes with a
# TP-NOTE naming what failed, for the reviewer to judge. Passing packages come from go's test cache.
GO_TEST_RERUNS="${GO_TEST_RERUNS:-2}"
go_test() {
  local m="$1" out="$2" st f n=0 first=""; shift 2
  GO_TEST_RACE=""; case " $* " in *" -race "*) GO_TEST_RACE=-race ;; esac   # built_tests builds as this run did
  while :; do
    set +e; (cd "$m" && go test -json "$@") | tee "$out" | gotest_text; st="${PIPESTATUS[0]}"; set -e
    f="$(grep -F '"Action":"fail"' "$out" | sed -e 's/.*"Package":"\([^"]*\)".*"Test":"\([^"]*\)".*/\1 \2/' \
         -e 's/.*"Package":"\([^"]*\)".*/\1/' | sort -u || true)"
    if [ "$st" = 0 ] && [ -z "$f" ]; then
      [ "$n" = 0 ] || note "FLAKY, PASSED ON RERUN $n: go test in module $m failed first ($(printf '%s\n' "$first" | head -5 | paste -sd, - | sed 's/,/, /g')), then passed. Check that the change did not cause it."
      return 0
    fi
    if [ "$st" = 0 ]; then
      echo "go test exited 0 in module $m, yet these tests or packages failed (a TestMain that exits 0 after m.Run hides failures):"
      printf '%s\n' "$f" | head -20 | sed 's/^/  /'; return 1
    fi
    if [ "$n" -ge "$GO_TEST_RERUNS" ] || grep -qE '\[(build|setup) failed\]|WARNING: DATA RACE' "$out"; then
      echo "go test failed in module $m"; return "$st"
    fi
    [ "$n" != 0 ] || first="${f:-module $m}"
    n=$((n + 1)); echo "go test failed in module $m; rerun $n of $GO_TEST_RERUNS, to tell a flaky test from a real failure"
  done
}
# ran_tests <import path>: the top-level tests `go test -json` on stdin started in that package.
ran_tests() { grep -F '"Action":"run"' | grep -F "\"Package\":\"$1\"," | sed -n 's/.*"Test":"\([^"/]*\)".*/\1/p' | sort -u; }
# test_names <file>...: the Test functions the files define (func TestXxx(t *testing.T)).
test_names() {
  [ $# = 0 ] || grep -hoE '^func Test[A-Za-z0-9_]*\([A-Za-z0-9_]+ \*testing\.T\)' "$@" 2>/dev/null \
    | sed 's/^func //; s/(.*//' | grep -v '^Test[a-z]' | sort -u || true
}
# built_tests <module dir> <./pkg>: the Test functions of the package's test files that this build compiles
# (with -race when the run had it: a test file tagged !race is not owed by a race run).
GO_TEST_RACE=""
built_tests() {
  local fs=() f
  while IFS= read -r f; do [ -z "$f" ] || fs+=("$f"); done <<< "$(cd "$1" && go list -e ${GO_TEST_RACE:+"$GO_TEST_RACE"} \
    -f '{{range .TestGoFiles}}{{$.Dir}}/{{.}}{{"\n"}}{{end}}{{range .XTestGoFiles}}{{$.Dir}}/{{.}}{{"\n"}}{{end}}' "$2" 2>/dev/null)"
  test_names ${fs[@]+"${fs[@]}"}
}
# test_pkgs_of <module>: the packages of <module> (./dir patterns) whose test files the change
# added, edited or deleted, that still exist.
test_pkgs_of() {
  local f
  touched | grep '_test\.go$' | while IFS= read -r f; do
    [ "$(mod_of "$f")" = "$1" ] || continue
    f="$(dirname "$f")"; [ -d "$f" ] || continue; [ "$1" = . ] || f="${f#"$1"/}"; [ "$f" != "$1" ] || f=.
    if [ "$f" = . ]; then echo .; else echo "./$f"; fi
  done | sort -u
}
# hidden_tests <module> <go test -json output>: in each package whose test files the change touched,
# the tests its test files define (for this build, on the base or with the change) that the change
# still has must have run: a TestMain that skips m.Run, or a build tag, passes with none run
# ("ok pkg 1.0s"). Tests that did not run on the base either are old, not judged.
hidden_tests() {
  local m="$1" json="$2" p ip want miss old n bad=0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    ip="$(cd "$m" && go list -e -f '{{.ImportPath}}' "$p" 2>/dev/null || true)"; [ -n "$ip" ] || continue
    want="$( { built_tests "$m" "$p"; [ -z "$base" ] || ! base_tree || [ ! -d "$tmp/base/$m/$p" ] || built_tests "$tmp/base/$m" "$p"; } | sort -u)"
    want="$(comm -12 <(printf '%s\n' "$want") <(test_names "$m/$p"/*_test.go))"   # deleted tests are not owed
    miss="$(comm -23 <(printf '%s\n' "$want") <(ran_tests "$ip" < "$json") | grep . || true)"
    [ -n "$miss" ] || continue
    old=""
    if [ -n "$base" ] && base_tree && [ -d "$tmp/base/$m/$p" ]; then   # did they run on the base?
      (cd "$tmp/base/$m" && go test -json -count=1 ${GO_TEST_RACE:+"$GO_TEST_RACE"} -run "^($(paste -sd'|' - <<< "$miss"))\$" "$p") > "$tmp/base-tests.json" 2>/dev/null || true
      old="$(comm -12 <(printf '%s\n' "$miss") <(built_tests "$tmp/base/$m" "$p") | comm -23 - <(ran_tests "$ip" < "$tmp/base-tests.json") | grep . || true)"
      miss="$(comm -23 <(printf '%s\n' "$miss") <(printf '%s\n' "$old") | grep . || true)"
    fi
    [ -z "$old" ] || note "tests in $ip that did not run on the base either (not judged): $(tr '\n' ' ' <<< "$old")"
    [ -n "$miss" ] || continue
    n="$(grep -c . <<< "$miss")"; bad=1
    echo "$n test(s) in $ip did not run, though its test files define them: $(tr '\n' ' ' <<< "$miss" | cut -c1-300)"
    echo "  'go test' passed without running them: a TestMain that does not call m.Run, or a build tag, may hide them."
  done <<< "$(test_pkgs_of "$m")"
  return "$bad"
}
lint_flags=(--max-issues-per-linter=0 --max-same-issues=0 --output.text.print-issued-lines=false --output.text.colors=false --show-stats=false)
# unused_new <module>: code the change left unused anywhere in the packages it touched. Issues on
# lines the change did not edit (a helper whose last caller it removed) escape --new-from-rev.
unused_new() {
  local m="$1" ps=() p
  while IFS= read -r p; do [ -z "$p" ] || ps+=("$p"); done <<< "$(pkgs_of "$m")"
  [ "${#ps[@]}" != 0 ] || return 0
  # shellcheck disable=SC2329  # run through compared
  unused() { local q=(); for p in "$@"; do [ ! -d "$p" ] || q+=("$p"); done   # the base may lack a new package
    [ "${#q[@]}" = 0 ] || golangci-lint run --enable-only=unused --path-mode=abs "${lint_flags[@]}" "${q[@]}"; }
  compared "$m" unused "${ps[@]}"
}
# lint_report: with nothing changed, lint judges nothing: count the whole repo's issues instead.
lint_report() {
  local m n=0 st f
  f="$(git ls-files -- '*.go' ':!vendor/' | while IFS= read -r g; do [ ! -f "$g" ] || gofmt -s -l "$g"; done | grep -c . || true)"
  for m in "${mods[@]}"; do
    st=0; (cd "$m" && golangci-lint run "${lint_flags[@]}" ./...) > "$tmp/report" 2>&1 || st=$?
    if [ "$st" -gt 1 ]; then cat "$tmp/report"; note "golangci-lint could not run in module $m (exit $st): its issues were not counted"; fi
    n=$(( n + $(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/report" || true) ))
  done
  note "nothing changed since the base, so lint and format judged nothing: the repo has $n golangci-lint issue(s) and $f file(s) not gofmt -s clean (counted, not judged)"
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint and format judge the whole repo, old issues included"
# Nothing changed since the base (--gate-only on a clean tree): lint has nothing to judge. Read
# before any step, as steps may add files (coverage.out).
untouched=0; [ -z "$base" ] || [ -n "$(touched)" ] || untouched=1

# has_go <module>: the module holds Go files of its own (zap's assets/ holds none: go test fails there).
has_go() { local f; [ -n "$(git ls-files -co --exclude-standard -- "$1/*.go" | while IFS= read -r f; do [ "$(mod_of "$f")" != "$1" ] || { echo y; break; }; done)" ]; }
mods=(); empty=" "
while IFS= read -r m; do
  [ -n "$m" ] || continue
  if has_go "$m"; then mods+=("$m"); else empty="$empty$m "; echo "module $m has no Go files of its own: nothing to build or test there"; fi
done <<< "$(go_modules)"
[ "${#mods[@]}" != 0 ] || { echo "no go.mod at the root or near the changed files: nothing to build"; exit 1; }
echo "Go modules judged: ${mods[*]}"
others=""
while IFS= read -r f; do
  m="$(mod_of "$f")"; case " ${mods[*]} $others$empty" in *" $m "*) ;; *) has_go "$m" && others="$others $m" ;; esac
done <<< "$(git ls-files -co --exclude-standard -- go.mod '*/go.mod')"
# Named in the PR: a module left out is one nobody checked against this change.
[ -z "${others# }" ] || note "Go modules not judged (the change does not touch them, and they do not build against one it touches):$others"

step "go mod tidy (no diff)"
for m in "${mods[@]}"; do in_mod "$m"; judged "$m" go mod tidy -diff; done

step "go vet (whole modules: findings new since the base)"
for m in "${mods[@]}"; do in_mod "$m"; compared "$m" go vet ./...; done

if [ "$untouched" = 1 ]; then
  step "lint report (nothing changed since the base: counted, not judged)"
  lint_report
else
  step "gofmt (changed files)"
  gofmt_new

  step "golangci-lint (issues new since the base)"
  # `|| exit`: bash 3.2 (macOS, a pre-push hook) ignores set -e for a failed (cd && cmd)
  for m in "${mods[@]}"; do in_mod "$m"; (cd "$m" && golangci-lint run ${base:+--new-from-rev="$base"} ./...) || exit 1; done

  step "unused code in the changed packages (whole packages, new since the base)"
  for m in "${mods[@]}"; do in_mod "$m"; unused_new "$m"; done
fi

step "go build"
for m in "${mods[@]}"; do in_mod "$m"; (cd "$m" && go build ./...) || exit 1; done

step "go test -race with coverage (each module >= ${COVERAGE_MIN}%; the tests of touched test files must run)"
i=0
for m in "${mods[@]}"; do
  in_mod "$m"; i=$((i + 1))
  cov="$PWD/coverage.out"; [ "$m" = . ] || cov="$tmp/coverage-$i.out"   # the root's stays where it was
  # -json: which tests ran (hidden_tests); shown as plain go test output.
  go_test "$m" "$tmp/test.json" -race -covermode=atomic -coverprofile="$cov" ./... || exit $?
  hidden_tests "$m" "$tmp/test.json" || exit 1
  total="$(cd "$m" && go tool cover -func="$cov" | awk '/^total:/ {sub("%","",$3); print $3}')"
  echo "total coverage in module $m: ${total}%"
  awk -v t="$total" -v m="$COVERAGE_MIN" 'BEGIN { exit !(t >= m) }' \
    || { echo "coverage ${total}% in module $m is below ${COVERAGE_MIN}%"; exit 1; }
done

step "ADVISORY: govulncheck (reports vulnerabilities, never fails the gate)"
# An advisory step never decides the gate, even when it cannot run (no network to vuln.go.dev,
# a proxy refusing it): it says so loudly instead, and the PR body carries the gate log's last lines.
gobin="$(go env GOBIN)"; vst=0
go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
for m in "${mods[@]}"; do [ "$vst" -ne 0 ] || (cd "$m" && "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./...) || vst=$?; done
case "$vst" in
  0) ;;
  3) note "ADVISORY: govulncheck found vulnerabilities (in the gate log); the gate goes on. Fix them in their own ticket." ;;
  *) note "ADVISORY NOT RUN: govulncheck could not run (exit $vst); the gate goes on without it." ;;
esac

# Integration tests, if the repo has them: set INTEGRATION_CMD below, e.g. "make verify".
INTEGRATION_CMD="${INTEGRATION_CMD:-}"
if [ -n "$INTEGRATION_CMD" ] && [ "${SKIP_INTEGRATION:-0}" != 1 ]; then
  step "integration tests ($INTEGRATION_CMD)"
  $INTEGRATION_CMD
fi

echo; echo "ALL CHECKS PASSED"
