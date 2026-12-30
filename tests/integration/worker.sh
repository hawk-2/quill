#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
fixture=tests/integration/roman.pdf
protoc -I proto --encode=quill.v1.IngestDraft proto/artifact.proto <tests/integration/roman.textproto >"$stage/job.pb"
bash native/ingest.sh "$stage/job.pb" "$fixture" >"$stage/book.quilldoc"
zig-out/bin/quilldoc validate "$stage/book.quilldoc"
if bash native/ingest.sh "$stage/job.pb" tests/integration/quill.pdf >"$stage/rejected" 2>"$stage/error"; then
  echo "unexpected success on changed source" >&2
  exit 1
fi
test ! -s "$stage/rejected"
grep -Fx 'ingest: SourceChanged' "$stage/error"
if QUILL_INGEST_ADDRESS_BYTES=134217728 bash native/ingest.sh "$stage/job.pb" "$fixture" >"$stage/limited" 2>"$stage/error"; then
  echo "worker exceeded the configured address space" >&2
  exit 1
fi
test ! -s "$stage/limited"
grep -Fx 'ingest: OutOfMemory' "$stage/error"
