#!/usr/bin/env bash
# The one gate, for a Python repo. The agent runs it before it finishes; the runner runs it
# before opening a PR. Needs uv (https://docs.astral.sh/uv/). Uses no secrets: tests that need
# keys belong in scripts/check-live.sh, which runs only after review.
# Lint, format and types judge only what the change adds: issues the base already had are not the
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
# where HEAD left the default branch. With no base, lint judges the whole of each changed file.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify refs/remotes/origin/HEAD >/dev/null && echo refs/remotes/origin/HEAD || echo refs/remotes/origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
note() { echo "TP-NOTE: $*"; }   # a check skipped or downgraded: the runner copies these lines into the PR's top warning
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
is_base() { [ "$(git rev-parse HEAD)" = "$base" ] && [ -z "$(git status --porcelain)" ]; }
# ruff and pip-audit at fixed versions (RUFF_VERSION, PIP_AUDIT_VERSION to change them): a new
# ruff's default rules can judge one gate differently from the last (a newer ruff flagged UP031).
RUFF="ruff@${RUFF_VERSION:-0.17.7}"; PIP_AUDIT="pip-audit@${PIP_AUDIT_VERSION:-2.10.1}"
# --no-fix: a repo's `fix = true` must not edit the tree the gate judges.
ruff_check() { uvx "$RUFF" check --no-fix --quiet --force-exclude --output-format concise "$@"; }
ruff_format() { uvx "$RUFF" format --check --quiet --force-exclude "$@"; }
# new_issues <base issues> <issues now>: the lines now that the base did not have, matched without
# line numbers ("path:12:3: ", and "line 12" as in F811's "from line 12"), so moved code is not new
# and a second copy is.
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
# base_tree: the base commit checked out in $tmp/base, made once: a git checkout (a --shared clone
# reads this repo's objects and writes nothing to it), so a tool that runs git sees the base as it
# sees the change. Where git cannot clone (a shallow checkout), a plain copy through a scratch index.
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  rm -rf "$tmp/b"
  if ! { git clone -q --shared --no-checkout "$(git rev-parse --show-toplevel)" "$tmp/b" \
         && git -C "$tmp/b" checkout -q --detach "$base"; } >/dev/null 2>&1; then
    rm -rf "$tmp/b"
    GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" || return 1
  fi
  mirror_into "$tmp/b" .venv
  mv "$tmp/b" "$tmp/base"
}
# repo_check: the repo's own check, scripts/check-repo.sh, when it has one: what the kit cannot know ("amounts
# are never floats"). A change cannot edit it (scripts/ is protected). When it fails, today's check runs on the
# base too, and a line the base lacks (line numbers aside) fails the gate: an old violation never switches
# it off. The same function is in the Go and the Python gate: change both (tests/stacks.sh compares them).
repo_check() {
  local f=scripts/check-repo.sh st=0 wst=0 new
  [ -e "$f" ] || [ -L "$f" ] || return 0
  step "$f (this repo's own check; failures new since the base)"
  [ -f "$f" ] && [ -x "$f" ] || { echo "$f cannot be run: it must be an executable file (chmod +x $f, and commit that)"; return 1; }
  "./$f" > "$tmp/now" 2>&1 < /dev/null || st=$?
  cat "$tmp/now"; [ "$st" != 0 ] || return 0
  # never an old failure: it judged nothing
  case "$st" in 126|127) echo "$f could not run (exit $st): a command it needs is missing or cannot be run"; return 1 ;; esac
  [ -s "$tmp/now" ] || { echo "$f failed and printed nothing: make it print a line for each violation (file:line: what to write instead)"; return 1; }
  if [ -n "$base" ] && is_base; then note "OLD FAILURE, NOT JUDGED: $f fails on the base. Fix it in its own ticket."; return 0; fi
  : > "$tmp/was"   # no base: every line is new
  if [ -n "$base" ] && base_tree && mkdir -p "$tmp/base/scripts" && cp -p "$f" "$tmp/base/$f"; then
    (cd "$tmp/base" && "./$f" < /dev/null) 2>&1 | sed "s#$tmp/base#$PWD#g" > "$tmp/was" || wst=$?
  fi
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new since the base ($f):"; printf '%s\n' "$new"; return 1; fi
  [ "$wst" != 0 ] || { echo "$f passes on the base and fails with this change"; return 1; }
  note "OLD FAILURE, NOT JUDGED: $f fails on the base too, with nothing new. Fix it in its own ticket."
}
# py_compare <hidden|skipped|added> <junit xml> <base node ids> [<base copy> <base collect junit> [<gone junit>]]: the
# JUnit report (pytest names a test there by its node id: the path's / as dots, .py dropped, the :: parts
# as classname then name) against the base's node ids. A base test the report lacks by id is matched to
# one of the same name in the same module under a class the base lacks (a renamed class), or, its file
# no longer defining it, to one of the same name and class that ran in another file of its folder (a
# moved test): each such test stands in for one base test. hidden: the base's tests that the change
# still has (the file, and a def of that name in it) with no result: a conftest hook or a pytest setting
# that deselects them passes with them unrun. skipped: the base's tests, or their stand-ins, skipped or
# xfailed. added: each test the change adds (no base id, no stand-in) that was skipped, as
# "fail\t<id>\t<the base's tests gone from its folder>" when a base test there has no result (removed,
# renamed or hidden; and not skipped in <gone junit>, their rerun on the base), with a "gone\t<id>" line
# for each such base test; else "note\t<id>". A module pytest skips whole (no classname, the module as
# name) counts as a test of its file, unless the base's collect report skips it too and the change
# leaves the file as the base copy has it.
py_compare() {
  python - "$@" <<'PYC'
import os, re, sys
import xml.etree.ElementTree as ET
mode, junit, ids = sys.argv[1:4]
def report(p):   # {(classname, name): "skipped" or "ran"}, or None when unreadable
    try: tree = ET.parse(p)
    except (OSError, ET.ParseError): return None
    return {(tc.get("classname") or "", tc.get("name") or ""): "skipped" if tc.find("skipped") is not None else "ran"
            for tc in tree.iter("testcase")}
st = report(junit) or {}
def parts(nid):   # (classname, name with its parameters, name, module, path)
    path, br, params = nid.partition("[")
    names = path.split("::"); mod = re.sub(r"\.py$", "", names[0].replace("/", "."))
    return ".".join([mod] + names[1:-1]), names[-1] + br + params, names[-1], mod, names[0]
def where(dotted):   # a report's dotted classname (or a skipped module's name): (its file, the classes in it)
    xs = dotted.split(".")
    for i in range(len(xs), 0, -1):
        if os.path.isfile("/".join(xs[:i]) + ".py"): return "/".join(xs[:i]) + ".py", xs[i:]
    return "", xs
key = lambda c, n: (c, n.split("[")[0])
base = [nid.strip() for nid in open(ids).read().split("\n") if "::" in nid]
keys = {key(c, n) for c, n in st}
ran = {key(c, n) for (c, n), s in st.items() if s == "ran"}
bkeys = {key(*parts(nid)[:2]) for nid in base}; bcls = {c for c, _ in bkeys}
def kept(nid):
    _, _, fn, _, path = parts(nid)
    try: src = open(path).read()
    except OSError: return False                   # the change removed the file
    return bool(re.search(r"\bdef\s+%s\b" % re.escape(fn), src))
pair, used, cand = {}, set(), {}
for o in sorted(keys):
    if o[0] not in bcls: cand.setdefault(o[1], []).append(o)
moved = sorted(o for o in ran - bkeys if o[0])
for nid in base:
    c, _, fn, mod, path = parts(nid); k = (c, fn)
    if k in keys or k in pair: continue
    if kept(nid):
        for o in cand.get(fn, []):
            if o not in used and (o[0] == mod or o[0].startswith(mod + ".")):
                pair[k] = o; used.add(o); break
        continue
    cls = nid.partition("[")[0].split("::")[1:-1]
    for o in moved:   # a moved test: same name and class, ran, in another file of the folder
        if o[1] == fn and o not in used:
            f, ocls = where(o[0])
            if f and ocls == cls and os.path.dirname(f) == os.path.dirname(path): pair[k] = o; used.add(o); break
def result(nid):
    c, n, fn, _, _ = parts(nid)
    if (c, fn) in pair: c = pair[(c, fn)][0]
    return st.get((c, n))
def unchanged(f, bdir):   # the change leaves file f as the base copy has it
    try: return open(f).read() == open(os.path.join(bdir, f)).read()
    except OSError: return False
if mode == "added":
    bdir = sys.argv[4] if len(sys.argv) > 4 else ""
    bmods = {n for (c, n), s in ((report(sys.argv[5]) if len(sys.argv) > 5 else None) or {}).items() if not c and s == "skipped"}
    gone = [nid for nid in base if key(*parts(nid)[:2]) not in keys and key(*parts(nid)[:2]) not in pair]
    if len(sys.argv) > 6:   # their rerun on the base: one it skipped there is not counted; one it lacks is
        was = report(sys.argv[6]) or {}
        gone = [nid for nid in gone if was.get(parts(nid)[:2]) != "skipped"]
    named = set()
    for (c, n), s in sorted(st.items()):
        if s != "skipped" or key(c, n) in bkeys or key(c, n) in used: continue
        f = where(c or n)[0]
        if not c and n in bmods and (not f or unchanged(f, bdir)): continue   # the base skips this module too
        g = [nid for nid in gone if f and os.path.dirname(parts(nid)[4]) == os.path.dirname(f)]
        named.update(g)
        t = "%s::%s" % (c, n) if c else "%s (the whole module)" % (f or n)
        print("fail\t%s\t%s" % (t, " ".join(g)) if g else "note\t%s" % t)
    for nid in sorted(named): print("gone\t%s" % nid)
    sys.exit()
for nid in base:
    if mode == "hidden" and kept(nid) and key(*parts(nid)[:2]) not in keys and key(*parts(nid)[:2]) not in pair: print(nid)
    if mode == "skipped" and result(nid) == "skipped": print(nid)
PYC
}
# junit_ids <junit xml> <skipped|ran> <node ids file>: the node ids in the file whose test the JUnit
# report records as skipped (a skip or an xfail) or as ran (passed or failed). pytest names a test
# there by its node id: the path's / as dots, .py dropped, the :: parts as classname then name.
junit_ids() {
  python - "$@" <<'PYJ'
import re, sys
import xml.etree.ElementTree as ET
seen = {}
for tc in ET.parse(sys.argv[1]).iter("testcase"):
    k = (tc.get("classname") or "", tc.get("name") or "")
    seen[k] = "skipped" if tc.find("skipped") is not None else "ran"
for nid in open(sys.argv[3]).read().split("\n"):
    path, br, params = nid.partition("[")
    names = path.split("::")
    if len(names) < 2: continue
    names[0] = re.sub(r"\.py$", "", names[0].replace("/", "."))
    if seen.get((".".join(names[:-1]), names[-1] + br + params)) == sys.argv[2]: print(nid)
PYJ
}
# junit_failed <junit xml>: the tests the report records as failed or errored, one "<classname>::<name>"
# a line; status 1 when the report is missing, unreadable or records no test at all.
junit_failed() {
  python - "$1" <<'PYF'
import sys
import xml.etree.ElementTree as ET
try: cases = list(ET.parse(sys.argv[1]).iter("testcase"))
except (OSError, ET.ParseError): sys.exit(1)
if not cases: sys.exit(1)
for tc in cases:
    if tc.find("failure") is not None or tc.find("error") is not None:
        print("%s::%s" % (tc.get("classname") or "", tc.get("name") or ""))
PYF
}
# mypy_conf [base]: the mypy config file this repo has (mypy's own order), or the base had; or nothing.
mypy_conf() {
  local c
  for c in mypy.ini .mypy.ini pyproject.toml setup.cfg; do
    if [ "${1:-}" = base ]; then [ -z "$(at_base "$c" | grep -E '^\[(mypy|tool\.mypy)\]' || true)" ] || { echo "$c"; return; }
    else grep -qE '^\[(mypy|tool\.mypy)\]' "$c" 2>/dev/null && { echo "$c"; return; }; fi
  done
}
# The mypy hook's files, exclude and args come from the base's .pre-commit-config.yaml when it has
# one: the change's copy could leave its own files out of the type check.
precommit=.pre-commit-config.yaml
if at_base .pre-commit-config.yaml > "$tmp/pre-commit.yaml"; then precommit="$tmp/pre-commit.yaml"; fi
# mypy_targets: what mypy checks in this tree, one argument a line after a first line naming where
# they come from: nothing where the config names its files; else the repo's pre-commit mypy hook
# (its files and exclude over the tracked .py files, and its args); else the package (src/<pkg>
# or a top-level package) and the test folder. Never `.`: one stray duplicate module (pluggy's
# docs/examples) stops mypy before it checks anything.
mypy_targets() {
  python - "$(mypy_conf)" "$precommit" <<'PYM'
import os, re, subprocess, sys
cfg, precommit = sys.argv[1], sys.argv[2]
def section(text, name):   # the lines of an ini or toml [section]
    m = re.search(r"^\[%s\][^\n]*\n(.*?)(?=^\[|\Z)" % re.escape(name), text, re.M | re.S)
    return m.group(1) if m else ""
if cfg:
    t = open(cfg).read()
    if re.search(r"^\s*files\s*=", section(t, "tool.mypy" if cfg == "pyproject.toml" else "mypy"), re.M):
        print("# the files %s names" % cfg); sys.exit()
def unq(v): return v.strip().strip("'\"")
def hook():   # the mypy hook of .pre-commit-config.yaml as {key: text}, read without a YAML parser
    try: lines = open(precommit).read().splitlines()
    except OSError: return None
    top = {m.group(1): unq(m.group(2)) for m in (re.match(r"^(files|exclude):\s*(.+?)\s*$", l) for l in lines) if m}
    for i, l in enumerate(lines):
        m = re.match(r"^(\s*)(-\s+)?id:\s*['\"]?mypy['\"]?\s*(#.*)?$", l)
        if not m: continue
        col = len(m.group(1)) + len(m.group(2) or "")   # the column of the hook's keys
        j = i
        while j > 0 and not m.group(2) and not re.match(r"^\s*-\s", lines[j]): j -= 1   # its "- " line
        h, key = {"_top": top}, None
        for k in range(j, len(lines)):
            l2 = lines[k]
            if not l2.strip() or l2.lstrip().startswith("#"): continue
            if k > j and len(l2) - len(l2.lstrip()) < col: break   # the next hook or repo
            km = re.match(r"^(\w+):\s*(.*?)\s*$", l2[col:])
            if km: key = km.group(1); h[key] = km.group(2)
            elif key: h[key] += "\n" + l2.strip()
        return h
    return None
def listval(v):
    v = v.strip()
    if v.startswith("["): return [unq(x) for x in v.strip("[]").split(",") if unq(x)]
    return [unq(x[1:]) for x in v.splitlines() if x.strip().startswith("-")]
def val(h, k, d):   # a scalar, or a | or > block
    v = h.get(k, "")
    if not v.strip(): return d
    first, _, rest = v.partition("\n")
    return rest if first.strip() in ("|", ">", "|-", ">-") else unq(first)
h = hook()
src = [os.path.join("src", d) for d in sorted(os.listdir("src")) if os.path.isfile(os.path.join("src", d, "__init__.py"))] if os.path.isdir("src") else []
pkgs = src or [d for d in sorted(os.listdir(".")) if not d.startswith(".") and d not in ("tests", "test", "testing", "docs", "doc", "examples", "build", "dist")
               and os.path.isfile(os.path.join(d, "__init__.py"))]
fallback = pkgs + [d for d in ("tests", "test", "testing") if os.path.isdir(d)]
files = []
if h is not None:
    args = listval(h.get("args", ""))
    if h.get("pass_filenames", "").strip().lower() != "false":
        tracked = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "--", "*.py", "*.pyi"], capture_output=True, text=True).stdout.split("\n")
        pats = (val(h, "files", ""), val(h["_top"], "files", ""))
        nots = (val(h, "exclude", "^$"), val(h["_top"], "exclude", "^$"))
        files = [f for f in tracked if f and os.path.isfile(f) and all(re.search(p, f) for p in pats) and not any(re.search(p, f) for p in nots)]
    if files: print("# the pre-commit mypy hook's files%s" % (" and args" if args else "")); targets = args + files
    else: print("# the pre-commit mypy hook's args, and the package and test folders"); targets = args + (fallback or ["."])
