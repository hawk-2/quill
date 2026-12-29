#!/usr/bin/env bash
# Run from the checkout root after preparation. Keep host and container caches separate.
set -euo pipefail

image=$(docker build --quiet - < native/Dockerfile)
owner="$(id -u):$(id -g)"
if docker info --format '{{json .SecurityOptions}}' | grep -q '"name=rootless"'; then
    owner=0:0
fi
packages="${ZIG_GLOBAL_CACHE_DIR:-$HOME/.cache/zig}/p"
test -d "$packages"
mkdir -p .tools/container-home/.cache/zig/p
exec docker run --rm -i --network=none --user "$owner" \
    --mount "type=bind,src=$PWD,dst=/quill" \
    --mount "type=bind,src=$packages,dst=/quill/.tools/container-home/.cache/zig/p,readonly" \
    --env HOME=/quill/.tools/container-home \
    --env ZIG_LOCAL_CACHE_DIR=/quill/.tools/container-home/local-cache \
    "$image" "$@"
