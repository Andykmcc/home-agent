#!/usr/bin/env bash
# Builds image/ on the NAS (linux/amd64, like CI) and checks the result.
# Removes the test image afterwards. Usage: bash tests/test-image.sh
set -uo pipefail
cd "$(dirname "$0")/.."

NAS_HOST="${NAS_HOST:-andy@192.168.50.194}"
nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }
fails=0
expect() { local name=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }

for f in Dockerfile TAG gitconfig; do
  [[ -f image/$f ]] || { echo "FAIL image/$f exists"; exit 1; }
done
tag=$(tr -d '[:space:]' < image/TAG)
expect "image/TAG looks like v0.23.6-1" grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+' <<<"$tag"
hermes=${tag%-*}
base=nousresearch/hermes-agent:$hermes
img=home-agent-test:$$
ctx=$(nas mktemp -d)
trap 'nas "sudo docker rmi -f $img >/dev/null 2>&1; rm -rf $ctx"' EXIT

COPYFILE_DISABLE=1 tar --no-xattrs -C image -cf - . | nas "tar -C $ctx -xf -"
if ! nas "sudo docker build -q --build-arg HERMES_VERSION=$hermes -t $img $ctx" >/dev/null 2>/tmp/build.err; then
  echo "FAIL image builds"; tail -20 /tmp/build.err; exit 1
fi
echo "PASS image builds"
run() { nas "sudo docker run --rm --entrypoint sh -u 568:568 $img -c '$1'"; }
expect "gh runs as the hermes user" run "gh --version"
expect "git gets github.com logins from gh" test "$(run 'git config --system --get-all credential.https://github.com.helper | tail -1')" = '!/usr/bin/gh auth git-credential'
for f in Entrypoint Cmd User Env WorkingDir; do
  expect "$f same as $base" test "$(nas "sudo docker image inspect -f '{{json .Config.$f}}' $img")" = "$(nas "sudo docker image inspect -f '{{json .Config.$f}}' $base")"
done
expect "source label points at the GitHub repo" test "$(nas "sudo docker image inspect -f '{{index .Config.Labels \"org.opencontainers.image.source\"}}' $img")" = "https://github.com/Andykmcc/home-agent"

[[ $fails -eq 0 ]] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
