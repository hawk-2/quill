#!/usr/bin/env bash
# Trusted job descriptor and original bytes are the only input files visible to
# the parser. Never pass credentials or a repository mount to this container.
set -euo pipefail
if [[ $# != 2 || ! -f "$1" || ! -f "$2" ]]; then
  echo 'usage: native/ingest.sh job.pb source' >&2
  exit 2
fi
job=$(realpath "$1")
source_file=$(realpath "$2")
cd "$(dirname "$0")/.."
wall=${QUILL_INGEST_SECONDS:-120}
cpu=${QUILL_INGEST_CPU_SECONDS:-90}
memory=${QUILL_INGEST_ADDRESS_BYTES:-1610612736}
for limit in "$wall" "$cpu" "$memory"; do
  [[ "$limit" =~ ^[1-9][0-9]{0,11}$ ]] || { echo 'invalid worker limit' >&2; exit 2; }
done
[[ $(stat -c %s "$job") -le 4194304 && $(stat -c %s "$source_file") -le 268435456 ]] || exit 2
image=$(docker build --quiet - < native/Dockerfile)
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
# Keep host copies private even when Docker maps the nobody account to a
# subordinate uid. Individual files are mounted into the read-only container.
install -m 0555 zig-out/bin/quill-ingest "$stage/worker"
install -m 0444 "$job" "$stage/job.pb"
install -m 0444 "$source_file" "$stage/source"
docker run --rm --network=none --read-only --cap-drop=ALL \
  --security-opt=no-new-privileges --user 65534:65534 \
  --ulimit "cpu=$cpu:$cpu" --ulimit core=0:0 \
  --ulimit nofile=32:32 --ulimit nproc=16:16 \
  --mount "type=bind,src=$stage/worker,dst=/quill/worker,readonly" \
  --mount "type=bind,src=$stage/job.pb,dst=/quill/job.pb,readonly" \
  --mount "type=bind,src=$stage/source,dst=/quill/source,readonly" \
  "$image" timeout --kill-after=2s "${wall}s" sh -ec 'ulimit -v "$1"; exec ./worker' sh "$((memory / 1024))" >"$stage/draft"
cat "$stage/draft"
