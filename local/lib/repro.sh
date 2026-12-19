#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2034  # work_ticket's locals (run.sh): run, work, base, gitd, net, rel, tid, gate_env; REPRO_* read by run.sh
# Reproduce first (TP_REPRO, off by default; set per size, as TP_REPRO_HARD=on): before the build, a
# session of its own writes tests from the ticket alone, in new test files, while the code is still
# the base. Red on base runs them there: they must fail. The building agent then gets them as the
# ticket's answer key: it makes them pass and may not change or remove them (the runner refuses the
# attempt, as the guard does). This is the builder/verifier pattern: the tests are written apart from
# the code, before it exists, so they are not shaped by the code they check. Sourced by run.sh.
#
# It changes nothing else: the guard, the gate, red on base and the review run as before on the
# whole change, the answer key included. When the session writes no test, touches anything but new
# test files, or writes tests that pass on the base, its work is dropped and the build goes on
# without it (result.tsv's repro row says why). Its spend is its own row in cost.tsv ("repro").

REPRO_ON="${TP_REPRO:-off}"   # per size (config_size): off for every size unless you set it

# repro_prompt <ticket path in /work>: the answer-key session's one prompt.
repro_prompt() {
  printf '%s' "Read the ticket in $1. You write tests only; another session implements the ticket after you, and you do not. Turn each acceptance criterion (its \"How we'll know it worked\" section) and each concrete example in the rest of the ticket into tests, in the repo's own test framework and style, using only the public names the ticket gives. Put them in new test files only, named and placed as the repo names its tests; do not edit, move or delete any existing file, and do not change source, config, docs or fixtures outside the new files. Each test must check the behavior the ticket asks for, so that it fails now, on the code as it is, and passes once the ticket is done; a criterion the code already meets needs no test. Run your tests and check that each fails for the right reason (the missing behavior or name, not a mistake in the test). Do not guess where the ticket leaves a behavior open: leave it out and name it in .ticket-repro-gaps.md, one line each. Do not run git add, git commit or git push. When done, list each test you wrote and the criterion it checks in .ticket-repro.md in the repository root, one line each, at most 40 lines."
}

# repro_build_prompt: the sentences the building agent gets about the answer key and the gaps its
# session found; nothing when there are neither.
repro_build_prompt() {
  [ ! -s "$run/repro-files" ] || printf '%s' " Before you started, another session wrote tests from the ticket alone, without the change, and they fail on the code as it was: $(cut -f2 "$run/repro-files" | paste -sd, - | sed 's/,/, /g'). They are the ticket's answer key: make them pass, and do not edit, move or delete them; the runner refuses an attempt that does, and puts them back as written. .ticket-repro.md says which criterion each checks. If one contradicts the ticket, do not work around it: say which and why in .ticket-needs-human.md and stop."
  [ ! -s "$run/repro-gaps.md" ] || printf '%s' " A session that wrote tests from the ticket found behavior the ticket leaves open, listed in .ticket-repro-gaps.md: settle each from the ticket's own words and the code, and say how in .ticket-summary.md; where that would be a guess, do not work around it: say why in .ticket-needs-human.md and stop."
}

# repro_only_new <work> <base> <tree>: fails, printing why a line each, unless the change only adds
# test files or test data (test_kind), or helpers in a test folder other than conftest.py and
# __init__.py (which would change how every existing test runs).
repro_only_new() {
  local f k bad="" TP_AVA; TP_AVA="$(ava_repo "$1" "$2")"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    k="$(test_kind "$f")"
    case "$k|${f##*/}" in
      '|'*) bad="$bad$f (not a test file)"$'\n' ;;
      helper\|conftest.py|helper\|__init__.py) bad="$bad$f (test setup for every test)"$'\n' ;;
    esac
  done < <(gitn -C "$1" diff --no-renames --name-only --diff-filter=A "$2" "$3")
  bad="$bad$(gitn -C "$1" diff --no-renames --name-only --diff-filter=a "$2" "$3" | sed 's/$/ (an existing file)/')"
  [ -z "${bad//$'\n'/}" ] || { printf '%s\n' "$bad" | awk 'NF'; return 1; }
}

