#!/usr/bin/env bash
# Runs the FridgeKit tests on Linux in a throwaway swift:6.0 container.
#
# The Docker daemon is whichever one your environment selects (DOCKER_CONTEXT,
# DOCKER_HOST or the default context). Nothing is bind-mounted, so this also
# works against a remote daemon: the sources are streamed into the container.
set -euo pipefail

# Stop Git Bash on Windows from rewriting container paths.
export MSYS_NO_PATHCONV=1

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
name="ptarmigan-test-$$"
run_id="${DEV_RUN:-ptarmigan-test}"

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker create --rm \
  --name "$name" \
  --label owner=ptarmigan \
  --label "dev.run=${run_id}" \
  --label "dev.title=${DEV_TITLE:-Ptarmigan FridgeKit tests}" \
  --cpus 2 --memory 6g \
  --tmpfs /work/FridgeKit/.build:rw,exec,size=2g \
  -w /work \
  swift:6.0 \
  swift test --package-path FridgeKit >/dev/null

tar -C "$repo_root" --exclude=.build --exclude=.swiftpm -cf - FridgeKit | docker cp - "$name":/work
docker start -a "$name"
