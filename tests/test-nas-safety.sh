#!/usr/bin/env bash
# Root-side operations must not follow links, hardlinks or FIFOs that the agent
# could plant in its own 568-owned folder. Simulates the agent with sudo on the
# NAS, then checks that a root-owned canary file is neither changed nor leaked.
# Only runs before the app exists (it plants files in the real data dir).
# Usage: bash tests/test-nas-safety.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }
APP_DIR=/mnt/primary-disk/hermes
DATA="$APP_DIR/data"
T="$APP_DIR/.safety-test-$$"          # 568-owned and not sticky, like $DATA
CANARY="$APP_DIR/.canary-$$"
CANARY_TEXT="CANARY-$$-do-not-leak"
export HERMES_ENV_PATH="$T/.env"

fails=0
expect() { local name=$1; shift; if "$@"; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }
canary_ok() { [[ $(nas "sudo cat '$CANARY'; sudo stat -c '%u:%g:%a' '$CANARY'") == "$CANARY_TEXT"$'\n'"0:0:600" ]]; }
no_leak() { ! grep -q "$CANARY_TEXT" <<<"$1"; }
reset() { nas "sudo rm -rf '$T' '$DATA/config.yaml' && sudo install -d -o 568 -g 568 -m 750 '$T'"; }
cleanup() {
  nas "sudo rm -rf '$T' '$DATA/config.yaml'"
  ./deploy.sh --yes >/dev/null 2>&1   # pushes a fresh config.yaml; stops at the secrets gate
  nas "sudo rm -rf '$T' '$CANARY'"
}

[[ $(nas "sudo midclt call app.query '[[\"name\",\"=\",\"hermes\"]]'") == "[]" ]] \
  || { echo "SKIP: app 'hermes' exists; safety tests only run before first deploy"; exit 0; }
trap cleanup EXIT
nas "echo '$CANARY_TEXT' | sudo tee '$CANARY' >/dev/null && sudo chmod 600 '$CANARY'"

# set-secret: .env is a symlink to a root file
reset; nas "sudo ln -s '$CANARY' '$T/.env'"
out=$(printf 'sk-or-v1-x\n' | scripts/set-secret.sh OPENROUTER_API_KEY 2>&1); rc=$?
expect "set-secret refuses symlinked .env (exit 1)" test $rc -eq 1
expect "set-secret leaves canary intact" canary_ok
expect "set-secret does not leak canary" no_leak "$out"
expect "set-secret leaves the link alone" nas "sudo test -L '$T/.env'"

# set-secret: .env is hardlinked
reset; nas "echo OPENROUTER_API_KEY=old | sudo tee '$T/real' >/dev/null && sudo chown 568:568 '$T/real' && sudo ln '$T/real' '$T/.env'"
printf 'sk-or-v1-x\n' | scripts/set-secret.sh OPENROUTER_API_KEY >/dev/null 2>&1; rc=$?
expect "set-secret refuses hardlinked .env (exit 1)" test $rc -eq 1
expect "hardlink target unchanged" test "$(nas "sudo cat '$T/real'")" = "OPENROUTER_API_KEY=old"

# deploy: config.yaml is a symlink to a root file
reset; nas "sudo ln -s '$CANARY' '$DATA/config.yaml'"
out=$(./deploy.sh --yes </dev/null 2>&1); rc=$?
expect "deploy refuses symlinked config.yaml (exit 6)" test $rc -eq 6
expect "deploy leaves canary intact (config link)" canary_ok
expect "deploy does not leak canary (config link)" no_leak "$out"
expect "deploy leaves the config link alone" nas "sudo test -L '$DATA/config.yaml'"

# deploy: .env is a symlink to a root file
reset; nas "sudo ln -s '$CANARY' '$T/.env'"
out=$(./deploy.sh --yes </dev/null 2>&1); rc=$?
expect "deploy refuses symlinked .env (exit 6)" test $rc -eq 6
expect "deploy leaves canary intact (.env link)" canary_ok
expect "deploy does not leak canary (.env link)" no_leak "$out"

# deploy: config.yaml is a FIFO (must not hang)
reset; nas "sudo mkfifo '$DATA/config.yaml' && sudo chown 568:568 '$DATA/config.yaml'"
start=$(date +%s)
./deploy.sh --yes </dev/null >/dev/null 2>&1; rc=$?
expect "deploy refuses FIFO config.yaml (exit 6)" test $rc -eq 6
expect "deploy does not hang on FIFO" test $(( $(date +%s) - start )) -le 30

# deploy: config.yaml hardlinked to a .env holding a secret
reset; nas "printf 'OPENROUTER_API_KEY=sk-or-v1-FAKELEAK123\n' | sudo tee '$T/.env' >/dev/null && sudo chown 568:568 '$T/.env' && sudo ln '$T/.env' '$DATA/config.yaml'"
out=$(./deploy.sh --yes </dev/null 2>&1); rc=$?
expect "deploy refuses hardlinked config.yaml (exit 6)" test $rc -eq 6
expect "deploy does not print the linked secret" bash -c "! grep -q FAKELEAK123 <<<\"\$1\"" _ "$out"

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