else:
    print("# the package and test folders"); targets = fallback or ["."]
for a in targets: print(a)
PYM
}
# mypy_run <out file>: mypy on this tree's targets; its exit status.
mypy_run() {
  local a=() l src st=0
  while IFS= read -r l; do case "$l" in "# "*) src="${l#\# }" ;; *) a+=("$l") ;; esac; done <<< "$(mypy_targets)"
  echo "mypy checks: ${src:-?} (${#a[@]} argument(s))" > "$1"
  python -m mypy ${a[@]+"${a[@]}"} >> "$1" 2>&1 || st=$?
  return "$st"
}
# mypy_stopped <status> <out file>: mypy stopped before checking the code (a duplicate module, a
# bad config, a crash): its exit 2 and "errors prevented further checking".
mypy_stopped() { [ "$1" = 2 ] || grep -qE 'prevented further checking|errors prevented' "$2"; }
# matrix_note: the Pythons the repo declares (a tox or nox matrix, a requires-python range) that
# this gate did not run, as one line, or nothing: the gate runs one Python, the box's.
matrix_note() {
  python - <<'PYV'
import os, re, sys
ran = "%d.%d" % sys.version_info[:2]
def read(f):
    try: return open(f).read()
    except OSError: return ""
def section(text, name):
    m = re.search(r"^\[%s\][^\n]*\n(.*?)(?=^\[|\Z)" % re.escape(name), text, re.M | re.S)
    return m.group(1) if m else None
said = []
tox = section(read("tox.ini"), "tox") or section(read("setup.cfg"), "tox:tox") or ""
if tox or section(read("pyproject.toml"), "tool.tox") is not None or "legacy_tox_ini" in read("pyproject.toml"):
    m = re.search(r"^\s*env_?list\s*=\s*(.+(?:\n[ \t]+\S.*)*)", tox, re.M)
    said.append("a tox matrix" + (" (envlist %s)" % " ".join(m.group(1).split())[:80] if m else ""))
if os.path.exists("noxfile.py"): said.append("nox sessions (noxfile.py)")
m = re.search(r"^\s*requires-python\s*=\s*['\"]([^'\"]+)", read("pyproject.toml"), re.M) or \
    re.search(r"^\s*python_requires\s*=\s*(\S+)", read("setup.cfg"), re.M)
if m:
    low = re.search(r"(?:>=|~=|==)\s*(3\.\d+)", m.group(1))
    if not low or low.group(1) != ran or "<" in m.group(1): said.append("requires-python %s" % m.group(1))
if said:
    print("the repo declares %s; the gate ran pytest on Python %s only (this box's): other Pythons were not tested" % (", ".join(said), ran))
PYV
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint judges every changed file whole, old issues included"
# Nothing changed since the base (--gate-only on a clean tree): lint has nothing to judge. Read
# before the install, which may add files (.venv).
untouched=0
[ -z "$base" ] || [ -n "$( { git diff --name-only "$base" --; git ls-files --others --exclude-standard; } )" ] || untouched=1

# Where uv installs packages from stays the base's: a uv.toml, a [tool.uv] setting or a requirements
# line the change edits could bring in a package of its own (a pytest that passes everything).
# A requirements line that says where to install from: an option (an index, find-links, another
# file, an editable), or a requirement from a URL, a path or an archive.
REQ_SOURCE='^[[:space:]]*(-[ficer]([[:space:]=]|$)|--(find-links|index-url|extra-index-url|no-index|constraint|requirement|editable|trusted-host))|[a-z+]+://|file:|\.(whl|tar\.gz|zip)([[:space:]#;]|$)|^[[:space:]]*\.{0,2}/'
src_changes() {
  local f
  [ "$(at_base uv.toml || true)" = "$(cat uv.toml 2>/dev/null || true)" ] || echo "uv.toml"
  uvs() { awk '/^\[/ { on = ($0 ~ /^\[\[?tool\.uv([].]|$)/) } on'; }   # the [tool.uv...] sections
  [ "$(at_base pyproject.toml | uvs || true)" = "$(cat pyproject.toml 2>/dev/null | uvs || true)" ] || echo "pyproject.toml [tool.uv]"
  for f in requirements*.txt; do
    [ -f "$f" ] || continue
    [ -z "$(comm -13 <(at_base "$f" | sort || true) <(sort "$f") | grep -iE "$REQ_SOURCE" || true)" ] || echo "$f"
  done
  return 0
}
if [ -n "$base" ] && ! is_base && sc="$(src_changes)" && [ -n "$sc" ]; then
  echo "the change edits where packages are installed from: $(echo "$sc" | paste -sd, -). The gate installs only from the base's sources; a change to them is its own ticket."; exit 1
fi

# dep_groups: the names of pyproject.toml's [dependency-groups] (PEP 735), one a line.
dep_groups() {
  [ -f pyproject.toml ] || return 0
  awk '/^[ \t]*\[/ { on = ($0 ~ /^[ \t]*\[dependency-groups\][ \t]*(#.*)?$/); next }
       on && /^[ \t]*["'"'"']?[A-Za-z0-9][A-Za-z0-9._-]*["'"'"']?[ \t]*=/ { sub(/^[ \t]*/, ""); sub(/[ \t]*=.*/, ""); gsub(/["'"'"']/, ""); print }' pyproject.toml
}
step "install (uv)"
if [ -f uv.lock ]; then
  # A lock the change edits must be the one uv resolves from pyproject.toml (--locked): a hand-made
  # entry could name a package from anywhere. An untouched lock is taken as it is (--frozen).
  lk=--frozen; [ -z "$base" ] || [ "$(at_base uv.lock || true)" = "$(cat uv.lock)" ] || lk=--locked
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

# Here, not last: the log's end, which the PR shows, is then the tests' outcome.
step "ADVISORY: pip-audit (installed dependencies; reports, never fails the gate)"
uv pip freeze --exclude-editable > "$tmp/reqs" 2>/dev/null || true
if [ ! -s "$tmp/reqs" ]; then echo "no third-party packages installed"
elif ! uvx "$PIP_AUDIT" -r "$tmp/reqs" --no-deps --disable-pip --progress-spinner off; then
  note "ADVISORY: pip-audit found vulnerabilities or could not run (in the gate log); the gate goes on. Fix them in their own ticket."
fi
files="$(changed '*.py')"

step "ruff check (issues new in the changed files)"
if [ "$untouched" = 1 ]; then
  rst=0; ruff_check . > "$tmp/now" 2>&1 || rst=$?; ruff_fmt=0
  # One line per file names it ("Would reformat: f", or "unformatted: ..." over a diff in newer ruff).
  fst=0; ruff_format . > "$tmp/fmt" 2>&1 || { fst=$?; ruff_fmt="$(grep -cE '^(Would reformat: |unformatted: )' "$tmp/fmt" || true)"; }
  note "nothing changed since the base, so lint and format judged nothing: the repo has $(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/now" || true) ruff issue(s) and $ruff_fmt file(s) not ruff-formatted (counted, not judged$([ "$rst" -le 1 ] || echo "; ruff check exited $rst")$([ "$fst" -le 1 ] || echo "; ruff format exited $fst"))"
