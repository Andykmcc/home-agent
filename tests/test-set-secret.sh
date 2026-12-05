#!/usr/bin/env bash
# Tests scripts/set-secret.sh against a throwaway .env on the NAS.
# Usage: bash tests/test-set-secret.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }

export HERMES_ENV_PATH="/tmp/hermes-test-$$.env"
trap 'nas sudo rm -f "$HERMES_ENV_PATH"' EXIT
log=$(mktemp)

fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
expect() { # expect <name> <condition-command...>
  local name=$1; shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}
set_secret() { # set_secret <value> <name> ; returns script's exit code
  printf '%s\n' "$1" | scripts/set-secret.sh "$2" >>"$log" 2>&1
}
remote_hash() { nas "sudo sha256sum '$HERMES_ENV_PATH' 2>/dev/null | cut -d' ' -f1"; }
count_lines() { nas "sudo grep -c '^$1=' '$HERMES_ENV_PATH'"; }

[[ -x scripts/set-secret.sh ]] || { echo "FAIL scripts/set-secret.sh exists and is executable"; exit 1; }

set_secret 'sk-or-v1-abc123' OPENROUTER_API_KEY
expect "valid value exits 0" test $? -eq 0
expect "line written" nas "sudo grep -qx 'OPENROUTER_API_KEY=sk-or-v1-abc123' '$HERMES_ENV_PATH'"
expect "mode 600 owner 568:568" test "$(nas "sudo stat -c '%a %u:%g' '$HERMES_ENV_PATH'")" = "600 568:568"

set_secret '123456789012345678,987654321098765432' DISCORD_ALLOWED_USERS
expect "comma-separated IDs accepted" test $? -eq 0

set_secret 'sk-or-v1-def456' OPENROUTER_API_KEY
expect "second set exits 0" test $? -eq 0
expect "exactly one OPENROUTER_API_KEY line" test "$(count_lines OPENROUTER_API_KEY)" = "1"
expect "line holds the newest value" nas "sudo grep -qx 'OPENROUTER_API_KEY=sk-or-v1-def456' '$HERMES_ENV_PATH'"
expect "other secrets kept" nas "sudo grep -qx 'DISCORD_ALLOWED_USERS=123456789012345678,987654321098765432' '$HERMES_ENV_PATH'"

before=$(remote_hash)
for bad in 'has space' 'a$b' "a'b" 'a#b' 'a"b' ''; do
  set_secret "$bad" OPENROUTER_API_KEY
  expect "rejects value [$bad] with exit 1" test $? -eq 1
done
printf 'line1\nline2\n' | scripts/set-secret.sh OPENROUTER_API_KEY >>"$log" 2>&1
expect "rejects multi-line value with exit 1" test $? -eq 1
expect "file unchanged after rejected values" test "$(remote_hash)" = "$before"

set_secret 'x' NOT_A_SECRET
expect "rejects unknown name with exit 1" test $? -eq 1

out=$(HERMES_ENV_PATH="/nonexistent-$$/x.env" bash -c "printf 'x\n' | scripts/set-secret.sh OPENROUTER_API_KEY" 2>&1)
expect "missing data dir exits 1" test $? -eq 1
expect "missing data dir says to run deploy.sh" grep -q 'run ./deploy.sh first' <<<"$out"

NAS_HOST=andy@192.0.2.1 bash -c "printf 'x\n' | scripts/set-secret.sh OPENROUTER_API_KEY" >>"$log" 2>&1
expect "unreachable NAS exits 2" test $? -eq 2

expect "values never printed" bash -c "! grep -Eq 'abc123|def456|987654321098765432' '$log'"

rm -f "$log"
[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
