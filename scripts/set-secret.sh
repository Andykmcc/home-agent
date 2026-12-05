#!/usr/bin/env bash
# Set one secret in the Hermes .env on the NAS without it touching argv,
# shell history, or the repo.
#   scripts/set-secret.sh NAME          # prompts with hidden input
#   some-cmd | scripts/set-secret.sh NAME
# Exit: 0 ok, 1 bad name/value or NAS-side refusal, 2 NAS unreachable.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

name=${1:-}
if [[ ! " ${SECRET_NAMES[*]} " == *" $name "* || -z $name ]]; then
  echo "usage: $0 NAME   (NAME is one of: ${SECRET_NAMES[*]})" >&2
  exit 1
fi

if [[ -t 0 ]]; then
  read -rsp "Value for $name (hidden): " value
  echo >&2
else
  value=$(cat)
fi

if [[ $value == *$'\n'* ]]; then
  echo "value must be a single line" >&2
  exit 1
fi
if [[ ! $value =~ ^[A-Za-z0-9._,:/+=-]+$ ]]; then
  echo "value is empty or has characters other than letters, digits and . _ , : / + = -" >&2
  exit 1
fi

preflight

# The value reaches python's stdin via the printf builtin, never argv.
if printf '%s' "$value" | python3 -c '
import json, sys
print(json.dumps({"cmd": "env-set", "env_path": sys.argv[1], "name": sys.argv[2],
                  "value": sys.stdin.read(), "allowed": sys.argv[3:]}))
' "$ENV_PATH" "$name" "${SECRET_NAMES[@]}" | nas_files >/dev/null; then
  echo "set $name on NAS"
else
  exit 1
fi
