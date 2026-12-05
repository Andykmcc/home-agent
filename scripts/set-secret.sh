#!/usr/bin/env bash
# Set one secret in the Hermes .env on the NAS without it touching argv,
# shell history, or the repo.
#   scripts/set-secret.sh NAME          # prompts with hidden input
#   some-cmd | scripts/set-secret.sh NAME
# Exit: 0 ok, 1 bad name/value or NAS-side error, 2 NAS unreachable.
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

read -r -d '' SCRIPT <<'PY' || true
import os, sys, tempfile
path, name, value = (sys.stdin.readline().rstrip("\n") for _ in range(3))
d = os.path.dirname(path)
if not os.path.isdir(d):
    sys.exit(f"{d} does not exist yet; run ./deploy.sh first")
lines = open(path).read().splitlines() if os.path.exists(path) else []
out, done = [], False
for line in lines:
    if line.startswith(name + "="):
        if not done:
            out.append(f"{name}={value}")
            done = True
        continue
    out.append(line)
if not done:
    out.append(f"{name}={value}")
fd, tmp = tempfile.mkstemp(dir=d, prefix=".env.")
with os.fdopen(fd, "w") as f:
    f.write("\n".join(out) + "\n")
os.chmod(tmp, 0o600)
os.chown(tmp, 568, 568)
os.replace(tmp, path)
PY

if printf '%s\n%s\n%s\n' "$ENV_PATH" "$name" "$value" | nas_py "$SCRIPT"; then
  echo "set $name on NAS"
else
  exit 1
fi
