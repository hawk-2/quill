# Quill

Initial Linux x86_64 development build. Install Bash, curl, tar (gzip and xz), GNU Make, unzip, coreutils and standard Linux development headers. Run from the checkout root.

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

Preparation verifies SHA-256 of exact archives (normalized source trees for timestamped Gitiles downloads) and seeds Zig's content-addressed package cache. Build only with the pinned tools. To recover a stale local build, remove the generated .tools, .zig-cache and zig-out directories and repeat preparation. Keep the PATH export for each new shell. Run bun run format before committing. See IMPLEMENTATION.md for coverage and licensing gates.

For local ABI checks after the preceding preparation and EPUB build, run the following. Xapian and SymEngine tests produce local linked binaries. Do not distribute those artifacts until the licensing gates in IMPLEMENTATION.md are resolved.

```sh
zig build pdfium-headers
bash native/xapian.sh
zig build xapian-test
bash native/symengine.sh
zig build symengine-test
```

The PDFium probe is compile-only. The Xapian probe uses local memory and exercises exception handling. SymEngine uses a static GMP build. Both source builds use GNU Make and require Linux build utilities including ar, ranlib, sed, awk and grep.

`zig build proto` generates `zig-out/proto/quill.pb` and `zig-out/proto/quill/v1.pb.zig`. The interop test compares the generated Zig codec with protoc 32.1 using the same binary artifact fixture. When changing the contract preserve compatibility with this fixture.

Use `bun audit` for locked development packages. Run `bash native/notices.sh` after preparation, or add `--pdfium` after the PDFium dependency checkout. The command checks notice files and generates a review bundle under `zig-out/`. Distribution still requires a release-specific SBOM and legal review.
