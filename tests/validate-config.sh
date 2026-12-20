#!/usr/bin/env bash
# Validates compose.yaml and config.yaml against the NAS's docker compose and
# the design's required values. Usage: bash tests/validate-config.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }

fails=0
check() { # check <name> <command...>
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}

for f in compose.yaml config.yaml; do
  [[ -f $f ]] || { echo "FAIL $f exists"; exit 1; }
done

check "compose.yaml passes docker compose config" \
  bash -c "ssh -o BatchMode=yes -o ConnectTimeout=8 '$NAS_HOST' 'sudo docker compose -f - config -q' < compose.yaml"

tmp=$(nas mktemp -d)
trap 'nas rm -rf "$tmp"' EXIT
nas "cat > $tmp/compose.yaml" < compose.yaml
nas "cat > $tmp/config.yaml" < config.yaml
nas "cat > $tmp/TAG" < image/TAG

# Remote structural checks; prints PASS/FAIL lines itself.
out=$(nas "python3 -I - $tmp" <<'PY'
import sys, yaml
d = sys.argv[1]
def load(n):
    try:
        return yaml.safe_load(open(f"{d}/{n}"))
    except Exception as e:
        print(f"FAIL {n} parses as YAML ({e})"); return None
compose, config = load("compose.yaml"), load("config.yaml")
def check(name, ok):
    print(("PASS " if ok else "FAIL ") + name)
if compose is not None:
    print("PASS compose.yaml parses as YAML")
    svc = (compose.get("services") or {}).get("hermes")
    check("compose has service 'hermes'", isinstance(svc, dict))
    svc = svc or {}
    check("compose has no ports", "ports" not in svc)
    check("compose has no env_file", "env_file" not in svc)
    tag = open(f"{d}/TAG").read().strip()
    check(f"image is ghcr.io/andykmcc/home-agent:{tag} (image/TAG)", svc.get("image") == f"ghcr.io/andykmcc/home-agent:{tag}")
    check("data dir mounted at /opt/data", any(
        str(v).startswith("/mnt/primary-disk/hermes/data:/opt/data") or
        (isinstance(v, dict) and v.get("source") == "/mnt/primary-disk/hermes/data" and v.get("target") == "/opt/data")
        for v in svc.get("volumes") or []))
    env = svc.get("environment") or {}
    if isinstance(env, list):
        env = dict(e.split("=", 1) for e in env)
    check("HERMES_UID/GID are 568", str(env.get("HERMES_UID")) == "568" and str(env.get("HERMES_GID")) == "568")
    check("DISCORD_REQUIRE_MENTION=false", str(env.get("DISCORD_REQUIRE_MENTION")).lower() == "false")
    check("GATEWAY_ALLOW_ALL_USERS=false", str(env.get("GATEWAY_ALLOW_ALL_USERS")).lower() == "false")
    check("TZ=America/Los_Angeles", env.get("TZ") == "America/Los_Angeles")
    check("cap_drop ALL", svc.get("cap_drop") == ["ALL"])
    check("cap_add is the minimal set plus KILL", sorted(svc.get("cap_add") or []) == ["CHOWN", "DAC_OVERRIDE", "FOWNER", "KILL", "SETGID", "SETUID"])
    check("no-new-privileges", "no-new-privileges=true" in (svc.get("security_opt") or []) or "no-new-privileges:true" in (svc.get("security_opt") or []))
if config is not None:
    print("PASS config.yaml parses as YAML")
    m = config.get("model") or {}
    check("model.default is deepseek/deepseek-v4.1-flash-1214", m.get("default") == "deepseek/deepseek-v4.1-flash-1214")
    check("model.provider is openrouter", m.get("provider") == "openrouter")
    check("terminal.backend is local", (config.get("terminal") or {}).get("backend") == "local")
    check("provider_routing.data_collection is deny", (config.get("provider_routing") or {}).get("data_collection") == "deny")
PY
)
echo "$out"
fails=$((fails + $(grep -c '^FAIL' <<<"$out")))

check "no OpenRouter key in repo files" bash -c "! grep -q 'sk-or-' compose.yaml config.yaml"
check "no Discord token in repo files" bash -c "! grep -Eq '[A-Za-z0-9_-]{24,}\.[A-Za-z0-9_-]{6}\.' compose.yaml config.yaml"

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