# repro_kept <work> <tree>: the answer key (<run>/repro-files, as git ls-tree prints it: mode, type and
# blob, a tab, the path) as it is in <tree>; prints the files changed or gone, and fails, when any is.
repro_kept() {
  local meta f now bad=""
  [ -s "$run/repro-files" ] || return 0
  while IFS=$'\t' read -r meta f; do
    now="$(gitn -C "$1" ls-tree "$2" -- ":(literal)$f" 2>/dev/null | cut -f1)"
    [ "$now" = "$meta" ] || bad="${bad:+$bad, }$f"
  done < "$run/repro-files"
  [ -n "$bad" ] || return 0
  echo "the agent changed or removed tests that another session wrote from the ticket before the build (the answer key, TP_REPRO): $bad. Make them pass without changing them, or say in .ticket-needs-human.md why one is wrong."
  return 1
}

# repro_new_api <log>: whether a failed run on the base failed for want of names (a module, a
# function, an attribute) the ticket adds, as red_judged reads them: tests that cannot import or
# build without the change. Any other failure that red on base could not judge is not.
repro_new_api() {
  no_ansi < "$1" 2>/dev/null | grep -qE "undefined: [A-Za-z_]|has no field or method|has no attribute '|cannot import name '|NameError: name '|No module named '|is not (a function|a constructor|defined)|does not provide an export named|has no exported member|Cannot find name '|Cannot find module '[./]"
}

# repro_drop <why>: the session's work out of the folder, back to the base (a plan stays); the build
# goes on without it.
repro_drop() {
  REPRO_STATE="dropped: $1"; say "reproduce first: $1; the build goes on without its tests"
  git -C "$work" reset -q; git -C "$work" checkout -q "$base" -- . 2>/dev/null || true
  git -C "$work" clean -qfd -e /.ticket.md ${pdir:+-e "/$pdir"} -e "/$PLANS/$tid" 2>/dev/null || true
  rm -f "$run/repro-files"
}

# repro_red <tree>: red on base on the answer key alone, in a fresh cache and home of its own, as
# red_check runs it; prints its word. Its log is <run>/repro-redbase.log.
repro_red() {
  local rc res
  rc="$(gate_cache "$stamp-repro")"; rm_tree "$run/redbase-home"; gate_cache_fresh "$GATE_CACHE" "$rc" >/dev/null 2>&1 || true
  if svc up >/dev/null; then res="$(git_bare_ok; BOX_CACHE="$rc" red_on_base "$gitd" "$base" "$1" "$run" "$net" "${gate_env[@]}")"
  else res="unknown (the repo's services did not start again)"; fi
  svc down >/dev/null || true; cache_drop "$rc"
  if [ -f "$run/redbase.log" ]; then mv "$run/redbase.log" "$run/repro-redbase.log"; else : > "$run/repro-redbase.log"; fi
  printf '%s' "$res"
}

# repro_keep <tree> <red on base's word>: the answer key kept (<run>/repro-files) when its tests fail
# on the base for want of the change: red, or unknown with names the ticket adds missing. Else dropped.
repro_keep() {
  case "$2" in
    red*) ;;
    unknown*) repro_new_api "$run/repro-redbase.log" || { repro_drop "red on base could not tell why its tests fail on the base ($2; repro-redbase.log)"; return 0; } ;;
    green) repro_drop "its tests pass on the base, so they check nothing the ticket adds"; return 0 ;;
    *) repro_drop "it wrote no test file"; return 0 ;;
  esac
  gitn -C "$work" ls-tree -r "$1" | awk -F'\t' 'NR == FNR { keep[$0] = 1; next } ($2 in keep)' \
    <(gitn -C "$work" diff --no-renames --name-only --diff-filter=A "$base" "$1") - > "$run/repro-files"
  REPRO_STATE="$2"; say "reproduce first: $(wc -l < "$run/repro-files" | tr -d ' ') file(s), on the base: $2"
}

