#!/usr/bin/env bash
# shellcheck disable=SC2034  # the settings config_apply sets are read by box.sh, redbase.sh, memory.sh and review.sh
# The local runner's settings, resolved in one place (config_resolve), each from the first of:
#   1. a flag: --agent, --model
#   2. your shell's environment (a variable set there, even empty, wins)
#   3. <repo>/.ticket-to-pr/config: this repo's (in your checkout, as .ticket-to-pr/plans is)
#   4. ${XDG_CONFIG_HOME:-~/.config}/ticket-to-pr/config: yours, for every repo on this machine
#   5. the runner's default
# Each run of tickets starts by printing what it chose and where from (config_say), such as
#   review model: gpt-6-luna (from repo config)
# Sourced by run.sh and live.sh, never run.
#
# The files: one KEY=value a line; blank lines and lines starting with # are skipped. install.sh
# writes both with every setting commented out (yours once, when it is missing), and never replaces
# either, so a repo follows your file until a line in its own says otherwise.
#
# Only the settings in CONFIG: which agents and models, planning, the review, time limits, the box's
# memory, red on base and lessons. What loosens the box (TP_EGRESS, TP_LOGIN_RELAY, TP_UPSTREAM_PROXY, the caches,
# TP_PR_READY, TP_IMAGE, TP_CA_DIR, TP_HOME) stays a setting of your shell, on this machine: a
# committed file must not be able to switch off the lock for everyone who runs the repo. A value is
# a plain word (letters, digits, . _ : / -), never a secret: the repo's file may be committed, and the
# agent's box may read it. The agent cannot change it: the guard refuses any change under
# .ticket-to-pr/ (local/lib/guard.sh).
#
# Some settings depend on the ticket's size, its "size:" line (easy, medium or hard; medium when it
# has none): a file or your shell may set one for every size (TP_REVIEW_FIX=1) or for one size
# (TP_REVIEW_FIX_HARD=2), and within a layer the size's own wins. They are resolved for each ticket
# (config_size), which prints the size and each such value with its source. TP_PLAN is one: a
# ticket's own plan: line wins over it (plan_mode, local/lib/plan.sh).
#
# Adding a setting is one line here: "<variable>|<default>|<name on the terminal>|<flag, if any>|
# <defaults per size, for a setting that depends on the size>|<its old name, if it was renamed>". An old name
# still works, in every layer and per size (only a setting that depends on the size can have one so far). Within a layer
# the size's own key wins, then the new name over the old; a file that sets both names of one key is refused.
CONFIG=(
  "TP_AGENT|claude|agent|--agent"
  "TP_MODEL||model|--model"
  "TP_REVIEW_AGENT||review agent|"
  "TP_REVIEW_MODEL||review model|"
  "TP_REVIEW_BLOCK|high|review block|"
  "TP_REVIEW_TIMEOUT|900|review timeout|"
  "TP_REVIEW_FENCE|warn|review fix fence|"
  "TP_REVIEW_FENCE_SLACK|10|review fence slack|"
  "TP_PLAN|review|plan||easy=skip medium=review hard=review"
  "TP_REVIEW|on|review||easy=on medium=on hard=on"
  "TP_REVIEW_FIX|1|review fix rounds||easy=0 medium=1 hard=2"
  "TP_GATE_RETRIES|1|gate retries||easy=1 medium=1 hard=1"
  "TP_TESTS_FIRST|off|reproduce first||easy=off medium=off hard=off|TP_REPRO"
  "TP_AGENT_TIMEOUT|3600|agent timeout|"
  "TP_GATE_TIMEOUT|1800|gate timeout|"
  "TP_BOX_MEMORY|3g|box memory|"
  "TP_BOX_WAIT|on|box wait|"
  "TP_BOX_CPUS||box cpus|"
  "TP_RED_ON_BASE|warn|red on base|"
  "TP_MEMORY|off|lessons|"
  "TP_EDIT_CHECK|off|edit check|"
  "TP_EXPLORE|off|explorer|"
)

SIZES="easy medium hard"

