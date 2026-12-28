# Quill

Initial Linux x86_64 development build. Install Bash, curl, tar (gzip and xz), GNU Make, coreutils and standard Linux development headers. Run from the checkout root.

```sh
bash native/prepare.sh
export PATH="$PWD/.tools:$PATH"
bun install --frozen-lockfile
zig build
bash native/epub.sh
zig build epub-test
bash native/usearch.sh
zig build usearch-test
zig build proto
zig build test
zig build conformance
bun run lint
bun run typecheck
bun run test
```

Preparation verifies SHA-256 before extraction and seeds Zig's content-addressed package cache. Build only with the pinned tools. To recover a stale local build, remove the generated .tools, .zig-cache and zig-out directories and repeat preparation. Keep the PATH export for each new shell. Run bun run format before committing. See IMPLEMENTATION.md for coverage and licensing gates.
