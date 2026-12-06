#!/usr/bin/env bash
# Sign Hermes's Claude Code in to your Anthropic account. Interactive.
#   scripts/claude-login.sh             # Claude subscription (the default)
#   scripts/claude-login.sh --console   # Anthropic Console (API billing)
#   scripts/claude-login.sh --sso
# Runs `claude auth login` inside the container over SSH. It prints a URL: open
# it in your browser, sign in, and paste the code back here. Claude Code saves
# the login in /opt/data/home/.claude/.credentials.json on the dataset
# (CLAUDE_CONFIG_DIR, set by the image), so it survives restarts, redeploys and
# image upgrades. Rerun to switch accounts.
# Exit: 0 signed in, 1 bad option, no terminal or sign-in failed,
#       2 NAS unreachable, 5 Hermes not running an image with claude.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

mode=${1:-}
case $mode in
  "" | --claudeai | --console | --sso) ;;
  *) echo "usage: $0 [--claudeai | --console | --sso]" >&2; exit 1 ;;
esac
[[ -t 0 && -t 1 ]] || { echo "run this in a terminal: the sign-in is interactive" >&2; exit 1; }

preflight

container=$(hermes_container)
if [[ -z $container ]] || ! nas "sudo docker exec $container sh -c 'command -v claude'" >/dev/null 2>&1; then
  echo "Hermes isn't running an image with claude; run ./deploy.sh first" >&2
  exit 5
fi

as_agent="sudo docker exec -u 568:568 -e HOME=$AGENT_HOME"
if ! ssh -t -o ConnectTimeout=8 "$NAS_HOST" "$as_agent -it $container claude auth login $mode"; then
  echo "sign-in failed; nothing changed" >&2
  exit 1
fi
nas "$as_agent $container claude auth status --text" </dev/null 2>&1 | redact