elif [ -z "$files" ]; then echo "no Python files changed"
else
  fs=(); while IFS= read -r f; do fs+=("$f"); done <<< "$files"
  rst=0; ruff_check "${fs[@]}" > "$tmp/now" || rst=$?
  [ "$rst" -le 1 ] || { cat "$tmp/now"; echo "ruff could not run (exit $rst)"; exit 1; }
  : > "$tmp/was"
  for f in "${fs[@]}"; do at_base "$f" | ruff_check --stdin-filename "$f" - >> "$tmp/was" || true; done
  new="$(new_issues "$tmp/was" "$tmp/now")"
  old=$(( $(wc -l < "$tmp/now") - $(printf '%s' "$new" | grep -c . || true) ))
  [ "$old" -le 0 ] || echo "$old issue(s) the base already had in these files: not judged"
  if [ -n "$new" ]; then echo "new ruff issues:"; echo "$new"; exit 1; fi
  echo "no new issues"
fi

step "ruff format --check (changed files that were formatted before)"
bad=0; old=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  ruff_format "$f" >/dev/null 2>&1 && continue
  if at_base "$f" >/dev/null && ! at_base "$f" | uvx "$RUFF" format --check --quiet --stdin-filename "$f" - >/dev/null 2>&1; then
    old="$old $f"
  else echo "not ruff-formatted: $f (run: ruff format $f)"; bad=1; fi
