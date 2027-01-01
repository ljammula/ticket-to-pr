#!/usr/bin/env bash
# This repo's own check: the gate (scripts/check.sh) runs it as one of its steps. One line for each
# violation, with what to write instead, and nothing that changes from run to run, such as a count or a time.
cd "$(dirname "$0")/.." || exit 1
! grep -rnE --include='*.py' '(^|[^[:alnum:]_.])print\(' src \
  | sed -E 's/^([^:]*:[0-9]+:).*/\1 no print() in the package: return the text and let the caller print it/' \
  | grep .
