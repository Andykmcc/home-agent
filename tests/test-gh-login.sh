#!/usr/bin/env bash
# Tests scripts/gh-login.sh. The token checks run anywhere; the live check needs
# Hermes running an image with gh and no GitHub login yet.
# Usage: bash tests/test-gh-login.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }
fails=0
expect() { local name=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }
login() { printf '%s\n' "$1" | NAS_HOST=${2:-$NAS_HOST} scripts/gh-login.sh 2>&1; }

[[ -x scripts/gh-login.sh ]] || { echo "FAIL scripts/gh-login.sh exists and is executable"; exit 1; }

# Bad tokens are refused before any SSH (an unreachable host would give exit 2).
for bad in "" "not-a-token" 'github_pat_abc;rm' "ghp_abc def"; do
  out=$(login "$bad" andy@192.0.2.1); rc=$?
  expect "refuses '$bad' with exit 1" test $rc -eq 1
done

# Reachability
out=$(login "github_pat_$(printf 'A%.0s' {1..40})" andy@192.0.2.1); rc=$?
expect "unreachable NAS exits 2" test $rc -eq 2

# Live: GitHub rejects a made-up token, nothing is stored, the token is never echoed
c=ix-hermes-hermes-1
if ! nas "sudo docker exec $c sh -c 'command -v gh'" >/dev/null 2>&1; then
  echo "SKIP live checks: the running Hermes image has no gh yet"
elif nas "sudo docker exec $c test -e /opt/data/home/.config/gh/hosts.yml"; then
  echo "SKIP live checks: a GitHub login already exists"
else
  fake="github_pat_11FAKE0000$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 70)"
  out=$(login "$fake"); rc=$?
  expect "made-up token exits 1" test $rc -eq 1
  expect "token never printed" bash -c "! grep -qF '$fake' <<<\"\$1\"" _ "$out"
  expect "no login file written" bash -c "! ssh -o BatchMode=yes '$NAS_HOST' 'sudo docker exec $c test -e /opt/data/home/.config/gh/hosts.yml'"
fi

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