done <<< "$files"
[ -z "$old" ] || note "ruff format not judged for files already not ruff-formatted on the base:$old"
[ "$bad" = 0 ] || exit 1

repo_check || exit 1

step "mypy (if the repo configures it; errors new since the base)"
if [ -z "$(mypy_conf)" ] && [ -n "$(mypy_conf base)" ]; then
  echo "the change removes the base's mypy settings from $(mypy_conf base): the type check would not run. Put them back (a change to how the repo is checked is its own ticket)"; exit 1
elif [ -n "$(mypy_conf)" ] || grep -qE '^[[:space:]]*(-[[:space:]]+)?id:[[:space:]]*["'"'"']?mypy(["'"'"'[:space:]]|$)' "$precommit" 2>/dev/null; then
  python -c 'import mypy' 2>/dev/null || uv pip install -q mypy
  mst=0; mypy_run "$tmp/mypy-now" || mst=$?; cat "$tmp/mypy-now"
  wst=""; : > "$tmp/mypy-was"   # the base's status, once it ran: none with no base
  if [ "$mst" != 0 ] && [ -n "$base" ]; then
    if is_base; then cp "$tmp/mypy-now" "$tmp/mypy-was"; wst="$mst"
    elif base_tree; then wst=0; (cd "$tmp/base" && mypy_run "$tmp/mypy-was") || wst=$?; fi
  fi
  why="$(grep -m1 -E ': error:|^Found|error:' "$tmp/mypy-now" | cut -c1-200 || true)"
  if [ "$mst" = 0 ]; then :
  elif mypy_stopped "$mst" "$tmp/mypy-now"; then
    # Checked nothing: no comparison with the base can be claimed. Not judged only if the base stops too.
    if [ -n "$wst" ] && mypy_stopped "$wst" "$tmp/mypy-was"; then
      note "mypy CHECKED NOTHING: it stops before checking any code (exit $mst: $why), on the base too, so type errors were not judged. Fix the mypy setup in its own ticket."
    else echo; echo "mypy stops before checking any code with this change (exit $mst)$([ -z "$wst" ] || echo ", and checks the base")"; exit 1; fi
  elif [ -n "$wst" ] && mypy_stopped "$wst" "$tmp/mypy-was"; then
    echo; echo "mypy stops early on the base and finds errors with this change: the gate cannot tell which are new"; exit 1
  else
    new="$(new_issues "$tmp/mypy-was" "$tmp/mypy-now" | grep ': error:' || true)"
    if [ -n "$new" ]; then echo; echo "new mypy errors:"; echo "$new"; exit 1; fi
    [ -n "$wst" ] && [ "$wst" != 0 ] || { echo "mypy passes on the base and fails with this change"; exit 1; }
    note "OLD FAILURE, NOT JUDGED: mypy fails on the base too; its errors were compared with the base's: none new. Fix them in their own ticket."
  fi