# ticket_repro: work_ticket's reproduce-first step, before the build (REPRO_ON, by the ticket's size).
# Sets REPRO_STATE (empty when it did not run) and writes <run>/repro-files, the answer key. Fails as
# session does, or when the session wrote a .gitattributes (git would apply it; nothing more is read).
ticket_repro() {
  REPRO_STATE=""; [ "${REPRO_ON:-off}" = on ] || return 0
  local t bad
  say "reproduce first: a session writes tests from the ticket, before the build"
  session repro "$(repro_prompt "$rel")" || return 1
  notes_safe "$work"
  take .ticket-repro.md "$run/repro.md"; take .ticket-repro-gaps.md "$run/repro-gaps.md"; take .ticket-needs-human.md "$run/repro-needs-human.md"
  [ ! -s "$run/repro-needs-human.md" ] || cat "$run/repro-needs-human.md" >> "$run/repro-gaps.md"   # its doubts are gaps for the builder
  rm -f "$work/.ticket-summary.md"
  [ "$rel" != .ticket.md ] || mv "$work/.ticket.md" "$run/.ticket.tmp"
  if [ -n "$(attrs_changed "$work" "$base" "$pdir")" ]; then
    end_run; say "NOT DONE $tid: the session that wrote tests from the ticket wrote a .gitattributes, which git would apply: nothing of it is used. Work kept in $run"; return 1
  fi
  keep_exec "$work" "$base"
  if no_change "$work" "$base" "$pdir"; then git -C "$work" reset -q; REPRO_STATE="none: it wrote no test"; say "reproduce first: no test written"
  # The guard's refusals hold for the answer key too (a skipped or focused test, a protected path).
  elif ! guard "$work" "$base" "$pdir" > "$run/repro-guard.log" 2>&1; then repro_drop "the guard refused its tests (repro-guard.log)"
  else
    [ -z "$pdir" ] || plan_keep "$work" "$tid" "$pdir"   # the plan is never part of the key
    t="$(git -C "$work" write-tree)"; git -C "$work" reset -q
    if ! bad="$(repro_only_new "$work" "$base" "$t")"; then printf '%s\n' "$bad" > "$run/repro-guard.log"; repro_drop "it changed more than new test files (repro-guard.log)"
    else repro_keep "$t" "$(repro_red "$t")"; fi
  fi
  repro_back
}

# repro_back: before each building session, the ticket, the session's list of tests and its gaps back in
# the work folder, and each file of the answer key as it was written (a refused attempt may have
# changed it: a retry starts from the key, not from that change).
repro_back() {
  local meta f
  [ "$rel" != .ticket.md ] || [ ! -f "$run/.ticket.tmp" ] || mv "$run/.ticket.tmp" "$work/.ticket.md"
  [ ! -s "$run/repro-gaps.md" ] || { clear_path "$work" .ticket-repro-gaps.md; cp "$run/repro-gaps.md" "$work/.ticket-repro-gaps.md"; }
  [ -s "$run/repro-files" ] || return 0
  [ ! -s "$run/repro.md" ] || { clear_path "$work" .ticket-repro.md; cp "$run/repro.md" "$work/.ticket-repro.md"; }
  while IFS=$'\t' read -r meta f; do
    clear_path "$work" "$f"
    git --git-dir="$gitd" cat-file blob "$(printf '%s' "$meta" | awk '{ print $3 }')" > "$work/$f"
    case "$meta" in 100755*) chmod +x "$work/$f" ;; esac
  done < "$run/repro-files"
}

# repro_alone <work> <base>: the change is the answer key and nothing more (the builder changed
# nothing): attempt_check reads it as no change. Stages the change, as no_change does.
repro_alone() {
  [ -s "$run/repro-files" ] || return 1
  git -C "$1" add -A
  [ "$(gitn -C "$1" diff --cached --no-renames --name-only "$2" -- . ${pdir:+":(exclude)$pdir"} | sort)" = "$(cut -f2 "$run/repro-files" | sort)" ]
}

# repro_rows: result.tsv's row (nothing when the step did not run).
repro_rows() { [ -z "${REPRO_STATE:-}" ] || printf 'repro\t%s\nrepro_files\t%s\n' "$REPRO_STATE" "$(wc -l < "$run/repro-files" 2>/dev/null | tr -d ' ' || echo 0)"; }

# repro_note: the PR's line about the answer key, and the gaps its session named (as inert text).
repro_note() {
  [ -n "${REPRO_STATE:-}" ] || return 0
  if [ -s "$run/repro-files" ]; then
    echo "Reproduce first (\`TP_REPRO\`): $(wc -l < "$run/repro-files" | tr -d ' ') test file(s) were written from the ticket alone before the build ($(cut -f2 "$run/repro-files" | defuse | paste -sd, - | sed 's/,/, /g')); on the base commit they were $REPRO_STATE, and the build could not change them."
  else echo "Reproduce first (\`TP_REPRO\`): $(printf '%s' "$REPRO_STATE" | defuse)."; fi
  [ ! -s "$run/repro-gaps.md" ] || echo "Its session named what the ticket leaves open: $(head -10 "$run/repro-gaps.md" | defuse | paste -sd';' - | sed 's/;/; /g')"
}
