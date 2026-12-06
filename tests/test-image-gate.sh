#!/usr/bin/env bash
# deploy.sh must stop before touching the app when compose.yaml names an image
# the NAS can't pull (for example, CI hasn't published it yet).
# Safe on a live NAS: it points deploy.sh at an empty throwaway .env, so even a
# deploy.sh without this gate stops at "missing secrets" (exit 3) before the app.
# Usage: bash tests/test-image-gate.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }
fails=0
expect() { local name=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }
container_image() { nas "sudo docker inspect -f '{{.Image}}' ix-hermes-hermes-1" 2>/dev/null; }

# Under the dataset, not /tmp: fs.protected_regular stops root writing 568-owned files in sticky /tmp.
export HERMES_ENV_PATH="/mnt/primary-disk/hermes/.image-gate-test-$$.env"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"; nas sudo rm -f "$HERMES_ENV_PATH"' EXIT
cp -R deploy.sh scripts config.yaml "$tmp"/
bogus=ghcr.io/andykmcc/home-agent:v0.0.0-0
sed -E "s|^( +image: ).*|\1$bogus|" compose.yaml > "$tmp/compose.yaml"
grep -q "image: $bogus" "$tmp/compose.yaml" || { echo "FAIL could not point the test compose at $bogus"; exit 1; }

before=$(container_image)
out=$("$tmp/deploy.sh" --yes 2>&1); rc=$?
expect "unpullable image exits 7" test $rc -eq 7
expect "says the image isn't published" grep -q "not published" <<<"$out"
expect "names the image" grep -qF "$bogus" <<<"$out"
expect "running container untouched" test "$(container_image)" = "$before"

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