else
  echo "not configured"
fi

step "pytest (the base's tests that the change keeps must run)"
python -m pytest -q --junitxml="$tmp/junit.xml"
# The exit status alone is not trusted: code that forces it to 0 (os._exit(0) at exit) passes with
# tests failed, or before pytest wrote its report.
if ! junit_failed "$tmp/junit.xml" > "$tmp/junit-bad"; then
  echo; echo "pytest exited 0, yet its JUnit report is missing or records no test (code that forces the exit status, such as os._exit(0), may hide failures)"; exit 1
elif [ -s "$tmp/junit-bad" ]; then
  echo; echo "pytest exited 0, yet these tests failed or errored (code that forces exit status 0, such as atexit os._exit(0), hides failures):"
  head -20 "$tmp/junit-bad" | sed 's/^/  /'; exit 1
fi
if [ "$untouched" != 1 ] && [ -n "$base" ] && base_tree; then
  # --verbosity=-1 (one id a line) whatever the repo's addopts say
  (cd "$tmp/base" && python -m pytest --collect-only --verbosity=-1 -p no:cacheprovider --junitxml="$tmp/base-collect.xml") 2>/dev/null | grep '::' > "$tmp/base-ids" || true
  [ -f "$tmp/base-collect.xml" ] || : > "$tmp/base-collect.xml"   # its modules skipped whole
  if [ -s "$tmp/base-ids" ]; then
    # A test the change adds, skipped, where a test the base runs in the same folder has no result: a
    # renamed test behind a skip (@skipUnless an env var the gate never sets) checks nothing in place
    # of the one it replaced. Only the gone tests that run on the base count. None gone: a TP-NOTE.
    py_compare added "$tmp/junit.xml" "$tmp/base-ids" "$tmp/base" "$tmp/base-collect.xml" > "$tmp/added"
    if grep -q '^fail' "$tmp/added"; then
      # rerun on the base without their parameters, one argument each: an id may hold spaces ([1, 2 and 3])
      ids=(); while IFS= read -r l; do ids+=("$l"); done <<< "$(awk -F'\t' '$1 == "gone" { sub(/\[.*/, "", $2); print $2 }' "$tmp/added" | sort -u)"
      gst=0; (cd "$tmp/base" && python -m pytest -q -p no:cacheprovider --junitxml="$tmp/junit-gone.xml" "${ids[@]}") > "$tmp/gone.log" 2>&1 || gst=$?
      if [ "$gst" -le 1 ] && [ -s "$tmp/junit-gone.xml" ]; then py_compare added "$tmp/junit.xml" "$tmp/base-ids" "$tmp/base" "$tmp/base-collect.xml" "$tmp/junit-gone.xml" > "$tmp/added"
      else echo "the base's tests gone with this change could not be rerun on the base (pytest exit $gst): each counts as one the base runs"; tail -5 "$tmp/gone.log"; fi
    fi
    if grep -q '^fail' "$tmp/added"; then
      echo; echo "$(grep -c '^fail' "$tmp/added") test(s) this change adds were skipped, and tests the base runs in the same folder did not run:"
      awk -F'\t' '$1 == "fail" { print "  " $2 " (skipped), in place of: " $3 }' "$tmp/added" | cut -c1-300 | head -20
      echo "  a new test stands in for a removed one only if it runs: remove the skip (an env var the gate never sets is one) and fix the code."; exit 1
    fi
    ! grep -q '^note' "$tmp/added" || note "$(grep -c '^note' "$tmp/added") new test(s) skipped in the gate's run (no test the base runs is gone from their folder, so not judged): $(awk -F'\t' '$1 == "note" { print $2 }' "$tmp/added" | head -5 | paste -sd' ' -)"
    py_compare hidden "$tmp/junit.xml" "$tmp/base-ids" > "$tmp/hidden"
    if [ -s "$tmp/hidden" ]; then
      echo; echo "$(grep -c . "$tmp/hidden") test(s) the base collects did not run with this change, though their files still define them:"
      head -20 "$tmp/hidden" | sed 's/^/  /'
      echo "  pytest passed without them: a conftest.py hook or a pytest setting may deselect or hide them, or their class is no longer collected."; exit 1
    fi
  else note "pytest collected no tests on the base: which tests ran with this change was not compared with the base's"; fi
  # The base's tests skipped or xfailed with this change (or their stand-ins under a renamed class),
  # rerun on the base: one that ran there (passed or failed) was skipped by the change, however the
  # skip is spelled (an alias, a helper).
  py_compare skipped "$tmp/junit.xml" "$tmp/base-ids" > "$tmp/skipped-ids"
  if [ -s "$tmp/skipped-ids" ]; then
    ids=(); while IFS= read -r l; do ids+=("$l"); done < "$tmp/skipped-ids"
    (cd "$tmp/base" && python -m pytest -q -p no:cacheprovider --junitxml="$tmp/junit-base.xml" "${ids[@]}") > "$tmp/base-skip.log" 2>&1 || true
    if [ ! -s "$tmp/junit-base.xml" ]; then
      note "the ${#ids[@]} skipped or xfailed test(s) could not be rerun on the base: whether this change skipped tests that ran there was not checked"
    elif junit_ids "$tmp/junit-base.xml" ran "$tmp/skipped-ids" > "$tmp/unskip" && [ -s "$tmp/unskip" ]; then
      echo; echo "$(grep -c . "$tmp/unskip") test(s) that run on the base are skipped or xfailed with this change:"
      head -20 "$tmp/unskip" | sed 's/^/  /'
      echo "  a skip or xfail added by the change (a decorator, an imported alias, a helper, a conftest): remove it and fix the code."
      exit 1
    fi
  fi
fi

mn="$(matrix_note)"; [ -z "$mn" ] || note "$mn"

echo; echo "ALL CHECKS PASSED"
