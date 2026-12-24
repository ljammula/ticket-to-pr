#!/bin/sh
set -eu
test "$(go list ./greet)" = example.com/greet/greet
