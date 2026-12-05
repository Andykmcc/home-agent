#!/usr/bin/env bash
# Deploy Hermes to the TrueNAS box as the custom app "hermes". Safe to rerun.
#   ./deploy.sh         # asks before overwriting a config.yaml edited on the NAS
#   ./deploy.sh --yes   # overwrite without asking
# Exit: 0 deployed, 2 NAS unreachable, 3 secrets missing, 4 overwrite declined.
set -euo pipefail
cd "$(dirname "$0")"
source scripts/lib.sh

yes=false
[[ ${1:-} == --yes ]] && yes=true
MARKER="$APP_DIR/.deployed-config.sha256"
say() { echo "==> $*"; }

preflight
say "NAS reachable ($NAS_HOST)"

# 1. Dataset and data dir
if nas "sudo zfs list -H -o name $DATASET" >/dev/null 2>&1; then
  say "dataset $DATASET exists"
else
  nas "sudo midclt call pool.dataset.create '{\"name\": \"$DATASET\"}'" >/dev/null
  say "created dataset $DATASET"
fi
nas "sudo install -d -o 568 -g 568 -m 750 $DATA_DIR"

# 2. config.yaml
repo_hash=$(shasum -a 256 config.yaml | cut -d' ' -f1)
nas_hash=$(nas "sudo sha256sum $DATA_DIR/config.yaml 2>/dev/null | cut -d' ' -f1" || true)
marker_hash=$(nas "sudo cat $MARKER 2>/dev/null" || true)
config_changed=false

if [[ $nas_hash == "$repo_hash" ]]; then
  say "config.yaml unchanged"
else
  if [[ -n $nas_hash && $nas_hash != "$marker_hash" ]]; then
    say "config.yaml on the NAS was changed since the last deploy (e.g. /model --global):"
    nas "sudo cat $DATA_DIR/config.yaml" | diff -u --label "NAS config.yaml" --label "repo config.yaml" - config.yaml || true
    if ! $yes; then
      read -rp "Overwrite NAS config.yaml with repo version? [y/N] " ans || ans=
      [[ $ans == [yY]* ]] || { say "kept NAS config.yaml; copy what you want into the repo and rerun"; exit 4; }
    fi
  fi
  nas "sudo sh -c 'cat > $DATA_DIR/config.yaml.new && chown 568:568 $DATA_DIR/config.yaml.new && chmod 640 $DATA_DIR/config.yaml.new && mv $DATA_DIR/config.yaml.new $DATA_DIR/config.yaml'" < config.yaml
  say "pushed config.yaml"
  config_changed=true
fi
[[ $marker_hash == "$repo_hash" ]] || echo "$repo_hash" | nas "sudo tee $MARKER >/dev/null"

# 3. Secrets gate (names only, never values)
nas "sudo test -f $ENV_PATH || sudo install -o 568 -g 568 -m 600 /dev/null $ENV_PATH"
missing=$(nas "for n in ${REQUIRED_SECRETS[*]}; do sudo grep -qE \"^\$n=.+\" $ENV_PATH || echo \$n; done" | xargs)
if [[ -n $missing ]]; then
  say "missing secrets: $missing"
  echo "    set each with: scripts/set-secret.sh NAME   then rerun ./deploy.sh"
  exit 3
fi
say "required secrets present"

# 4. Create or update the app
payload=$(python3 -c 'import json,sys; print(json.dumps({"custom_compose_config_string": open("compose.yaml").read()}))')
joblog=$(mktemp)
trap 'rm -f "$joblog"' EXIT
run_job() { # run_job <description> <remote midclt args...>; payload on stdin
  local what=$1; shift
  if ! nas "$@" >"$joblog" 2>&1; then
    echo "!! $what failed:"; tail -20 "$joblog"; exit 1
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

# 5. Status
state=$(nas "sudo midclt call app.get_instance $APP_NAME" | python3 -c 'import json,sys; print(json.load(sys.stdin)["state"])')
say "app state: $state"
container=$(nas "sudo docker ps -a --filter label=com.docker.compose.project=ix-$APP_NAME --format '{{.Names}}' | head -1")
if [[ -n $container ]]; then
  say "last 30 log lines ($container):"
  nas "sudo docker logs --tail 30 $container" 2>&1 | sed 's/^/    /'
fi