# config_keys: the variables a file may set, one a line: each setting, and for one that depends on the
# size, its <KEY>_EASY, _MEDIUM and _HARD too; then the same for its old name.
config_keys() {
  local c k z sized old
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k _ _ _ sized old <<< "$c"
    for k in "$k" $old; do
      printf '%s\n' "$k"
      [ -z "$sized" ] || for z in $SIZES; do printf '%s_%s\n' "$k" "$(printf '%s' "$z" | tr '[:lower:]' '[:upper:]')"; done
    done
  done
}

# config_old <KEY>: the setting's old name; nothing for one that was never renamed.
config_old() { local c k old; for c in "${CONFIG[@]}"; do IFS='|' read -r k _ _ _ _ old <<< "$c"; [ "$k" != "$1" ] || { printf '%s' "$old"; return; }; done; }

# config_now <key>: the key under its setting's name now (TP_REPRO_HARD: TP_TESTS_FIRST_HARD); any other key as it is.
config_now() {
  local c k old
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k _ _ _ _ old <<< "$c"
    [ -n "$old" ] || continue
    case "$1" in "$old"|"$old"_EASY|"$old"_MEDIUM|"$old"_HARD) printf '%s' "$k${1#"$old"}"; return ;; esac
  done
  printf '%s' "$1"
}

# config_sized <KEY>: the setting's defaults per size ("easy=0 medium=1 hard=2"); nothing for one that does not depend on it.
config_sized() { local c; for c in "${CONFIG[@]}"; do [ "${c%%|*}" != "$1" ] || { IFS='|' read -r _ _ _ _ c _ <<< "$c"; printf '%s' "$c"; return; }; done; }

# config_global: the path of your own settings file.
config_global() { printf '%s/ticket-to-pr/config' "${XDG_CONFIG_HOME:-$HOME/.config}"; }

# config_line <file> <line number> <line>: "KEY<tab>value" for a setting line, nothing for a blank or
# comment line; dies, naming the line, on anything else.
config_line() {
  local l="${3%$'\r'}" k v
  l="${l#"${l%%[![:space:]]*}"}"; l="${l%"${l##*[![:space:]]}"}"
  case "$l" in ''|'#'*) return 0 ;; *=*) ;; *) die "$1 line $2: KEY=value expected" ;; esac
  k="${l%%=*}"; v="${l#*=}"
  k="${k%"${k##*[![:space:]]}"}"; v="${v#"${v%%[![:space:]]*}"}"
  case "$v" in \"*\"|\'*\') v="${v:1:${#v}-2}" ;; esac
  case $'\n'"$(config_keys)"$'\n' in *$'\n'"$k"$'\n'*) ;;
    *) die "$1 line $2: '$(printf '%s' "$k" | term_text)' is not a setting this file takes (it takes $(config_keys | paste -sd, - | sed 's/,/, /g')); the network lock, caches, drafts and the image are your shell's only" ;;
  esac
  case "$v" in *[!A-Za-z0-9._:/-]*) die "$1 line $2: $k takes a plain word (letters, digits, . _ : / -)" ;; esac
  case "$k|$v" in *_TIMEOUT\|*[!0-9]*|*_TIMEOUT\|) die "$1 line $2: $k takes seconds, such as 900" ;; esac
  printf '%s\t%s\n' "$k" "$v"
}

# config_read <file> <prefix> <links 0|1>: each setting of <file> into <prefix><KEY> (CFG_REPO_TP_MODEL).
# Dies on a file that is not a file (or a link, unless <links> is 1), a line it cannot take, or a key
# given twice, by its old name too. No file: nothing.
# shellcheck disable=SC2094  # config_line only names the file, in its errors
config_read() {
  local f="$1" n=0 line kv k now seen=" "
  [ -e "$f" ] || [ -L "$f" ] || return 0
  { [ -f "$f" ] && { [ "$3" = 1 ] || [ ! -L "$f" ]; }; } || die "$f is not a plain file"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1)); kv="$(config_line "$f" "$n" "$line")" || exit 1
    [ -n "$kv" ] || continue
    k="${kv%%$'\t'*}"; now="$(config_now "$k")"
    case "$seen" in
      *" $k "*) die "$f line $n: $k is set twice" ;;
      *" $now="*) die "$f line $n: $now is set twice, once by its old name: keep $now" ;;
    esac
    seen="$seen$k $now= "
    printf -v "$2$k" '%s' "${kv#*$'\t'}"
  done < "$f"
}

