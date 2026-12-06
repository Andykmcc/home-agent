#!/usr/bin/env bash
# Deploy Hermes to the TrueNAS box as the custom app "hermes". Safe to rerun.
#   ./deploy.sh         # asks before overwriting config values changed on the NAS
#   ./deploy.sh --yes   # overwrite without asking
# Exit: 0 deployed and Discord connected, 2 NAS unreachable, 3 secrets missing,
#       4 overwrite declined, 5 app or a chat platform not running, 6 unsafe file on NAS,
#       7 image not published (or the NAS can't pull it).
set -euo pipefail
cd "$(dirname "$0")"
source scripts/lib.sh

yes=false
[[ ${1:-} == --yes ]] && yes=true
say() { echo "==> $*"; }

config_req() { # config_req <cmd>: request JSON carrying the repo's config.yaml
  python3 -c 'import json,sys; print(json.dumps({"cmd": sys.argv[1], "data_dir": sys.argv[2],
    "last_deployed": sys.argv[3], "repo_config": open("config.yaml").read()}))' "$1" "$DATA_DIR" "$LAST_DEPLOYED"
}
json_field() { python3 -c 'import json,sys; v=json.load(sys.stdin)[sys.argv[1]]; print(" ".join(v) if isinstance(v,list) else str(v).lower())' "$1"; }

preflight
say "NAS reachable ($NAS_HOST)"

# 0. The image must be pullable before anything changes: GitHub Actions may still be building it.
image=$(sed -nE 's/^[[:space:]]+image:[[:space:]]*//p' compose.yaml | head -1)
if [[ ! $image =~ ^[a-z0-9./:_-]+$ ]] || ! nas "sudo docker pull -q $image" >/dev/null 2>&1; then
  say "image $image is not published yet, or the NAS can't pull it"
  echo "    check the 'image' workflow at https://github.com/Andykmcc/home-agent/actions, then rerun ./deploy.sh"
  exit 7
fi
say "image $image available"

# 1. Dataset and data dir (APP_DIR is root-owned, so these paths are ours)
if nas "sudo zfs list -H -o name $DATASET" >/dev/null 2>&1; then
  say "dataset $DATASET exists"
else
  nas "sudo midclt call pool.dataset.create '{\"name\": \"$DATASET\"}'" >/dev/null
  say "created dataset $DATASET"
fi
nas "sudo install -d -o 568 -g 568 -m 750 $DATA_DIR"

# 2. config.yaml — compare the keys this repo manages, not the bytes, so the
#    defaults Hermes writes back into the file don't count as a change.
status=$(config_req config-status | nas_files) || exit $?
config_changed=false
if [[ $(python3 -c 'import json,sys; print(len(json.load(sys.stdin)["drift"]))' <<<"$status") != 0 ]]; then
  say "config.yaml values were changed on the NAS since the last deploy (e.g. /model --global):"
  python3 -c 'import json,sys
for k, have, want in json.load(sys.stdin)["drift"]:
    print(f"    {k}: NAS has {have!r}, last deployed {want!r}")' <<<"$status" | redact
  if ! $yes; then
    read -rp "Overwrite them with the repo's config.yaml? [y/N] " ans || ans=
    [[ $ans == [yY]* ]] || { say "kept NAS config.yaml; copy what you want into the repo and rerun"; exit 4; }
  fi
fi
if [[ $(json_field needs_push <<<"$status") == true ]]; then
  config_req config-push | nas_files >/dev/null || exit $?
  say "pushed config.yaml"
  config_changed=true
else
  say "config.yaml unchanged"
fi

# 3. Secrets gate (names only, never values)
envst=$(python3 -c 'import json,sys; print(json.dumps({"cmd": "env-check", "env_path": sys.argv[1],
  "required": sys.argv[2:]}))' "$ENV_PATH" "${REQUIRED_SECRETS[@]}" | nas_files) || exit $?
missing=$(json_field missing <<<"$envst")
if [[ -n $missing ]]; then
  say "missing secrets: $missing"
  echo "    set each with: scripts/set-secret.sh NAME   then rerun ./deploy.sh"
  exit 3
fi
say "required secrets present"

# 4. Create or update the app
payload=$(python3 -c 'import json; print(json.dumps({"custom_compose_config_string": open("compose.yaml").read()}))')
joblog=$(mktemp)
trap 'rm -f "$joblog"' EXIT
since=$(nas 'date -u +%Y-%m-%dT%H:%M:%SZ')   # only judge logs from this deploy
run_job() { # run_job <description> <remote command>; payload on stdin
  local what=$1; shift
  if ! nas "$@" >"$joblog" 2>&1; then
    echo "!! $what failed:"; tail -20 "$joblog" | redact; exit 1
  fi
}
if [[ $(nas "sudo midclt call app.query '[[\"name\",\"=\",\"$APP_NAME\"]]'") == "[]" ]]; then
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d.update(app_name=sys.argv[2], custom_app=True); print(json.dumps(d))' "$payload" "$APP_NAME" \
    | run_job "app.create" 'sudo midclt call -j app.create "$(cat)"'
  say "created app $APP_NAME"
else
  echo "$payload" | run_job "app.update" "sudo midclt call -j app.update $APP_NAME \"\$(cat)\""
  run_job "app.redeploy" "sudo midclt call -j app.redeploy $APP_NAME" </dev/null
  say "updated and redeployed app $APP_NAME"
fi
$config_changed && say "(config.yaml changed — picked up by the redeploy)"

# 5. Wait for a settled state, then confirm it stays up (a bad token crash-loops)
app_state() { nas "sudo midclt call app.get_instance $APP_NAME" 2>/dev/null | json_field state | tr a-z A-Z || echo UNKNOWN; }
state=UNKNOWN
for _ in $(seq 1 45); do
  state=$(app_state)
  case $state in RUNNING | CRASHED | STOPPED) break ;; esac
  sleep 2
done
if [[ $state == RUNNING ]]; then
  sleep 15
  state=$(app_state)
fi
say "app state: $state"
container=$(nas "sudo docker ps -a --filter label=com.docker.compose.project=ix-$APP_NAME --format '{{.Names}}' | head -1")
if [[ -n $container ]]; then
  say "last 30 log lines ($container):"
  nas "sudo docker logs --tail 30 $container" 2>&1 | redact | sed 's/^/    /'
fi
[[ $state == RUNNING ]] || { say "app is not running; see the logs above"; exit 5; }

# 6. The container can be RUNNING while a chat platform failed to connect
#    (Hermes parks it and keeps going), so wait for Hermes's own per-platform
#    state, written after this deploy started.
verdict=wait detail=""
for _ in $(seq 1 45); do
  ps=$(python3 -c 'import json,sys; print(json.dumps({"cmd": "platform-status", "data_dir": sys.argv[1], "since": sys.argv[2]}))' \
    "$DATA_DIR" "$since" | nas_files) || exit $?
  verdict=$(json_field verdict <<<"$ps")
  detail=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("detail", ""))' <<<"$ps")
  [[ $verdict == wait ]] || break
  sleep 2
done
case $verdict in
  ok) say "Hermes is up: $detail" ;;
  *) say "Hermes is running but a chat platform is not connected: $(redact <<<"$detail")"; exit 5 ;;
esac
