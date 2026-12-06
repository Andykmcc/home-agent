# Shared settings for deploy.sh and scripts/*.sh. Source, don't execute.

LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
APP_NAME=hermes
DATASET=primary-disk/hermes
APP_DIR=/mnt/primary-disk/hermes
DATA_DIR="$APP_DIR/data"
ENV_PATH="${HERMES_ENV_PATH:-$DATA_DIR/.env}"
LAST_DEPLOYED="$APP_DIR/last-deployed-config.yaml"   # root-owned, outside the agent's reach
AGENT_HOME=/opt/data/home   # HOME for the agent's shell commands (on the dataset, so it persists)

SECRET_NAMES=(OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS DISCORD_HOME_CHANNEL)
REQUIRED_SECRETS=(OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS)

nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }

# Name of the running Hermes container, or empty if it isn't running.
hermes_container() {
  nas "sudo docker ps --filter label=com.docker.compose.project=ix-$APP_NAME --format '{{.Names}}' | head -1"
}

preflight() {
  nas true 2>/dev/null || { echo "cannot reach $NAS_HOST over SSH" >&2; exit 2; }
}

# Run a Python script on the NAS as root. The script travels base64-encoded in
# argv; anything sensitive must go on stdin. Usage: nas_py "$script"
nas_py() {
  local b64; b64=$(printf '%s' "$1" | base64 | tr -d '\n')
  nas "sudo python3 -I -c 'import base64;exec(base64.b64decode(\"$b64\"))'"
}

# Safe file operations in the agent-owned data folder (see nas_files.py).
# Request JSON on stdin, response JSON on stdout. Exit 6 = unsafe file found.
nas_files() { nas_py "$(cat "$LIB_DIR/nas_files.py")"; }

# Mask anything that looks like a secret before it reaches the terminal.
redact() {
  sed -E \
    -e 's/sk-or-[A-Za-z0-9_-]+/sk-or-[REDACTED]/g' \
    -e 's/github_pat_[A-Za-z0-9_]+/github_pat_[REDACTED]/g' \
    -e 's/gh[pousr]_[A-Za-z0-9]{20,}/gh_[REDACTED]/g' \
    -e 's/[A-Za-z0-9_-]{24,}\.[A-Za-z0-9_-]{6}\.[A-Za-z0-9_-]{20,}/[REDACTED-TOKEN]/g' \
    -e 's/((KEY|TOKEN|SECRET|PASSWORD)[A-Z_]*[=:][[:space:]]*)[^[:space:]]+/\1[REDACTED]/g'
}