# config_resolve <repo or ""> [<flag prefix>]: every setting in CONFIG, exported, from the first layer
# that has it (the list at the top), its source in CFG_SRC_<KEY>; then config_apply. A flag's value is
# in <prefix><KEY> (default FLAG_: FLAG_TP_MODEL), set only when the flag was given.
config_resolve() {
  local c k def flag v src p var sized
  for k in $(config_keys); do unset "CFG_REPO_$k" "CFG_GLOBAL_$k"; done
  [ -z "$1" ] || config_read "$1/.ticket-to-pr/config" CFG_REPO_ 0
  config_read "$(config_global)" CFG_GLOBAL_ 1
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k def _ flag sized _ <<< "$c"
    [ -z "$sized" ] || continue   # resolved for each ticket, by its size (config_size)
    v="$def" src=default
    for p in "${2:-FLAG_}$k:$flag flag" "$k:your shell" "CFG_REPO_$k:repo config" "CFG_GLOBAL_$k:global config"; do
      var="${p%%:*}"
      [ -n "${!var+x}" ] || continue
      v="${!var}" src="${p#*:}"; break
    done
    export "$k=$v"; printf -v "CFG_SRC_$k" '%s' "$src"
  done
  config_apply
}

# config_apply: the runner's settings that the libraries read when sourced (box.sh, redbase.sh,
# memory.sh, review.sh), read again from those config_resolve did not leave at their default.
config_apply() {
  cfg_to AGENT_TIMEOUT TP_AGENT_TIMEOUT; cfg_to GATE_TIMEOUT TP_GATE_TIMEOUT
  cfg_to BOX_MEMORY TP_BOX_MEMORY; cfg_to ROOM_WAIT TP_BOX_WAIT; cfg_to BOX_CPUS TP_BOX_CPUS
  cfg_to RED_ON_BASE TP_RED_ON_BASE; cfg_to MEMORY TP_MEMORY; cfg_to EDIT_CHECK TP_EDIT_CHECK; cfg_to EXPLORE TP_EXPLORE
  cfg_to REVIEW_AGENT TP_REVIEW_AGENT; cfg_to REVIEW_BLOCK TP_REVIEW_BLOCK; cfg_to REVIEW_TIMEOUT TP_REVIEW_TIMEOUT
  cfg_to REVIEW_FENCE TP_REVIEW_FENCE; cfg_to REVIEW_FENCE_SLACK TP_REVIEW_FENCE_SLACK
}
# cfg_to <library variable> <setting>: the setting's value into the variable, unless it is the default.
cfg_to() { local s="CFG_SRC_$2"; [ "${!s:-default}" = default ] || printf -v "$1" '%s' "${!2}"; }

# config_say: each setting config_resolve chose and where from, one a line, on the terminal
# ("review model: gpt-6-luna (from repo config)"). The review's model, block and time limit only when
# a reviewer is set; an empty model is the agent's own.
config_say() {
  local c k name src v sized
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k _ name _ sized _ <<< "$c"
    [ -z "$sized" ] || continue   # said for each ticket (config_size)
    case "$k" in TP_REVIEW_BLOCK|TP_REVIEW_TIMEOUT|TP_REVIEW_MODEL|TP_REVIEW_FENCE*) [ -n "${TP_REVIEW_AGENT:-}" ] || continue ;; esac
    src="CFG_SRC_$k"; src="${!src:-default}"; v="${!k:-}"
    case "$k|$v" in TP_MODEL\||TP_REVIEW_MODEL\|) v="the agent's own" ;; TP_REVIEW_AGENT\|) v="none (no review)" ;; TP_BOX_CPUS\|) v="all the VM's cores" ;; esac
    say "$name: $v ($([ "$src" = default ] && echo default || echo "from $src"))"
  done
}

