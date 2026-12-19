#!/usr/bin/env bash
# shellcheck disable=SC2034  # the settings config_apply sets are read by box.sh, redbase.sh, memory.sh and review.sh
# The local runner's settings, resolved in one place (config_resolve), each from the first of:
#   1. a flag: --agent, --model
#   2. your shell's environment (a variable set there, even empty, wins)
#   3. <repo>/.ticket-to-pr/config: this repo's (in your checkout, as .ticket-to-pr/memory is)
#   4. ${XDG_CONFIG_HOME:-~/.config}/ticket-to-pr/config: yours, for every repo on this machine
#   5. the runner's default
# Each run of tickets starts by printing what it chose and where from (config_say), such as
#   review model: gpt-6-luna (from repo config)
# Sourced by run.sh, never run.
#
# The files: one KEY=value a line; blank lines and lines starting with # are skipped. install.sh
# writes both with every setting commented out (yours once, when it is missing), and never replaces
# either, so a repo follows your file until a line in its own says otherwise.
#
# Only the settings in CONFIG: which agents and models, the review, time limits, red on base and
# memory. What loosens the box (TP_EGRESS, TP_UPSTREAM_PROXY, the caches, TP_PR_READY, TP_IMAGE,
# TP_CA_DIR, TP_HOME) stays a setting of your shell, on this machine: a committed file must not be able
# to switch off the lock for everyone who runs the repo. A value is a plain word (letters, digits,
# . _ : / -), never a secret: the repo's file may be committed, and the agent's box may read it. The
# agent cannot change it: the guard refuses any change under .ticket-to-pr/ (local/lib/guard.sh).
#
# Adding a setting is one line here: "<variable>|<default>|<name on the terminal>|<flag, if any>".
CONFIG=(
  "TP_AGENT|claude|agent|--agent"
  "TP_MODEL||model|--model"
  "TP_REVIEW_AGENT||review agent|"
  "TP_REVIEW_MODEL||review model|"
  "TP_REVIEW_BLOCK|high|review block|"
  "TP_REVIEW_TIMEOUT|900|review timeout|"
  "TP_AGENT_TIMEOUT|3600|agent timeout|"
  "TP_GATE_TIMEOUT|1800|gate timeout|"
  "TP_RED_ON_BASE|warn|red on base|"
  "TP_MEMORY|off|memory|"
)

# config_keys: the variables, one a line.
config_keys() { local c; for c in "${CONFIG[@]}"; do printf '%s\n' "${c%%|*}"; done; }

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
# given twice. No file: nothing.
# shellcheck disable=SC2094  # config_line only names the file, in its errors
config_read() {
  local f="$1" n=0 line kv k seen=" "
  [ -e "$f" ] || [ -L "$f" ] || return 0
  { [ -f "$f" ] && { [ "$3" = 1 ] || [ ! -L "$f" ]; }; } || die "$f is not a plain file"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1)); kv="$(config_line "$f" "$n" "$line")" || exit 1
    [ -n "$kv" ] || continue
    k="${kv%%$'\t'*}"
    case "$seen" in *" $k "*) die "$f line $n: $k is set twice" ;; esac
    seen="$seen$k "
    printf -v "$2$k" '%s' "${kv#*$'\t'}"
  done < "$f"
}

# config_resolve <repo or ""> [<flag prefix>]: every setting in CONFIG, exported, from the first layer
# that has it (the list at the top), its source in CFG_SRC_<KEY>; then config_apply. A flag's value is
# in <prefix><KEY> (default FLAG_: FLAG_TP_MODEL), set only when the flag was given.
config_resolve() {
  local c k def flag v src p var
  for k in $(config_keys); do unset "CFG_REPO_$k" "CFG_GLOBAL_$k"; done
  [ -z "$1" ] || config_read "$1/.ticket-to-pr/config" CFG_REPO_ 0
  config_read "$(config_global)" CFG_GLOBAL_ 1
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k def _ flag <<< "$c"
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
  cfg_to RED_ON_BASE TP_RED_ON_BASE; cfg_to MEMORY TP_MEMORY
  cfg_to REVIEW_AGENT TP_REVIEW_AGENT; cfg_to REVIEW_BLOCK TP_REVIEW_BLOCK; cfg_to REVIEW_TIMEOUT TP_REVIEW_TIMEOUT
}
# cfg_to <library variable> <setting>: the setting's value into the variable, unless it is the default.
cfg_to() { local s="CFG_SRC_$2"; [ "${!s:-default}" = default ] || printf -v "$1" '%s' "${!2}"; }

# config_say: each setting config_resolve chose and where from, one a line, on the terminal
# ("review model: gpt-6-luna (from repo config)"). The review's model, block and time limit only when
# a reviewer is set; an empty model is the agent's own.
config_say() {
  local c k name src v
  for c in "${CONFIG[@]}"; do
    IFS='|' read -r k _ name _ <<< "$c"
    case "$k" in TP_REVIEW_BLOCK|TP_REVIEW_TIMEOUT|TP_REVIEW_MODEL) [ -n "${TP_REVIEW_AGENT:-}" ] || continue ;; esac
    src="CFG_SRC_$k"; src="${!src:-default}"; v="${!k:-}"
    case "$k|$v" in TP_MODEL\||TP_REVIEW_MODEL\|) v="the agent's own" ;; TP_REVIEW_AGENT\|) v="none (no review)" ;; esac
    say "$name: $v ($([ "$src" = default ] && echo default || echo "from $src"))"
  done
}
