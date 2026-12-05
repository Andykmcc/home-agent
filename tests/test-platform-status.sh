#!/usr/bin/env bash
# Tests the platform-status verdict deploy.sh uses to decide whether Discord
# actually connected, using fixture gateway_state.json files on the NAS.
# Usage: bash tests/test-platform-status.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh

T="$APP_DIR/.platform-test-$$"
trap 'nas "sudo rm -rf $T"' EXIT
nas "sudo install -d -o 568 -g 568 -m 750 $T"

fails=0
expect() { local name=$1; shift; if "$@"; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }
fixture() { # fixture <json>: write gateway_state.json as the agent would
  printf '%s' "$1" | nas "sudo tee $T/gateway_state.json >/dev/null && sudo chown 568:568 $T/gateway_state.json"
}
verdict() { # verdict <since>: prints "<verdict> <detail>"
  python3 -c 'import json,sys; print(json.dumps({"cmd": "platform-status", "data_dir": sys.argv[1], "since": sys.argv[2]}))' "$T" "$1" \
    | nas_files | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["verdict"], d.get("detail", ""))'
}
SINCE=2026-12-05T03:43:00Z
state() { # state <updated_at> <discord-state> [error]
  printf '{"updated_at": "%s", "platforms": {"discord": {"state": "%s", "error_message": %s, "needs_attention": %s}}}' \
    "$1" "$2" "${3:-null}" "$([[ -n ${3:-} ]] && echo true || echo false)"
}

out=$(verdict "$SINCE")
expect "missing state file -> wait" grep -q '^wait' <<<"$out"

fixture "$(state 2026-12-05T03:44:11+00:00 connected)"
expect "connected after deploy -> ok" grep -q '^ok' <<<"$(verdict "$SINCE")"

fixture "$(state 2026-12-05T03:40:00+00:00 connected)"
expect "state older than this deploy -> wait" grep -q '^wait' <<<"$(verdict "$SINCE")"

fixture "$(state 2026-12-05T03:44:11+00:00 connecting)"
expect "still connecting -> wait" grep -q '^wait' <<<"$(verdict "$SINCE")"

fixture "$(state 2026-12-05T03:44:11+00:00 failed '"privileged intents not enabled"')"
out=$(verdict "$SINCE")
expect "failed platform -> fail" grep -q '^fail' <<<"$out"
expect "fail detail names platform and error" grep -q 'discord.*privileged intents' <<<"$out"

nas "sudo rm -f $T/gateway_state.json && sudo ln -s /etc/shadow $T/gateway_state.json"
python3 -c 'import json,sys; print(json.dumps({"cmd": "platform-status", "data_dir": sys.argv[1], "since": sys.argv[2]}))' "$T" "$SINCE" \
  | nas_files >/dev/null 2>&1
expect "symlinked state file is refused (exit 6)" test $? -eq 6

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