# ticket_size <ticket>: its "size:" line (easy, medium or hard, any case), or medium when it has none;
# fails, printing why, on any other value.
ticket_size() {
  local z; z="$(sed -n 's/^size:[[:space:]]*//p' "$1" | head -1 | tr -d '\r' | tr '[:upper:]' '[:lower:]')"
  z="${z%%#*}"   # a comment after it, as the ticket template has
  z="${z%"${z##*[![:space:]]}"}"
  case "$z" in '') echo medium ;; easy|medium|hard) echo "$z" ;; *) printf 'its size: is %s; it takes easy, medium or hard' "$(printf '%s' "$z" | term_text)"; return 1 ;; esac
}

# config_value <KEY> <size>: "<value><tab><source>" for a setting that depends on the size, for a
# ticket of that size: from the first layer that sets it (your shell, the repo's file, yours; in each,
# <KEY>_<SIZE> before <KEY>, and each before its old name), else the size's default. The source names the key
# as it was set. The files are config_resolve's.
config_value() {
  local k="$1" z="$2" Z old p var n
  Z="$(printf '%s' "$z" | tr '[:lower:]' '[:upper:]')"
  old="$(config_old "$k")"
  for p in ":your shell" "CFG_REPO_:repo config" "CFG_GLOBAL_:global config"; do
    for n in "${k}_$Z" ${old:+"${old}_$Z"} "$k" $old; do
      var="${p%%:*}$n"
      [ -n "${!var+x}" ] || continue
      printf '%s\t%s\n' "${!var}" "from ${p#*:}: $n"; return
    done
  done
  printf '%s\t%s\n' "$(config_sized "$k" | tr ' ' '\n' | sed -n "s/^$z=//p")" "default for $z"
}

# config_size <size> [<from>]: each setting that depends on the size, for a ticket of that size, into
# its library variable (REVIEW_ON, REVIEW_FIX, GATE_RETRIES, REPRO_ON; TP_PLAN is only checked: a
# ticket's own plan: line wins, plan_mode), from config_value; prints the size (<from>: "from the
# ticket" or "default") and each value with its source.
config_size() {
  local z="$1" c k name sized vs v
  say "size: $z (${2:-from the ticket})"
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k _ name _ sized _ <<< "$c"
    [ -n "$sized" ] || continue
    vs="$(config_value "$k" "$z")"; v="${vs%%$'\t'*}"
    config_sized_set "$k" "$v" || return 1
    case "$k" in TP_PLAN) continue ;; TP_REVIEW|TP_REVIEW_FIX) [ -n "${REVIEW_AGENT:-}" ] || continue ;; esac
    say "$name: $v (${vs#*$'\t'})"
  done
}

# config_sized_set <KEY> <value>: a size's value into its library variable, checked; fails, with why
# in CONFIG_ERR.
config_sized_set() {
  case "$1|$2" in
    TP_REVIEW\|on|TP_REVIEW\|off) REVIEW_ON="$2" ;;
    TP_REVIEW_FIX\|[0-3]) REVIEW_FIX="$2" ;;
    TP_GATE_RETRIES\|[0-2]) GATE_RETRIES="$2" ;;
    TP_TESTS_FIRST\|on|TP_TESTS_FIRST\|off) REPRO_ON="$2" ;;
    TP_PLAN\|review|TP_PLAN\|auto|TP_PLAN\|skip) ;;   # read by plan_mode, for each ticket
    TP_PLAN\|*) CONFIG_ERR="TP_PLAN takes review, auto or skip, not '$2'"; return 1 ;;
    TP_TESTS_FIRST\|*) CONFIG_ERR="TP_TESTS_FIRST (old name: TP_REPRO) takes on or off, not '$2'"; return 1 ;;
    TP_REVIEW\|*) CONFIG_ERR="TP_REVIEW takes on or off, not '$2'"; return 1 ;;
    TP_REVIEW_FIX\|*) CONFIG_ERR="TP_REVIEW_FIX takes 0 to 3 rounds, not '$2'"; return 1 ;;
    *) CONFIG_ERR="TP_GATE_RETRIES takes 0 to 2, not '$2'"; return 1 ;;
  esac
}
