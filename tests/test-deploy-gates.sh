#!/usr/bin/env bash
# Tests deploy.sh's safety gates against the real NAS. Side effects: creates the
# primary-disk/hermes dataset and pushes config.yaml (both idempotent). It never
# creates the app: every run here uses a throwaway .env with secrets missing.
# Usage: bash tests/test-deploy-gates.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }
CONFIG=/mnt/primary-disk/hermes/data/config.yaml

# Under the dataset, not /tmp: fs.protected_regular stops root writing 568-owned files in sticky /tmp.
export HERMES_ENV_PATH="/mnt/primary-disk/hermes/.gate-test-$$.env"
trap 'nas sudo rm -f "$HERMES_ENV_PATH"' EXIT

fails=0
expect() { local name=$1; shift; if "$@"; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }
app_absent() { [[ $(nas "sudo midclt call app.query '[[\"name\",\"=\",\"hermes\"]]'") == "[]" ]]; }

[[ -x deploy.sh ]] || { echo "FAIL deploy.sh exists and is executable"; exit 1; }
app_absent || { echo "SKIP: app 'hermes' already exists; gate tests only run before first deploy"; exit 0; }

# Unreachable NAS
start=$(date +%s)
out=$(NAS_HOST=andy@192.0.2.1 ./deploy.sh --yes 2>&1); rc=$?
expect "unreachable NAS exits 2" test $rc -eq 2
expect "unreachable NAS fails within 15s" test $(( $(date +%s) - start )) -le 15
expect "unreachable NAS says cannot reach" grep -q 'cannot reach' <<<"$out"

# No secrets at all (deploy.sh creates the empty .env itself)
out=$(./deploy.sh --yes 2>&1); rc=$?
expect "missing secrets exits 3" test $rc -eq 3
for n in OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS; do
  expect "names missing $n" grep -q "$n" <<<"$out"
done
expect "dataset exists" nas "sudo zfs list -H primary-disk/hermes >/dev/null"
expect "data dir owned 568:568" test "$(nas "sudo stat -c '%u:%g' /mnt/primary-disk/hermes/data")" = "568:568"
expect "config.yaml on NAS matches repo" test "$(nas "sudo sha256sum $CONFIG" | cut -d' ' -f1)" = "$(shasum -a 256 config.yaml | cut -d' ' -f1)"
expect "app not created" app_absent

# Partial secrets: only the missing ones are named, values are never printed
nas "echo OPENROUTER_API_KEY=sk-or-v1-testvalue999 | sudo tee '$HERMES_ENV_PATH' >/dev/null"
out=$(./deploy.sh --yes 2>&1); rc=$?
expect "partial secrets exits 3" test $rc -eq 3
expect "set secret not listed as missing" bash -c "! grep -q 'missing.*OPENROUTER_API_KEY' <<<\"\$1\"" _ "$out"
expect "secret value never printed" bash -c "! grep -q 'testvalue999' <<<\"\$1\"" _ "$out"
expect "app still not created" app_absent

# Rewrite config.yaml on the NAS the way the agent could (open "w" keeps owner and inode).
nas_edit() { # nas_edit <python statements using d>
  nas "sudo python3 -c 'import yaml; p=\"$CONFIG\"; d=yaml.safe_load(open(p)); $1; open(p,\"w\").write(yaml.safe_dump(d))'"
}
nas_model() { nas "sudo python3 -c 'import yaml; print(yaml.safe_load(open(\"$CONFIG\"))[\"model\"][\"default\"])'"; }

# Hermes-style rewrite (comments dropped, defaults added) is not a change worth asking about
nas_edit 'd["agent"]={"max_turns": 90}; d["_config_version"]=7'
out=$(./deploy.sh </dev/null 2>&1); rc=$?
expect "Hermes-style rewrite does not prompt (reaches gate, exit 3)" test $rc -eq 3
expect "Hermes-style rewrite not reported as changed" bash -c "! grep -q 'changed on the NAS' <<<\"\$1\"" _ "$out"

# A managed value changed on the NAS (e.g. /model --global): prompt, and "no" keeps it
nas_edit 'd["model"]["default"]="other/model-x"'
out=$(./deploy.sh </dev/null 2>&1); rc=$?
expect "NAS-changed model + no answer exits 4" test $rc -eq 4
expect "names the changed key" grep -q 'model.default' <<<"$out"
expect "NAS change kept" test "$(nas_model)" = "other/model-x"

# Secret-looking values in that report are redacted
nas_edit 'd["model"]["default"]="sk-or-v1-LEAKME0123456789"'
out=$(./deploy.sh </dev/null 2>&1); rc=$?
expect "secret-looking drift value is redacted" bash -c "! grep -q LEAKME <<<\"\$1\" && grep -q REDACTED <<<\"\$1\"" _ "$out"

# --yes overwrites it with the repo copy
./deploy.sh --yes >/dev/null 2>&1
expect "--yes restores repo config" test "$(nas "sudo sha256sum $CONFIG" | cut -d' ' -f1)" = "$(shasum -a 256 config.yaml | cut -d' ' -f1)"

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
