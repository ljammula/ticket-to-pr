#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # main_learn's variables (learn.sh): run, snapshot, base, stamp, url
# --learn's check: one a run, in place of a rule that code can hold. checks.py puts it together and judges it.

CHECK_SECS=60   # for one run of the check

# In the box, for each <label>:<commit>:<script's blob>:<seconds>: the status, whether the check changed a file, and
# what it printed. The script is tracked, as it will be: a check that searches what git knows also meets its own text.
# shellcheck disable=SC2016  # expanded in the box
CHECK_BOX='d="$(mktemp -d)"
state() { git status --porcelain --ignored -uall; git diff | cksum; }
for e; do
  IFS=: read -r label c blob secs <<< "$e"
  git checkout -qf --detach "$c" && git clean -qffdx && rm -rf scripts/check-repo.sh && mkdir -p scripts &&
    git cat-file blob "$blob" > scripts/check-repo.sh && chmod +x scripts/check-repo.sh && git add -f scripts/check-repo.sh || continue
  state > "$d/was"; st=0
  timeout --kill-after=5 "$secs" ./scripts/check-repo.sh > "$d/out" 2>&1 < /dev/null || st=$?
  state > "$d/is"; cmp -s "$d/was" "$d/is" && changed=0 || changed=1
  echo "TP-CHECK $label $st $changed $(head -c 200000 "$d/out" | base64 | tr -d "\n")"
done'

learn_check_py() {
  python3 -I -B -c 'import sys
sys.path.insert(0, sys.argv[1])
import checks
getattr(checks, sys.argv[2])(*sys.argv[3:])' "$HERE/lib" "$@"
}

# learn_check_off: why this run suggests rules only, or nothing. An open check PR's text goes to <run>, so that its
# lesson is not suggested again. --no-pr looks for none, as for rules.
learn_check_off() {
  local why link st=0
  why="$(learn_check_py off "$snapshot" "$base" 2>/dev/null)" || why="its gate could not be read"
  if [ -z "$why" ] && [ "$open_pr" = 1 ]; then
    link="$(learn_open check)" || st=$?
    case "$st" in 0) why="a check PR is already open: $link" ;; 3) ;; *) return 1 ;; esac
  fi
  [ -z "$why" ] || echo "$why"
}

# learn_check_test: run the draft on the PRs' own code, in a box with no network and no sign-in. Whatever goes
# wrong drops the check and leaves its rule.
learn_check_test() {
  local pr tree="$run/check-tree-box" c n=0 new old whole runs=()
  while read -r pr; do
    git_net "$snapshot" fetch -q --no-tags origin "+refs/pull/$pr/head:refs/tp/pr/$pr" 2>>"$run/check.err" || true
  done < <(learn_check_py sources "$run")
  learn_check_py plan "$run" "$snapshot" "$base" 2>>"$run/check.err" || return 1
  [ -s "$run/check-commits" ] || return 0
  say "Running its check on the code of the PRs it cites"
  while read -r c; do
    n=$((n + 1)); git -C "$snapshot" update-ref "refs/tp/check/$n" "$c" || return 1
  done < "$run/check-commits"
  git init -q "$tree" && git -C "$tree" fetch -q --no-tags "$snapshot" '+refs/tp/check/*:refs/tp/check/*' || return 1
  attr_base "$tree" "$base"
  git -C "$tree" checkout -q --detach "$base" || return 1
  new="$(git -C "$tree" hash-object -w --stdin < "$run/check-new.sh")" && old="$(git -C "$tree" hash-object -w --stdin < "$run/check-old.sh")" &&
    whole="$(git -C "$tree" hash-object -w --stdin < "$run/check-whole.sh")" || return 1
  while read -r c; do runs+=("$c:$c:$new:$CHECK_SECS"); done < "$run/check-commits"
  runs+=("old:$base:$old:$((CHECK_SECS * 5))" "whole:$base:$whole:$((CHECK_SECS * 6))")   # those may build the repo first
  mkdir -p "$run/check-home"
  BOX_CACHE="" box "tp-check-$stamp" "$tree" "$run/check-home" none $((CHECK_SECS * 11 + n * 30)) -- \
    bash -c "$CHECK_BOX" check "${runs[@]}" > "$run/check.log" 2>>"$run/check.err" || true
  rm_tree "$tree" && rm_tree "$run/check-home" || return 1
  learn_check_py judge "$run" "$snapshot" "$base" 2>>"$run/check.err"
}

# learn_check_step: after the proposals. A failure of the test itself never costs the rules.
learn_check_step() {
  jq -e 'any(.rules[]; .check)' "$run/input.json" >/dev/null || return 0
  learn_check_test >> "$run/report" ||
    learn_check_py drop "$run" "it could not be tested (see check.err)" >> "$run/report" ||
    die "--learn could not read its own proposals"
}

learn_check_preview() {
  local d="$run/check-parts" check="$run/check.json" pr n
  mkdir "$d"
  {
    TP_PR_READY=0 pr_draft_note
    echo "This adds code that a model wrote. Every gate run of this repo will run it, so read it before you merge."
    echo "To turn it down, close this PR: it is not suggested again."
  } > "$d/lead"
  {
    while read -r pr; do printf '[Source PR %s](%s/pull/%s)\n\n' "$pr" "$url" "$pr"; done < <(jq -r '.prs | unique | .[]' "$check")
    jq -r .text "$check" > "$d/block"; inert "$d/block"; echo
    echo "### Tested on those PRs"; echo
    jq -r '.proof[] | "PR \(.pr), \(.commit[:12]) is flagged:\n  \(.line)\nThe PR as merged, \(.fix[:12]), has that no more, and adds nothing the check flags."' "$check" > "$d/block"
    inert "$d/block"; echo
    n="$(jq .violations "$check")"
    if [ "$n" = 0 ]; then echo "Nothing in today's code breaks it."
    else
      echo "### In today's code: $n"; echo
      echo "These do not fail the gate: it stops only new ones."; echo
      jq -r '.today[]' "$check" > "$d/block"; inert "$d/block"
      [ "$n" -le 20 ] || { echo; echo "$((n - 20)) more not shown."; }
    fi
  } > "$d/summary"
  echo "The runner ran this check alone, with no network, on the commits above. The repo's gate did not run." > "$d/verify"
  template_at "$snapshot" "$base" > "$d/template"
  pr_body "$d" "$d/template"
  jq -r --arg mark "$(cat "$run/mark")" '"\n<!-- ticket-to-pr learn: \($mark) \([.rule] | tojson | @base64) -->"' "$check"
}

learn_check_save() {
  [ -s "$run/check-pending.patch" ] || return 1
  learn_check_preview > "$run/check-pending.md" || die "--learn could not write the check's PR text"
  mv "$run/check-pending.md" "$run/check.md"
  mv "$run/check-pending.patch" "$run/check.patch"
  say "Saved $run/check.patch and $run/check.md"
}
