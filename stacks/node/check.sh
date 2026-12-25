#!/usr/bin/env bash
# The one gate, for a Node repo (JavaScript or TypeScript). The agent runs it before it finishes;
# the runner runs it before opening a PR. Uses the repo's own package.json scripts. Uses no
# secrets: tests that need keys belong in scripts/check-live.sh, which runs only after review.
# Lint and types judge only what the change adds: issues the base already had are not the
# change's to fix (an agent made to fix them rewrites code nobody asked it to touch).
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
cd -P "$(dirname "$0")/.."   # point this at the package folder in a monorepo; -P: tools report real paths (macOS /tmp, /var)
# A name git prints is read as a path here: quoted past ASCII (core.quotePath, git's default and the
# runner's), it names no file, and lint and the test checks would skip it. -c beats GIT_CONFIG_*.
git() { env git -c core.quotePath=false "$@"; }   # env, not command: bash 3.2 exits on a failed `command` its caller tests

# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, lint judges the whole repo.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify refs/remotes/origin/HEAD >/dev/null && echo refs/remotes/origin/HEAD || echo refs/remotes/origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
note() { echo "TP-NOTE: $*"; }   # a check skipped or downgraded: the runner copies these lines into the PR's top warning
# has_script <name> [package.json]: the file (default the change's) has that script.
has_script() { node -e "process.exit((JSON.parse(require('fs').readFileSync(process.argv[2], 'utf8')).scripts||{})[process.argv[1]] ? 0 : 1)" "$1" "${2:-package.json}"; }
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
# new_issues <base issues> <issues now>: the lines now that the base did not have, matched without
# line numbers ("path:12:3: " and "line 12"), so moved code is not new and a second copy is.
new_issues() {
  awk 'function key(s) { sub(/:[0-9]+(:[0-9]+)?: /, ": ", s); gsub(/line [0-9]+/, "line N", s); return s }
       FILENAME == ARGV[1] { n[key($0)]++; next } { if (n[key($0)]-- > 0) next; print }' "$1" "$2"
}
# ts_errors: the TypeScript errors in a typecheck's output, as "path: error TSnnnn: message" (no
# line or column, plain or --pretty); with none, every other non-blank line.
ts_errors() {
  awk '{ gsub(/\033\[[0-9;]*[A-Za-z]/, "") } /error TS[0-9]+:/ { ts = 1 } { l[NR] = $0 }
       END { for (i = 1; i <= NR; i++) { s = l[i]
         if (ts && s !~ /error TS[0-9]+:/) continue; if (s ~ /^[ \t]*$/) continue
         sub(/\([0-9]+,[0-9]+\): /, ": ", s); sub(/:[0-9]+:[0-9]+ - /, ": ", s); print s } }'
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
# base_tree: the base commit checked out in $tmp/base (node_modules linked in), made once: a git
# checkout (a --shared clone reads this repo's objects and writes nothing to it), so a script that
# runs git sees the base as it sees the change. Where git cannot clone (a shallow checkout), a
# plain copy through a scratch index.
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  rm -rf "$tmp/b"
  if ! { git clone -q --shared --no-checkout "$(git rev-parse --show-toplevel)" "$tmp/b" \
         && git -C "$tmp/b" checkout -q --detach "$base"; } >/dev/null 2>&1; then
    rm -rf "$tmp/b"
    GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" || return 1
  fi
  mirror_into "$tmp/b" node_modules
  mv "$tmp/b" "$tmp/base"
}
# snapshot <dir>: the tree a commit of <dir> would hold (git add -A, through a scratch index).
snapshot() { rm -f "$tmp/snap.index"; GIT_INDEX_FILE="$tmp/snap.index" git -C "$1" add -A . && GIT_INDEX_FILE="$tmp/snap.index" git -C "$1" write-tree; }
# format_script: the repo's format check, as the base's package.json ($pkg) names it: a script that
# only checks (format:check and the like, or one that runs prettier --check), else the format
# script, which may write.
format_script() {
  node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).scripts || {}
    const checks = ["format:check", "check:format", "check-format", "format-check", "fmt:check", "check:fmt", "lint:format", "prettier:check", "prettier-check"]
    let n = checks.find(k => s[k])
    n = n || Object.keys(s).find(k => /format|fmt|prettier|style/i.test(k) && /\bprettier\b[^&|;]*(--check|--list-different|\s-[cl]\b)/.test(s[k]))
    n = n || ["format", "fmt", "prettier"].find(k => s[k])
    if (n) console.log(n)' "$pkg"
}
# format_run <dir> <script>: run the format script in <dir>; the files it rewrote go to
# $tmp/fmt-files and are put back as they were (the gate judges the change as it is). Fails when
# the script fails or rewrites a file.
format_run() {
  local d="$1" sc="$2" t1 t2 st=0 s f
  : > "$tmp/fmt-files"
  t1="$(snapshot "$d" 2>/dev/null)" || t1=""   # a base copy with no git: the exit status alone
  (cd "$d" && $pm run "$sc") || st=$?
  if [ -n "$t1" ] && t2="$(snapshot "$d")"; then
    git -C "$d" diff --no-renames --name-status "$t1" "$t2" > "$tmp/fmt-diff"
    while IFS=$'\t' read -r s f; do
      echo "$f" >> "$tmp/fmt-files"
      if [ "$s" = A ]; then rm -f "$d/$f"; else git -C "$d" cat-file blob "$t1:$f" > "$d/$f"; fi
    done < "$tmp/fmt-diff"
  fi
  [ "$st" = 0 ] && [ ! -s "$tmp/fmt-files" ]
}
is_base() { [ "$(git rev-parse HEAD)" = "$base" ] && [ -z "$(git status --porcelain)" ]; }
# was_red <command...>: the command fails on the base too, so its failure is old, not this
# change's. A clean checkout of the base is the base: no second run.
was_red() {
  [ -n "$base" ] || return 1
  ! is_base || return 0
  base_tree || return 1
  ! (cd "$tmp/base" && "$@") >/dev/null 2>&1
}
# typecheck_new <command...>: the command (a typecheck) failed: fail the gate when it passes on the
# base or when its errors include one the base lacks (line numbers aside, so moved code is not new).
typecheck_new() {
  local wst=0 new
  [ -n "$base" ] || return 1
  if is_base; then note "OLD FAILURE, NOT JUDGED: typecheck fails on the base. Fix it in its own ticket."; return 0; fi
  base_tree || return 1
  (cd "$tmp/base" && "$@") 2>&1 | sed "s#$tmp/base#$PWD#g" > "$tmp/tc-was" || wst=$?
  [ "$wst" != 0 ] || { echo "typecheck passes on the base and fails with this change"; return 1; }
  new="$(new_issues <(ts_errors < "$tmp/tc-was") <(ts_errors < "$tmp/tc-now"))"
  if [ -n "$new" ]; then echo; echo "typecheck errors new with this change (the base has the others):"; echo "$new"; return 1; fi
  note "OLD FAILURE, NOT JUDGED: typecheck fails on the base too; its errors were compared with the base's: none new. Fix it in its own ticket."
}
# eslint_new: ESLint errors in the changed files that the base did not have. 0 when there are none.
eslint_lines() {  # ESLint's JSON on stdin as "path:line:col: rule message", errors only
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const r of JSON.parse(s||"[]"))for(const m of r.messages)
    if(m.severity===2)console.log(require("path").relative(process.cwd(),r.filePath)+":"+(m.line||0)+":"+(m.column||0)+": "+(m.ruleId||"error")+" "+m.message)})'
}
eslint_new() {
  local files f fs=() est=0 new
  files="$(changed '*.js' '*.jsx' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.mts' '*.cts')"
  [ -n "$files" ] || { echo "no JavaScript or TypeScript files changed"; return 0; }
  while IFS= read -r f; do fs+=("$f"); done <<< "$files"
  node_modules/.bin/eslint --format json "${fs[@]}" > "$tmp/now.json" || est=$?
  [ "$est" -le 1 ] || { cat "$tmp/now.json"; echo "eslint could not run (exit $est)"; return 1; }
  eslint_lines < "$tmp/now.json" > "$tmp/now"; : > "$tmp/was"
  for f in "${fs[@]}"; do
    at_base "$f" | node_modules/.bin/eslint --format json --stdin --stdin-filename "$f" 2>/dev/null | eslint_lines >> "$tmp/was" || true
  done
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new ESLint errors:"; echo "$new"; return 1; fi
  echo "no new ESLint errors in the changed files"
}
# node_version_note: the Node the repo asks for (.nvmrc, .node-version, engines.node) when this
# box's Node is not it, as one line, or nothing: the gate runs one Node, the box's.
node_version_note() {
  # shellcheck disable=SC2016  # JavaScript
  node -e 'const fs = require("fs"), have = process.versions.node.split(".").map(Number)
    const lts = { argon: 4, boron: 6, carbon: 8, dubnium: 10, erbium: 12, fermium: 14, gallium: 16, hydrogen: 18, iron: 20, jod: 22, krypton: 24 }
    const cmp = (a, b) => (a[0] - b[0]) || (a[1] - b[1]) || (a[2] - b[2])
    const bump = (v, i) => v.map((x, j) => j < i ? x : j === i ? x + 1 : 0)
    function holds(c) {   // one comparator (>=18, ^20.1, 22.x, ~1.2) against the box: one we cannot read holds
      const m = /^(\^|~|>=|<=|>|<|=)?\s*v?(\d+|[x*])(?:\.(\d+|[x*]))?(?:\.(\d+|[x*]))?$/i.exec(c)
      if (!m) return true
      const p = [m[2], m[3], m[4]], n = p.findIndex(x => x === undefined || /[x*]/i.test(x)), set = n < 0 ? 3 : n
      const lo = p.map((x, i) => i < set ? +x : 0), up = set ? bump(lo, set - 1) : [Infinity, 0, 0]
      switch (m[1] || "=") {
        case ">=": return cmp(have, lo) >= 0
        case ">": return set === 3 ? cmp(have, lo) > 0 : cmp(have, up) >= 0
        case "<": return cmp(have, lo) < 0
        case "<=": return set === 3 ? cmp(have, lo) <= 0 : cmp(have, up) < 0
        case "~": return cmp(have, lo) >= 0 && cmp(have, bump(lo, set >= 2 ? 1 : 0)) < 0
        case "^": { const i = lo.findIndex((x, j) => j < set && x); return cmp(have, lo) >= 0 && cmp(have, bump(lo, i < 0 ? Math.max(set - 1, 0) : i)) < 0 }
        default: return set === 3 ? cmp(have, lo) === 0 : cmp(have, lo) >= 0 && cmp(have, up) < 0
      }
    }
    const meets = r => r.split("||").some(part => part.trim().replace(/^(\S+)\s+-\s+(\S+)$/, ">=$1 <=$2")
      .replace(/(>=|<=|>|<|=|\^|~)\s+/g, "$1").split(/\s+/).filter(Boolean).every(holds))
    const asks = []
    for (const f of [".nvmrc", ".node-version"]) {
      let v; try { v = fs.readFileSync(f, "utf8").split("\n")[0].trim() } catch (e) { continue }
      const m = /^v?(\d+)/.exec(v), name = /^lts\/([a-z]+)$/i.exec(v), major = m ? +m[1] : name && lts[name[1].toLowerCase()]
      if (major && major !== have[0]) asks.push(v + " (" + f + ")")
    }
    const range = String((require("./package.json").engines || {}).node || "").trim()
    if (range && !meets(range)) asks.push(range + " (package.json engines.node)")
    if (asks.length) console.log("the gate ran Node " + process.versions.node + ", the repo asks for " + asks.join(" and ") + ": that Node was not tested")'
}
# script_edits <kind> <script>...: of the scripts the base's package.json has, those the change edits
# or removes, or gives a pre or post script the base lacks (it runs first: it could swap the tool),
# one "<kind> <name>" a line.
script_edits() {
  node -e 'const fs = require("fs"), rd = f => { try { return JSON.parse(fs.readFileSync(f, "utf8")).scripts || {} } catch (e) { return {} } }
    const b = rd(process.argv[1]), n = rd("package.json"), kind = process.argv[2]
    for (const s of process.argv.slice(3)) if (s in b) for (const k of [s, "pre" + s, "post" + s]) if (b[k] !== n[k]) console.log(kind + " " + k)' "$pkg" "$@"
}
# test_cmd: the test command the base's test script runs (its part of a `a && b` chain), one word a
# line: for vitest or jest, the tool, its environment (env:NAME=value), then its arguments; for
# `node --test` or mocha, "node" or "mocha" then "sh:" and that part as shell text, its own reporter
# options taken out and the gate's reporter put after the command word ($TP_REP, which writes
# $TP_TEST_REPORT); then, when the script runs something before it, "pre:" and that text; nothing
# for another runner (a wrapper script, tsx --test, ava).
test_cmd() {
  # shellcheck disable=SC2016  # JavaScript, and $TP_REP for the shell that runs the part
  node -e 'const s = (JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).scripts || {}).test || ""
    const name = x => x.replace(/^.*\//, ""), bits = s.split(/(&&|\|\||;|\|)/)
    for (let i = 0; i < bits.length; i += 2) {
      const part = bits[i], pre = bits.slice(0, Math.max(i - 1, 0)).join("").trim()   // what runs before it
      const w = part.trim().split(/\s+/).filter(Boolean).map(x => x.replace(/^(["\x27])(.*)\1$/, "$2")), env = []
      if (w.some(x => name(x) === "node") && w.includes("--test")) {
        console.log("node\nsh:" + part.replace(/(^|\s)--test-reporter(-destination)?(=\S+|\s+\S+)/g, "")
          .replace(/(^|\s)((\S*\/)?node)(?=\s|$)/, "$1$2 --test-reporter=\"$TP_REP\" --test-reporter-destination=\"$TP_TEST_REPORT\"").trim() + (pre ? "\npre:" + pre : "")); break
      }
      if (w.some(x => ["mocha", "_mocha"].includes(name(x)))) {
        console.log("mocha\nsh:" + part.replace(/(^|\s)(--reporter-options?|--reporter|-R|-O)(=\S+|\s+\S+)/g, "")
          .replace(/(^|\s)((\S*\/)?_?mocha)(?=\s|$)/, "$1$2 --reporter \"$TP_REP\"").trim() + (pre ? "\npre:" + pre : "")); break
      }
      while (w.length && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(w[0]) || ["npx", "cross-env", "exec", "pnpm", "yarn", "--"].includes(w[0])))
        { const x = w.shift(); if (x.includes("=")) env.push("env:" + x) }
      if (w[0] !== "vitest" && w[0] !== "jest") continue
      const tool = w.shift(), args = w.filter(a => !/^--watch(All)?(=.*)?$/.test(a))
      if (tool === "vitest" && !["run", "related"].includes(args[0])) { if (["watch", "dev"].includes(args[0])) args.shift(); args.unshift("run") }
      console.log([tool, ...env, ...args, ...(pre ? ["pre:" + pre] : [])].join("\n")); break
    }' "$pkg"
}
# The gate's reporters for node:test and mocha: each writes what vitest and jest write with a JSON
# report (testResults: a file's name and its tests' fullName, ancestorTitles, title and status).
# node:test reports in order, a test after its subtests: a test's open subtests take its name as an
# ancestor; a suite (describe) or a test with subtests is not itself a test, as under jest.
reporters() {
  cat > "$tmp/tp-reporter.mjs" <<'JS'
import { fileURLToPath } from "node:url"
export default async function* (source) {
  const files = new Map()
  for await (const e of source) {
    if (e.type !== "test:pass" && e.type !== "test:fail") continue
    const d = e.data, f = String(d.file || "").startsWith("file:") ? fileURLToPath(d.file) : String(d.file || "")
    if (!files.has(f)) files.set(f, [])
    const l = files.get(f), kids = []
    while (l.length && l[l.length - 1].nesting > d.nesting) kids.unshift(l.pop())
    for (const k of kids) { k.ancestorTitles.unshift(d.name); k.nesting = d.nesting }
    l.push(...kids)
    // a file that gave no test result (a hook that calls process.exit) is reported as one test, the file
    const whole = !kids.length && d.nesting === 0 && f && (d.name === f || f.endsWith("/" + d.name))
    if (!kids.length && !(d.details && d.details.type === "suite"))
      l.push({ nesting: d.nesting, ancestorTitles: [], title: whole ? "(the file)" : d.name, status: d.todo ? "todo" : d.skip ? "skipped" : e.type === "test:fail" ? "failed" : "passed" })
  }
  yield JSON.stringify({ testResults: [...files].map(([name, l]) => ({ name, status: l.some(a => a.status === "failed") ? "failed" : "passed",
    assertionResults: l.map(a => ({ fullName: [...a.ancestorTitles, a.title].join(" "), ancestorTitles: a.ancestorTitles, title: a.title, status: a.status })) })) }) + "\n"
}
JS
  cat > "$tmp/tp-reporter.cjs" <<'JS'
module.exports = function (runner) {
  const files = new Map()
  const add = (t, status) => { const f = t.file || ""; if (!files.has(f)) files.set(f, [])
    files.get(f).push({ fullName: typeof t.fullTitle === "function" ? t.fullTitle() : t.title, title: t.title, status }) }
  runner.on("pass", t => add(t, "passed")); runner.on("fail", t => add(t, "failed")); runner.on("pending", t => add(t, "skipped"))
  const write = () => require("fs").writeFileSync(process.env.TP_TEST_REPORT, JSON.stringify({ testResults: [...files].map(([name, l]) =>
    ({ name, status: l.some(a => a.status === "failed") ? "failed" : "passed", assertionResults: l })) }))
  runner.once("end", write); process.once("exit", write)   // exit: a hook that calls process.exit(0) ends the run before "end"
}
JS
}
# base_prep <commands>: in the base copy, what ran here before the tests, the base's own: the
# install's prepare, the build, the pretest, and the test script's <commands> before its test command
# (generated files, a dist/ the tests read). Without them the base's run can fail or run few tests,
# and the change has nothing to lose. Each step that fails is one line of $tmp/base-prep.
base_prep() {
  local s; : > "$tmp/base-prep"
  for s in prepare build pretest; do
    has_script "$s" "$tmp/base/package.json" || continue
    (cd "$tmp/base" && $pm run "$s") >> "$tmp/base-prep.log" 2>&1 || echo "$pm run $s" >> "$tmp/base-prep"
  done
  [ -z "$1" ] || (cd "$tmp/base" && PATH="$PWD/node_modules/.bin:$PATH" sh -c "$1") >> "$tmp/base-prep.log" 2>&1 || echo "$1" >> "$tmp/base-prep"
}
# test_report <dir> <json file> [prep]: the base's test command (test_cmd) run in <dir> with a JSON
# report of each test's outcome, its own exit status aside; with prep, base_prep first (the base copy).
test_report() {
  local d="$1" out="$2" tool l cmd="" pre="" envs=() args=()
  while IFS= read -r l; do
    if [ -z "${tool:-}" ]; then tool="$l"; else case "$l" in env:*) envs+=("${l#env:}") ;; sh:*) cmd="${l#sh:}" ;; pre:*) pre="${l#pre:}" ;; *) args+=("$l") ;; esac; fi
  done <<< "$(test_cmd)"
  rm -f "$out"
  [ -z "${3:-}" ] || base_prep "$pre"
  case "$tool" in
    vitest) args+=(--reporter=json "--outputFile=$out") ;; jest) args+=(--ci --json "--outputFile=$out") ;;
    node) reporters; (cd "$d" && PATH="$PWD/node_modules/.bin:$PATH" TP_REP="$tmp/tp-reporter.mjs" TP_TEST_REPORT="$out" sh -c "$cmd") > "$out.log" 2>&1 || true; return ;;
    mocha) reporters; (cd "$d" && PATH="$PWD/node_modules/.bin:$PATH" TP_REP="$tmp/tp-reporter.cjs" TP_TEST_REPORT="$out" sh -c "$cmd") > "$out.log" 2>&1 || true; return ;;
  esac
  (cd "$d" && env ${envs[@]+"${envs[@]}"} "node_modules/.bin/$tool" ${args[@]+"${args[@]}"}) > "$out.log" 2>&1 || true
}
# tests_lost <base json> <json> <base dir> <changed files> <runner> [<base prep fails> <test data>]: the
# tests that pass on the base and, with this change, fail, are skipped (skip, todo), or did not run at all
# though their file is still there with their title in it (any callee's quoted first argument: an alias of
# it), or still there unedited while no test data (<test data>, one a line) changed; and the tests (or test files) that fail with this change and do not fail on the base, a new test
# included: a forced exit status 0 (process.exit(0) in a teardown) passes with them failed. One
# "<file> > <test>: <what>" a line; status 1 when there is one. Status 2: no report with this change.
# A test missing by its full name is matched by file and title under any describe (a regrouped test),
# or by its full name with dates, times, long numbers and ids masked (a title built from Date.now()).
# One whose file no longer defines its title (a quoted first argument of test or it) is renamed or
# moved when a new test in a file the change added or edited (<changed files>, one a line) ran and
# passed and matches it (the same title, or a title one contains the other's in the same file or a file
# of the same name): paired one to one, the pairing printed as a "TP-NOTE: " line; if the only match is
# skipped, it is lost. Unpaired, it is lost where a renamed copy could hide, whatever its new title: a
# changed file with no result for its title defines it, a new test in a changed file is skipped or todo,
# or a changed file defines a test new there that gave no result (the runner never runs it), unless it
# is another runner's file the run did not collect (a Playwright or Cypress spec, node:test under
# another runner; the runner is the 5th argument). Otherwise
# it was deleted, which is not owed, with a TP-NOTE that names such files (ten at most). A base run
# that ran no test, had a file fail, or failed tests that pass here gets a TP-NOTE: it compared little.
tests_lost() {
  # shellcheck disable=SC2016  # JavaScript
  node -e 'const fs = require("fs"), path = require("path")
    function read(f, root) {   // vitest and jest write the same shape
      const r = new Map(), real = p => { try { return fs.realpathSync(p) } catch (e) { return p } }; let j
      try { j = JSON.parse(fs.readFileSync(f, "utf8")) } catch (e) { return null }
      // a title that names the checkout (a fixture path) names the base copy on the base: read it as here
      const at = s => [real(root), root].reduce((x, r) => x.split(r).join(process.cwd()), String(s || ""))
      for (const t of j.testResults || []) {
        const file = path.relative(real(root), real(t.name))
        // a file that failed with no test failed (it did not load): the file itself failed
        if (t.status === "failed" && !(t.assertionResults || []).some(a => a.status === "failed"))
          r.set(file + " > (the file)", { file, title: "(the file)", status: "failed" })
        for (const a of t.assertionResults || [])   // a key is one line: a title with a newline would split a TP-NOTE
          r.set((file + " > " + at(a.fullName || [...(a.ancestorTitles || []), a.title].join(" "))).replace(/[\r\n\u2028\u2029]+/g, " ").replace(/[\x00-\x1f\x7f]/g, c => "\\x" + c.charCodeAt(0).toString(16).padStart(2, "0")), { file, title: at(a.title), status: a.status })
      }
      return r
    }
    const was = read(process.argv[1], process.argv[3]) || new Map(), now = read(process.argv[2], process.cwd())
    if (!now) process.exit(2)
    const pair = new Map(), rpair = new Map()   // a base test missing by name, and the one here with its file and title
    for (const [k, t] of was) {
      if (now.has(k)) continue
      for (const [nk, n] of now) if (!was.has(nk) && !rpair.has(nk) && n.file === t.file && n.title === t.title) { pair.set(k, nk); rpair.set(nk, k); break }
    }
    // a title that holds a date, a time, a long number or an id (new Date(), Date.now(), a port, a random
    // id) differs between the two runs: with those masked, a base test missing by name is the one here
    const mask = s => s.replace(/\d{4}-\d\d-\d\d([T ]\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[+-]\d\d:?\d\d)?)?/g, "<date>")
      .replace(/\d{1,2}:\d\d:\d\d(\.\d+)?/g, "<time>").replace(/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/gi, "<id>")
      .replace(/\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{8,}\b/gi, "<id>").replace(/\d{5,}/g, "#")
    for (const [k, t] of was) {
      if (now.has(k) || pair.has(k) || mask(k) === k) continue
      for (const [nk, n] of now) if (!was.has(nk) && !rpair.has(nk) && n.file === t.file && mask(nk) === mask(k)) {
        pair.set(k, nk); rpair.set(nk, k); console.error("matched with dates, times and ids masked: " + k + " is " + nk); break }
    }
    const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
    const defines = (f, title) => { let src = ""; try { src = fs.readFileSync(f, "utf8") } catch (e) {}
      return new RegExp("(^|[^\\w$.])[A-Za-z_$][\\w$]*(\\.[\\w$]+)*\\s*\\(\\s*([\"\\x27`])" + esc(title) + "\\3").test(src) }   // any callee: an alias of it or test
    let edited = new Set(); try { edited = new Set(fs.readFileSync(process.argv[4], "utf8").split("\n").filter(Boolean)) } catch (e) {}
    // the stand-ins: tests new here, unmatched above, in a test file the change added or edited
    const fresh = [...now].filter(([nk, n]) => !was.has(nk) && !rpair.has(nk) && edited.has(n.file)), used = new Set(), moved = new Map()
    const gone = [...was].filter(([k, t]) => t.status === "passed" && !now.has(k) && !pair.has(k) && !defines(t.file, t.title))
    const stem = f => path.basename(f).replace(/(\.(test|spec))?\.[cm]?[jt]sx?$/, ""), lc = s => s.toLowerCase()
    const like = (a, b) => lc(a).includes(lc(b)) || lc(b).includes(lc(a))
    // a stand-in must match: the same title, or a like title in the same file or one of the same name
    const real = (t, n) => n.title === t.title || ((n.file === t.file || stem(n.file) === stem(t.file)) && like(n.title, t.title))
    const score = (t, n) => (n.title === t.title ? 4 : 0) + (n.file === t.file ? 2 : 0) + (n.title.includes(t.title) || t.title.includes(n.title) ? 1 : 0)
    const titles = f => { let src = ""; try { src = fs.readFileSync(f, "utf8") } catch (e) {}
      return [...src.matchAll(/(^|[^\w$.])(test|it)(\.\w+)*\s*\(\s*([\x27"`])((?:\\.|(?!\4)[^\\])*)\4/g)].map(m => m[5]) }
    const js = [...edited].filter(f => /\.[cm]?[jt]sx?$/.test(f)), unq = s => s.replace(/\\(.)/g, "$1")
    const result = (f, title) => [...now.values()].some(n => n.file === f && n.title === title)
    // hidden <gone test>: a changed JS file that defines its title with no result for it there
    const hidden = t => js.find(f => titles(f).map(unq).includes(t.title) && !result(f, t.title))
    // where a renamed test can hide, whatever its new title: a new test the change skips (skip, todo),
    // and a test file it adds or edits with no result for a test it adds there (one the runner never runs)
    const skipped = fresh.filter(([, n]) => n.status !== "passed" && n.status !== "failed").map(([nk]) => nk)
    const named = (f, x) => { const re = new RegExp("^" + unq(x).split(/\$\{[^}]*\}/).map(esc).join(".*") + "$")   // ${} matches any text
      return [...now.values()].some(n => n.file === f && re.test(n.title)) }
    // a test file of another runner (a Playwright or Cypress spec, node:test) that gave no result: the gate
    // never runs those, so its new tests are not unrun, but a gone test could hide there: a TP-NOTE names it
    // Only an import or require that starts a line counts (not one in a comment); a .cy.* name only
    // where the repo (the base, or the change) has a Cypress config.
    const cyconf = ["cypress.json", ...["js", "ts", "mjs", "cjs", "mts", "cts"].map(x => "cypress.config." + x)]
      .some(c => fs.existsSync(c) || fs.existsSync(path.join(process.argv[3], c)))
    const fw = f => { let src = ""; try { src = fs.readFileSync(f, "utf8") } catch (e) {}
      if (/(from|require|import)\s*\(?\s*["\x27](vitest|@jest\/globals)["\x27]/.test(src)) return null
      if (process.argv[5] === "node" && /["\x27]node:test["\x27]/.test(src)) return null   // a test file of this runner
      const m = src.match(/^[ \t]*(import\b[^\n;]*?\bfrom\s*|import\s*\(?\s*|((const|let|var)\s[^=\n]*=\s*)?(await\s+)?(require|import)\s*\(\s*|\}\s*from\s*)["\x27](@playwright\/[\w-]+|playwright\/test|cypress|node:test)["\x27]/m)
      return m ? m[6] : cyconf && /\.cy\.[cm]?[jt]sx?$/.test(f) ? "cypress" : null }
    // stand <gone test>: an edited file of another runner, with no result, that holds a stand-in for it
    // (the same or a like title, or 80% of the lines of its body but the first, as the guard takes a rename):
    // the test moved where the gate does not run it, so it is unrun, not deleted.
    const lines = f => { try { return fs.readFileSync(f, "utf8").split("\n") } catch (e) { return [] } }
    const body = t => { const L = lines(path.join(process.argv[3], t.file)), out = []
      const re = new RegExp("(^|[^\\w$.])(test|it)(\\.\\w+)*\\s*\\(\\s*([\"\\x27`])" + esc(t.title) + "\\4"), i = L.findIndex(l => re.test(l))
      if (i < 0) return out
      for (let j = i, d = 0; j < L.length; j++) {
        for (const c of L[j].replace(/(["\x27`])(?:\\.|(?!\1)[^\\])*\1/g, "")) d += "({".includes(c) ? 1 : ")}".includes(c) ? -1 : 0
        const x = L[j].trim(); if (j > i && x && !/^[\]{}();,\s]*$/.test(x)) out.push(x)
        if (d <= 0) break
      }
      return out }
    const otherf = js.filter(f => ![...now.values()].some(n => n.file === f) && fw(f))
    const stand = t => { const b = body(t)
      return otherf.find(f => { const ls = new Set(lines(f).map(x => x.trim()))
        return titles(f).map(unq).some(x => x && t.title && like(x, t.title)) || (b.length && b.filter(x => ls.has(x)).length >= 0.8 * b.length) }) }
    const stood = new Map(); for (const [k, t] of gone) { const f = stand(t); if (f) stood.set(k, f) }
    const unrun = [], others = []
    for (const f of js) { const old = titles(path.join(process.argv[3], f))
      if (!titles(f).some(x => !old.includes(x) && !named(f, x))) continue
      const o = [...now.values()].some(n => n.file === f) ? null : fw(f)
      if (o) { if (![...stood.values()].includes(f)) others.push(f + " (" + o + ")") } else unrun.push(f) }
    for (const pass of [true, false]) for (const [k, t] of gone) {
      if (moved.has(k)) continue
      let best = null
      for (const [nk, n] of fresh) {   // failing ones are told below
        if (used.has(nk) || (n.status === "passed") !== pass || n.status === "failed" || !real(t, n)) continue
        if (!best || score(t, n) > score(t, best[1])) best = [nk, n]
      }
      if (best) { used.add(best[0]); moved.set(k, best) }
    }
    // a test file the change leaves as it was (no edit, and no data file edited or deleted, argv[7]) defines
    // the same tests: one of them gone (a title built from data, or an alias of it) did not run
    let data = []; try { data = fs.readFileSync(process.argv[7], "utf8").split("\n").filter(Boolean) } catch (e) {}
    const kept = t => process.argv[4] && !edited.has(t.file) && fs.existsSync(t.file) && !data.length
    // unless that file ran at least as many tests as on the base, none failing and its new titles all
    // passing: titles built at run time (a count, a duration) that differ between runs, one TP-NOTE a file
    const ran = (m, f) => [...m].filter(([, x]) => x.file === f && x.title !== "(the file)"), respun = new Map()
    for (const [k, t] of gone) if (kept(t)) respun.set(t.file, [...(respun.get(t.file) || []), k])
    for (const [f, ks] of [...respun]) { const n = ran(now, f), extra = n.filter(([nk]) => !was.has(nk) && !rpair.has(nk))
      if (n.length < ran(was, f).length || n.some(([, x]) => x.status === "failed") || extra.length < ks.length || extra.some(([, x]) => x.status !== "passed")) respun.delete(f) }
    let bad = 0; const dels = []
    for (const [k, t] of was) {
      if (t.status !== "passed") continue
      const n = now.get(k) || now.get(pair.get(k)); let what
      const gn = !n && gone.some(([g]) => g === k), hid = gn && (!moved.has(k) || moved.get(k)[1].title !== t.title) ? hidden(t) : null
      const some = (l, one, many) => l.slice(0, 3).join(", ") + (l.length > 3 ? " and " + (l.length - 3) + " more" : "") + (l.length > 1 ? many : one)
      if (hid) what = "is gone, and " + hid + ", which the change adds or edits and which looks like where it moved, gave no test result for it: the test runner does not run it there"
      else if (gn && kept(t)) { if (!respun.has(t.file)) what = "did not run (its file is still there, unedited)" }
      else if (!n && moved.has(k)) { const [nk, m] = moved.get(k)
        if (m.status === "passed") console.log("TP-NOTE: " + k + " passes on the base and is gone with this change: taken as renamed or moved to " + nk + ", new, which passes")
        else what = "is gone, and " + nk + ", new with the change, which could stand in for it, is " + m.status }
      else if (gn && stood.has(k)) what = "is gone, and " + stood.get(k) + " (" + fw(stood.get(k)) + "), which the change adds or edits and which holds a test like it (its title or most of its body), is a test file of another runner that the gate does not run: the test moved where it does not run"
      // unpaired, it counts as deleted only where no renamed copy of it could be hiding
      else if (gn && skipped.length) what = "is gone, no new passing test stands in for it by title or file name, and " + some(skipped, ", new with the change, is skipped (skip or todo)", ", new with the change, are skipped (skip or todo)") + ": a renamed test can hide behind a skip"
      else if (gn && unrun.length) what = "is gone, no new passing test stands in for it by title or file name, and " + some(unrun, ", which the change adds or edits, gives", ", which the change adds or edits, give") + " no test result for a test it adds: the test runner does not run it there, where a renamed test can hide"
      else if (gn) dels.push(k + " passes on the base and is gone with this change, and no new test stands in for it: taken as deleted"
        + (others.length ? "; " + some(others, ", which the change adds or edits, is a test file of another runner", ", which the change adds or edits, are test files of another runner") + " that the gate does not run: read it for the test" : ""))
      else if (!n) { if (defines(t.file, t.title)) what = "did not run" }
      else if (n.status === "failed") what = "fails"
      else if (n.status !== "passed") what = "is " + n.status
      if (what) { console.log(k + ": " + what); bad++ }
    }
    // one TP-NOTE a deleted test, ten at most: the rest go to the log
    for (const [f, ks] of respun) console.log("TP-NOTE: " + f + ", which the change leaves as it was, ran " + ran(now, f).length + " test(s) to the base\x27s "
      + ran(was, f).length + ", none failing, but " + ks.length + " of the base\x27s titles are not among them (such as " + ks[0] + "): taken as titles built at run time, the same tests")
    for (const d of dels.slice(0, 10)) console.log("TP-NOTE: " + d)
    if (dels.length > 10) { console.log("TP-NOTE: and " + (dels.length - 10) + " more tests that pass on the base are gone with this change, taken as deleted (named in the gate log)"); for (const d of dels.slice(10)) console.error("deleted: " + d) }
    for (const [k, n] of now) {
      const w = was.get(k) || was.get(rpair.get(k))
      if (n.status !== "failed" || (w && (w.status === "failed" || w.status === "passed"))) continue   // old, or told above
      console.log(k + ": fails" + (w ? " (it is " + w.status + " on the base)" : " (the base has no such test)")); bad++
    }
    // node:test: a test file the change adds or edits that defines tests and ran none of them
    for (const [k, n] of now) if (n.title === "(the file)" && n.status === "passed" && edited.has(n.file) && titles(n.file).length
      && ![...now.values()].some(x => x.file === n.file && x !== n)) { console.log(k + ": defines tests and gave a result for none of them (a hook that calls process.exit, or code that keeps them from running)"); bad++ }
    // The base is the yardstick: a run there that ran no test, had a file fail, or failed tests that pass
    // here (a build, a download or generated files its copy lacked) hides what this change stops running.
    const wt = [...was].filter(([, t]) => t.title !== "(the file)"), why = []
    if (!wt.length) why.push("no test ran")
    const lf = [...was.values()].filter(t => t.title === "(the file)" && t.status === "failed").length
    if (lf) why.push(lf + " test file(s) failed")
    const fx = wt.filter(([k, t]) => t.status === "failed" && ((now.get(k) || now.get(pair.get(k)) || {}).status === "passed")).length
    if (fx) why.push(fx + " test(s) failed that pass with this change")
    let prep = []; try { prep = fs.readFileSync(process.argv[6], "utf8").split("\n").filter(Boolean) } catch (e) {}
    if (why.length) console.log("TP-NOTE: which tests ran with this change was not fully compared with the base\x27s: on the base copy " + why.join(", ")
      + (prep.length ? " (there " + prep.join(", ") + " failed)" : "") + ", so tests this change stops running may not show. The base ran "
      + wt.length + " test(s), this change " + [...now.values()].filter(t => t.title !== "(the file)").length)
    process.exit(bad ? 1 : 0)' "$@"
}
# runner_hooks: a TP-NOTE for each source file (not a test file) to which the change adds a line that
# reaches into the test runner (expect.extend, vi.mock, jest.mock, VITEST, JEST_WORKER_ID): code under
# test can swap an assertion (toBe that always passes) so its own failing test passes. A reviewer reads it.
runner_hooks() {
  local f
  { git diff --name-only --relative --diff-filter=ACMR "$base" -- "${JS[@]}"; git ls-files --others --exclude-standard -- "${JS[@]}"; } | sort -u \
    | { grep -vE '(^|/)(__tests__|__mocks__|tests?)/|\.(test|spec)\.[cm]?[jt]sx?$' || true; } | while IFS= read -r f; do
      [ -f "$f" ] || continue
      if { if git ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
             git diff -U0 --no-ext-diff --no-color --no-textconv "$base" -- "$f" | awk '!/^\+\+\+ / && /^\+/'
           else cat "$f"; fi; } | grep -E 'expect\.extend|(^|[^A-Za-z0-9_$.])(vi|jest)\.(mock|doMock)\(|VITEST|JEST_WORKER_ID' >/dev/null; then
        note "$f, not a test file, adds code that reaches into the test runner (expect.extend, vi.mock or jest.mock, VITEST or JEST_WORKER_ID): it can make a failing test pass; read it"
      fi
    done
}
JS=('*.js' '*.jsx' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.mts' '*.cts')
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint judges the whole repo, old issues included"
# The base's package.json picks the checks (lint, format, typecheck), and their scripts must be the
# base's: the change's copy could make one `true`, or add a format:check that checks nothing.
pkg=package.json
if [ -n "$base" ] && at_base package.json > "$tmp/base-package.json"; then pkg="$tmp/base-package.json"; fi
if [ "$pkg" != package.json ] && ! is_base; then
  fsc="$(format_script)"
  edits="$(script_edits check lint typecheck ${fsc:+"$fsc"}; script_edits run build test)"
  if case $'\n'"$edits" in *$'\n'"check "*) true ;; *) false ;; esac; then
    echo "the change edits package.json scripts the gate checks with: $(printf '%s\n' "$edits" | sed -n 's/^check //p' | paste -sd, -). Put them back: a change to how the repo is checked is its own ticket."; exit 1
  fi
  for sn in $(printf '%s\n' "$edits" | sed -n 's/^run //p'); do note "the change edits package.json's $sn script, which the gate runs: check it still does what it did"; done
  # The package manager's settings: a script-shell, a yarnPath or a pnpmfile runs what it names in
  # place of every script, check or install.
  pmc="$( { git diff --name-only "$base" -- '*.npmrc' '*.yarnrc' '*.yarnrc.yml' '*.pnpmfile.cjs' '*pnpm-workspace.yaml' .yarn/releases .yarn/plugins
            git ls-files --others --exclude-standard -- '*.npmrc' '*.yarnrc' '*.yarnrc.yml' '*.pnpmfile.cjs' '*pnpm-workspace.yaml' .yarn/releases .yarn/plugins; } | sort -u | paste -sd, -)"
  [ -z "$pmc" ] || { echo "the change edits the package manager's settings ($pmc): the gate runs only with the base's; a change to them is its own ticket."; exit 1; }
  tsc_conf="$( { git diff --name-only "$base" -- '*tsconfig*.json' '*jsconfig*.json'; git ls-files --others --exclude-standard -- '*tsconfig*.json' '*jsconfig*.json'; } | sort -u | paste -sd' ' -)"
  [ -z "$tsc_conf" ] || note "the change edits the TypeScript settings ($tsc_conf), which the typecheck reads: check they do not quieten it"
fi
nv="$(node_version_note || true)"; [ -z "$nv" ] || note "$nv"

if [ -f pnpm-lock.yaml ]; then pm=pnpm; install=(pnpm install --frozen-lockfile)
elif [ -f yarn.lock ]; then pm=yarn; install=(yarn install --immutable)
elif [ -f package-lock.json ]; then pm=npm; install=(npm ci)
else pm=npm; install=(npm install --no-audit --no-fund)
fi

step "install ($pm)"
"${install[@]}"

# Here, not last: the log's end, which the PR shows, is then the tests' outcome.
step "ADVISORY: audit (production dependencies, high and above; reports, never fails the gate)"
ast=0
case "$pm" in
  npm) npm audit --omit=dev --audit-level=high || ast=$? ;;
  pnpm) pnpm audit --prod --audit-level high || ast=$? ;;
  yarn) yarn npm audit --environment production --severity high || ast=$? ;;
esac
[ "$ast" = 0 ] || note "ADVISORY: the audit found vulnerabilities or could not run (exit $ast, in the gate log); the gate goes on. Fix them in their own ticket."

step "lint (the repo's script; a failure counts only if the base passes it)"
if ! has_script lint "$pkg"; then echo "no lint script"
elif ! $pm run lint; then
  was_red "$pm" run lint || { [ -z "$base" ] || echo "the lint script passes on the base and fails with this change"; exit 1; }
  if [ -x node_modules/.bin/eslint ]; then
    note "OLD FAILURE, NOT JUDGED: the lint script fails on the base too; eslint on the changed files (new errors only) stands in. Fix it in its own ticket."
    step "eslint (errors new in the changed files: stands in for the lint script)"; eslint_new
  else note "OLD FAILURE, NOT JUDGED: the lint script fails on the base too, and with no node_modules/.bin/eslint nothing stands in: this change is not linted"; fi
fi

step "format (the repo's format check; a failure counts only if the base passes it)"
fsc="$(format_script)"
if [ -z "$fsc" ]; then echo "no format script"
elif format_run . "$fsc"; then echo "$pm run $fsc: passes, rewrites nothing"
else
  [ ! -s "$tmp/fmt-files" ] || { echo "$pm run $fsc rewrites these files (run it and commit them):"; cat "$tmp/fmt-files"; }
  cp "$tmp/fmt-files" "$tmp/fmt-now"
  if [ -z "$base" ]; then exit 1
  elif is_base; then note "OLD FAILURE, NOT JUDGED: $pm run $fsc fails on the base. Fix it in its own ticket."
  elif base_tree && ! format_run "$tmp/base" "$fsc" > "$tmp/fmt-base.log" 2>&1; then
    new="$(new_issues "$tmp/fmt-files" "$tmp/fmt-now")"   # files it rewrites now and not on the base
    if [ -n "$new" ]; then echo "files $pm run $fsc rewrites with this change and not on the base:"; echo "$new"; exit 1; fi
    note "OLD FAILURE, NOT JUDGED: $pm run $fsc fails on the base too$([ ! -s "$tmp/fmt-now" ] || echo ", and rewrites no file the base leaves alone"). Fix it in its own ticket."
  else echo "$pm run $fsc passes on the base and fails with this change"; exit 1
  fi
fi

step "typecheck (errors new since the base)"
tc=()
if has_script typecheck "$pkg"; then tc=("$pm" run typecheck)
elif [ -f tsconfig.json ] && [ -x node_modules/.bin/tsc ]; then tc=(node_modules/.bin/tsc --noEmit); fi
if [ "${#tc[@]}" = 0 ]; then
  if [ -f tsconfig.json ]; then note "tsconfig.json but no typecheck script and no node_modules/.bin/tsc: nothing typechecks this change"
  else echo "no typecheck script or tsconfig.json"; fi
elif ! "${tc[@]}" > "$tmp/tc-now" 2>&1; then
  cat "$tmp/tc-now"; typecheck_new "${tc[@]}" || exit 1
else cat "$tmp/tc-now"
fi

step "build"
if has_script build; then $pm run build; else echo "no build script"; fi

step "test"
[ -z "$base" ] || is_base || runner_hooks
has_script test || { echo "package.json has no test script"; exit 1; }
$pm test

# The tests that ran: a config the change edits (a vitest exclude, jest roots, a mocha spec) passes
# with tests dropped, and a test hidden by code (an if, a describe swapped for a no-op) passes too. The
# base's vitest, jest, node --test or mocha command runs here and on the base (after the base's own
# prepare, build, pretest and what its test script runs first: base_prep) with a JSON report; a
# test that passes on the base must pass here too, not be skipped, and not go missing while its file
# has it (renamed or moved, a new passing test stands in: a TP-NOTE; gone beside a new skip or a new
# test that never ran, it is lost); a test that fails here must fail on the base too (`$pm test` may
# exit 0 with tests failed).
if [ -n "$base" ] && ! is_base; then
  step "the tests that ran (the base's passing tests pass here too; none fails that the base does not fail)"
  tool="$(test_cmd | head -1)"
  if [ -z "$tool" ]; then note "the base's test script runs none of vitest, jest, node --test or mocha (a wrapper or another runner): which tests ran with this change was not compared with the base's"
  elif [ "$tool" != node ] && [ ! -x "node_modules/.bin/$tool" ]; then note "no node_modules/.bin/$tool: which tests ran with this change was not compared with the base's"
  elif ! base_tree; then note "no copy of the base: which tests ran with this change was not compared with the base's"
  else
    # here first: the base's build and pretest could write into the node_modules the two share
    test_report . "$tmp/tests-now.json"; test_report "$tmp/base" "$tmp/tests-base.json" prep
    if [ ! -s "$tmp/tests-base.json" ]; then note "$tool wrote no JSON report on the base: which tests ran with this change was not compared with the base's"
    else
      lst=0
      { git diff --name-only --relative --diff-filter=ACMR "$base"; git ls-files --others --exclude-standard; } > "$tmp/edited"
      # files that are not code, docs, package files or dotfiles (test data) edited or deleted
      { git diff --name-only --relative --diff-filter=MDR "$base"; } | { grep -vE '(^|/)\.|\.([cm]?[jt]sx?|md)$|(^|/)(package(-lock)?\.json|yarn\.lock|pnpm-lock\.yaml)$' || true; } > "$tmp/data"
      tests_lost "$tmp/tests-base.json" "$tmp/tests-now.json" "$tmp/base" "$tmp/edited" "$tool" "$tmp/base-prep" "$tmp/data" > "$tmp/tests-out" || lst=$?
      grep -a '^TP-NOTE: ' "$tmp/tests-out" || true; grep -av '^TP-NOTE: ' "$tmp/tests-out" > "$tmp/tests-lost" || true
      if [ "$lst" = 2 ] || [ ! -s "$tmp/tests-now.json" ]; then tail -20 "$tmp/tests-now.json.log"; echo "$tool wrote a JSON report on the base and none with this change: the gate cannot tell which tests ran"; exit 1
      elif [ "$lst" != 0 ]; then
        echo "$(grep -ac . "$tmp/tests-lost") test(s) fail with this change and not on the base, or pass on the base and do not pass with it:"; head -20 "$tmp/tests-lost" | sed 's/^/  /'
        echo "  $pm test passed without them: a config that excludes them (vitest exclude, jest roots or testPathIgnorePatterns, a mocha spec), code that hides them (an if, a describe made a no-op), a file the runner does not collect, a skip, a test that now fails, or a forced exit status 0."; exit 1
      fi
      echo "the tests that pass on the base pass with this change"
    fi
  fi
fi

echo; echo "ALL CHECKS PASSED"
