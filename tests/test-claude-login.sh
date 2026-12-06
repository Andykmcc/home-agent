#!/usr/bin/env bash
# Tests scripts/claude-login.sh's checks. The sign-in itself is interactive, so it
# isn't run here. Usage: bash tests/test-claude-login.sh
set -uo pipefail
cd "$(dirname "$0")/.."
fails=0
expect() { local name=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }

[[ -x scripts/claude-login.sh ]] || { echo "FAIL scripts/claude-login.sh exists and is executable"; exit 1; }

# Both are refused before any SSH (an unreachable host would give exit 2).
NAS_HOST=andy@192.0.2.1 scripts/claude-login.sh --bogus </dev/null >/dev/null 2>&1
expect "unknown option exits 1" test $? -eq 1
out=$(NAS_HOST=andy@192.0.2.1 scripts/claude-login.sh </dev/null 2>&1); rc=$?
expect "no terminal exits 1" test $rc -eq 1
expect "no terminal says it needs one" grep -q "terminal" <<<"$out"

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
