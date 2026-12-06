#!/usr/bin/env bash
# Log Hermes's gh (and so git) in to GitHub with a personal access token.
#   scripts/gh-login.sh            # prompts with hidden input
#   some-cmd | scripts/gh-login.sh
# gh saves the login in /opt/data/home/.config/gh/hosts.yml on the NAS, the
# agent's home on the dataset, so it survives restarts, redeploys and image
# upgrades. Rerun with a new token to rotate it.
# Exit: 0 logged in, 1 bad token or GitHub refused it, 2 NAS unreachable,
#       5 Hermes not running an image with gh (run ./deploy.sh first).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

if [[ -t 0 ]]; then
  read -rsp "GitHub token (hidden): " token
  echo >&2
else
  token=$(cat)
fi
if [[ ! $token =~ ^(github_pat_[A-Za-z0-9_]+|gh[pousr]_[A-Za-z0-9]+)$ ]]; then
  echo "that doesn't look like a GitHub token (github_pat_… or ghp_…)" >&2
  exit 1
fi

preflight

container=$(nas "sudo docker ps --filter label=com.docker.compose.project=ix-$APP_NAME --format '{{.Names}}' | head -1")
if [[ -z $container ]] || ! nas "sudo docker exec $container sh -c 'command -v gh'" >/dev/null 2>&1; then
  echo "Hermes isn't running an image with gh; run ./deploy.sh first" >&2
  exit 5
fi

as_agent="sudo docker exec -i -u 568:568 -e HOME=$AGENT_HOME $container"
# The token reaches gh on stdin (printf is a builtin), never argv.
if ! printf '%s\n' "$token" | nas "$as_agent gh auth login --hostname github.com --git-protocol https --insecure-storage --with-token" 2>&1 | redact >&2; then
  echo "GitHub refused the token; nothing was saved" >&2
  exit 1
fi
nas "$as_agent gh auth status --hostname github.com" 2>&1 </dev/null | redact
