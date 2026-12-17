#!/usr/bin/env bash
# Private Go modules for the box, which holds no git credentials. When this Mac has GOPRIVATE set,
# it downloads the modules the run's go.mod needs with your own sign-in, before any agent runs, and
# a short box run loads them into the box's module cache. Agents and the gate then get GOPRIVATE
# too, so a private module the agent adds fails to download instead of being asked of a public
# proxy. Only the go.mod of the default branch (or, for --gate-only, your working tree) is read,
# never the agent's, so an agent cannot make this Mac fetch another private repo.
# Sourced by run.sh, never run.

GOMOD_DIR=.ticket-gomod   # in the clone, only while the box loads it

go_private() { if command -v go >/dev/null 2>&1; then go env GOPRIVATE 2>/dev/null; fi; }  # this Mac's GOPRIVATE

# gomod_fetch <work> <dest> <log>: download what <work>'s go.mod needs into this Mac's module cache,
# then copy those files into <dest>, laid out as a GOPROXY=file:// source. The box also reads the
# go.mod of older versions in the module graph, so each one this Mac's download read comes too.
gomod_fetch() {
  local cache f
  cache="$(go env GOMODCACHE)/cache/download"
  (cd "$1" && go mod download -json) > "$3.json" 2> "$3" || {
    jq -r 'select(.Error) | "\(.Path)@\(.Version): \(.Error)"' "$3.json" >> "$3" 2>/dev/null; return 1; }
  (cd "$1" && go mod graph) > "$3.graph" 2>> "$3" || return 1
  while IFS= read -r f; do gomod_copy "$cache" "$f" "$2" || return 1
  done < <(jq -r '.Info, .GoMod, .Zip | select(. != null and . != "")' "$3.json")
  # The cache spells each capital letter as ! and the lower-case letter.
  while IFS= read -r f; do [ ! -f "$f" ] || gomod_copy "$cache" "$f" "$2" || return 1
  done < <(tr ' ' '\n' < "$3.graph" | sort -u | jq -Rr --arg c "$cache" '
    def esc: gsub("(?<u>[A-Z])"; "!" + (.u | ascii_downcase));
    capture("^(?<p>[^@]+)@(?<v>v[^@]+)$") | "\($c)/\(.p | esc)/@v/\(.v | esc).mod"')
}

# gomod_copy <cache> <file> <dest>: copy one cache file to the same place under <dest>.
gomod_copy() {
  case "$2" in "$1"/*) ;; *) return 0 ;; esac
  mkdir -p "$3/$(dirname "${2#"$1"/}")" && cp "$2" "$3/${2#"$1"/}"
}

# gomod_load <work> <run> <net> <name>: the private-module step before the agent and the gate.
# Nothing when this Mac has no GOPRIVATE or the repo no go.mod. Fails when the download fails.
gomod_load() {
  local work="$1" run="$2" gp; gp="$(go_private)"
  [ -n "$gp" ] && [ -f "$work/go.mod" ] || return 0
  rm -rf "${work:?}/$GOMOD_DIR"
  gomod_fetch "$work" "$work/$GOMOD_DIR" "$run/gomod.log" || { rm -rf "${work:?}/$GOMOD_DIR"
    tail -5 "$run/gomod.log" >&2; say "could not download the Go modules on this Mac (GOPRIVATE=$gp); log $run/gomod.log"; return 1; }
  mkdir -p "$run/gomod-home"
  # Only the copied files: no other proxy, so nothing is asked of a public one.
  box "$4" "$work" "$run/gomod-home" "$3" 600 -e "GOPROXY=file:///work/$GOMOD_DIR" -e "GONOSUMDB=$gp" \
    -e GOTOOLCHAIN=local -- go mod download >> "$run/gomod.log" 2>&1 || {
    rm -rf "${work:?}/$GOMOD_DIR"; tail -5 "$run/gomod.log" >&2; say "could not load the Go modules into the box; log $run/gomod.log"; return 1; }
  rm -rf "${work:?}/$GOMOD_DIR"
}
