# Shared settings for deploy.sh and scripts/*.sh. Source, don't execute.

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
APP_NAME=hermes
DATASET=primary-disk/hermes
APP_DIR=/mnt/primary-disk/hermes
DATA_DIR="$APP_DIR/data"
ENV_PATH="${HERMES_ENV_PATH:-$DATA_DIR/.env}"

SECRET_NAMES=(OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS DISCORD_HOME_CHANNEL)
REQUIRED_SECRETS=(OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS)

nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }

preflight() {
  nas true 2>/dev/null || { echo "cannot reach $NAS_HOST over SSH" >&2; exit 2; }
}

# Run a Python script on the NAS as root. The script travels base64-encoded in
# argv; anything sensitive must go on stdin. Usage: nas_py "$script" [args...]
nas_py() {
  local b64; b64=$(printf '%s' "$1" | base64 | tr -d '\n'); shift
  nas "sudo python3 -I -c 'import base64;exec(base64.b64decode(\"$b64\"))' $*"
}
