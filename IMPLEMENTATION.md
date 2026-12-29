# Quill implementation ledger

## Current checkpoint

M0 and M1 remain in progress. Linux x86_64 local probes now link PDFium, libzip, libxml2, Xapian, USearch and SymEngine. Verify hosted cold builds, pin the host build environment and complete native dependency review. M1 has native reader and writer coverage. Next audit remaining registry and resource boundary cases against QUILLDOC §§4–10 before starting M2. Release licensing and cross-target testing remain open. The chronological entries below record earlier checkpoints.

## Baseline and dependency order

Audited work at 4f86a69, ten commits including the TECHSPEC replacement. Seven Markdown files only, clean tree, no implementation, CI, manifests or infrastructure. Read TECHSPEC 0.2, QUILLDOC 1.0 draft, PIPELINE and ENGINEERING 0.1. SPEC is historical context. Preserve LICENSE.md as the HCL source. Follow CODING_STYLE §22 and add directories with working content.

1. M0 pin Linux tools and dependency sources, exercise ABI boundaries, lock Bun workspaces, generate Protobuf descriptors, run CI locally. Resolve release licensing separately.
2. M1 validate wire framing and integrity before codecs, deterministic CBOR before schema, schema and indexes before whole-document verification. Require independent fixtures and negative cases.
3. M2 after both gates, implement bounded range access, cache, CLI, WASM and shared fixtures.
4. M3 authorized deterministic ingestion feeds M4 structural and hybrid retrieval. M5 adds membership and persistence before publication. M6 budgeted inference depends on durable jobs. M7 review and collaboration feed M8 Alula interfaces. M9 infrastructure and recovery require separate deployment approval.

The mandate controls milestone order where ENGINEERING §14 sequences persistence earlier. PIPELINE settles TECHSPEC's open model families. QUILLDOC §12 leaves format licensing pending while ENGINEERING specifies HCL. Keep HCL and confirm before release. QUILLDOC §4 omits decoded limits for unknown optional types. Skip opaque optional bytes under caller budgets, never decompress or resolve required references to them. Clarify handling before interoperability freeze. Precise EPUB element paths and PDF geometry lack v1 anchors. Keep those outside v1 pending agreement.

## Compatibility and notices

Linux x86_64 first. No installed Zig, Bun, protoc or pkg-config records for the six integration targets at baseline. Status below is planning unless verified in the log.

|Dependency|Boundary and license review|
|---|---|
|Zig 0.15.2|MIT compiler and bundled Clang, std BLAKE3, chosen for httpz zig-0.15 branch. WASM pending|
|httpz f059d0f|Zig native, metrics and websocket transitive pins. Check concurrency separately|
|Bun 1.4.5|Matches sibling Alula workspace, build only. Lit 3, @hawk2/alula 1.0.0-rc.1 (sibling MIT), KaTeX and PDF.js package validation pending|
|protoc 32.1|Native Linux descriptor generation, BSD-3-Clause. Zig bindings via zig-protobuf 622e9e84|
|Zstd 1.5.7|BSD option, scalar C source via Zig, WASM portability pending|
|PDFium|BSD-style plus third parties, pin GN/Ninja and DEPS tree, disable JS/XFA|
|libzip / libxml2|BSD-style / MIT, C with bounded decompression and external resolution off|
|Xapian 1.4.27|Reviewed upstream README and COPYING in xapian-core archive SHA256 bcbc99cfbf16080119c2571fc296794f539bd542ca3926f17c2999600830ab61. GPL-2.0-or-later. GPLv2 §§2,3,6 require compatible whole-work terms, source provision and no further restrictions on distribution. HCL §4 restricts commercial use. Block linked distribution pending compatible grant or approved change even through C ABI|
|USearch|C interface over C++, check Apache-2.0 and SIMD dependencies, baseline CPU required|
|SymEngine|Optional C wrapper over C++, check MIT and arithmetic backend terms|

Only format dependencies belong in browser builds. Full transitive notices, vulnerability review, SBOM, contributor and release permissions remain open.

## M0 in progress

Verified Zig 0.15.2 on Linux x86_64. zig build proto test passed 13 steps and two tests (httpz init/router/deinit with leak detection, BLAKE3 reference digest). Fixed protoc include prefix mismatch. Bun 1.4.5 strict typecheck and one descriptor-based wire round trip passed. This exercises protoc itself, not Zig generated bindings or a live server. CI definition added, hosted result unverified. Frontend packages reserve workspace names only. E2E and app builds await reader work.

M0 Linux native checkpoint. CMake 3.31.6 and zig cc built zlib 1.3.1, libzip 1.11.4 and libxml2 2.14.6 from verified archives. Running epub-test before installation failed on missing libxml2.a. After installation zig build epub-test passed both static-link tests (truncated ZIP and valid/truncated XML). This establishes ABI smoke coverage only. zig build, frozen Bun install and lint passed. See native/notices for extracted upstream licenses. The Zig package cache omits the websocket license. The pinned source archive includes it (MIT), now copied into native/notices. Make, host headers and archiver still require a pinned build image. PDFium, Xapian, USearch and SymEngine builds remain open.

## M1 framing checkpoint

Added checked v1.0 header and entry codecs, borrowed layout verification with bounded sorting scratch, BLAKE3, UUIDv7 version and variant checks, and single-frame Zstandard level 6. Zig C import overflowed translating the upstream unknown-size sentinel macro. Using maxInt(u64), the unsigned representation of that sentinel. Limits are local configurable defaults. Later minor versions are currently unsupported.

Independent Bun fixture uses @noble/hashes 1.8.0 for BLAKE3. tests/conformance/minimal.quilldoc has title Q, node UUID ending 03 at reading ordinal 0, node record in chunk 12 at offset 0 length 29. All eight roots included. Checked exact re-encoding of header and entries, every truncation, low-bit mutations outside UUIDs, overlap, overflow, duplicate ID and budget failures. zig build test passed 7 tests. Layout verification alone offers no semantic validity guarantee. Frame codec uses upstream native allocation and still needs explicit allocation accounting.

M1 CBOR and records. Zig test passed 10 tests. Added deterministic CBOR cursor and bounded encoder, validation for all 29 node field registries, envelope writer, content hash, UTF-8 run ordering and revision item cardinality. Maps use encoded byte order. Unknown extension values are validated before skipping. Inline nesting uses caller-provided scratch. IDs are supplied by the caller so re-encoding preserves identity. This checks local constraints only. Cross-node types, tree connectivity, tables, old-ID uniqueness, persistent ID assignment and full revision validation remain outstanding.

M1 manifest and index checkpoint. Added source registry uniqueness with caller scratch, nullable URI handling without fetching, required manifest fields and identity checks, binary fence selection, packed slot validation and numeric composite ordering for eight index kinds. Pinned utf8proc 2.10.0 for NFC validation (see native/notices/utf8proc.md). Zig std lacks normalization. UTF-8 normalization uses bounded stack scratch, with an ASCII fast path. zig build test passed 13 tests including resolving both populated indexes in the synthetic fixture and rejecting corrupted slots. Remaining validation includes BCP 47 syntax, cross-page ownership and continuations, source ranges, references, asset concatenation, revision consistency and tree/index agreement.

M1 writer checkpoint. Added caller-buffer container assembly, index root and page writers, explicit raw or level-6 frame selection, zero padding and directory finalization. zig build test passed 15 tests, including exact reconstruction of minimal.quilldoc and a compressed semantic chunk corruption test. This low-level assembler accepts caller-supplied payloads and does not certify publication readiness.

M1 structural pass. zig build test passed 19 tests. The full-buffer structural checker uses fixed caller scratch for Zig allocations. It joins validated chunks to indexes, checks slot ranges, page ownership, cross-page segments, preorder and structure, cycle/disconnection, span boundaries, typed references, table spans, asset hashes, source IDs and revision replacement IDs. Added synthetic literary fixture with chapter, verse 雪 falls and two segments for chapter/line. Negative fixtures preserve valid stored hashes for duplicate, cycle, missing, UTF-8 and segment errors. The fuzz harness ran seed inputs only. Asset, table, provenance and revision branches need broader fixtures. This pass retains decompressed chunks and is unsuitable for M2 range reads.

Ran two ReleaseSafe in-memory structural microbenchmarks. See benchmarks/README.md and retained samples. Warm p50 was 4968 and 5068 ns for the root-only fixture. No representative-book or mobile claims.

M0 USearch checkpoint. Built Apache-2.0 USearch 2.21.0 static C interface, CMake 3.31.6 and Zig Clang 20.1.2 with upstream Release flags (-O3 -ffast-math), SimSIMD, OpenMP and FP16 library disabled. Upstream warns about half precision. Corrected the expected archive location to the CMake build root. zig build usearch-test passed one test covering two f32 insertions, exact squared L2 retrieval and release. This is not ANN quality validation.

M0 PDFium probe. Verified upstream eb6d9f29be15dc121c89314b6b408a8e0ff760ab archive and DEPS (SHA-256 c7523eaa98c7ed37b68c59c10a0360ed200320c9a9b180cca6d2e97485057fd7). zig build pdfium-headers compiled a Zig object against the page rendering and text geometry APIs. No link or runtime result. The source archive omits Chromium build files, and gclient, GN and Ninja are absent from this image. Pin their toolchain and the transitive DEPS checkout before a no-XFA, no-JavaScript source build.

M0 local C++ checkpoints. Built Xapian 1.4.27 against pinned zlib with remote and Chert backends disabled. Built SymEngine 0.14.0 (MIT) against pinned static GMP 6.3.0 with assembly off, using GNU m4 1.4.19 as a build tool. Verified GMP paths in CMake cache. Fixed the SymEngine C enum signedness mismatch in the test. zig build xapian-test symengine-test passed both tests. Xapian returned the indexed posting and translated DocNotFoundError inside C++. SymEngine computed 21 + 21 and released its heap objects. Distribution remains blocked for Xapian. GMP offers LGPL-3.0-or-later or GPL-2.0-or-later, requiring review of relinking, source, notices and HCL compatibility before distributing statically linked artifacts. Local tests only. Upstream license texts are in the pinned archives at xapian-core-1.4.27/COPYING, gmp-6.3.0/COPYING* and m4-1.4.19/COPYING.

M1 revision checkpoint. Bun regenerated independent previous and corrected textbook fixtures, with a multipart problem, shared instructions, repeated body/7 boundaries, cross-page projection spans, split inert asset, provenance and table. The corrected revision splits node 17 into 7 and 8, merges 18 and 19 into 21 and deletes 20 (decimal UUID suffixes). validate.correction checks exact predecessor, document identity and old node existence using a shared scratch budget. Added negative asset, unknown source, invalid table and rehashed old-node tests. zig build test passed 21 tests and strict TypeScript passed after explicitly typing the fixture buffer list.

M1 resource and identity checkpoint. Replaced implicit Zstandard heap allocations with aligned caller-allocated static contexts sized by the pinned library. Both directions now return ResourceLimit under a deliberately undersized allocator. Added UUIDv7 generation from explicit 48-bit epoch milliseconds and caller randomness. The caller persists identities across revisions. zig build test passed 23 tests.

Hosted push run 52460845569 failed at the PDFium tarball SHA-256. Two requests for the same commit produced different tar member timestamps. Both extracted trees matched, and git write-tree reproduced upstream tree 1ef6150023ad7a541e65f1587ae1dad330a38fb8. Verify SHA-256 of GNU tar sorted by name with fixed timestamps, ownership and extraction umask for Gitiles only. Both independently retrieved archives passed this check and pdfium-headers passed. Other archives retain exact byte checksums. ReleaseSafe test suite also passed 23/23.

M1 compatibility checkpoint. Added RFC 5646 syntax validation for manifest language tags, with private-use, grandfathered forms, unique variants (64 maximum) and unique extension singletons. No network or IANA registry lookup. Later minor versions now use their declared header length when checking layout. Readers still reject unknown required bits, invalid padding, overlap and incompatible structures. Writers emit v1.0 only. Updated the low-bit mutation test to assert the decoded minor version for otherwise compatible headers. Added an extended-header fixture with unsupported-feature and overlap cases. zig build test passed 25 tests.

M1 writer API checkpoint. Added typed metadata, source and revision map encoding. Writer.finish now validates the assembled graph under explicit limits before returning. finishLayout is for low-level framing only. Tests verify byte equality against the independently generated manifest and revision array, duplicate source rejection and failure on missing roots. zig build test passed 27 tests.

M0 PDFium dependency update. Pinned GN 2673, Ninja 1.12.1, Chromium Clang, Rust VERSION metadata and 22 DEPS trees for GN generation. Rechecked all 22 canonical tree checksums. PDFium GN requires enable_rust and enable_rust_cxx even when XFA and the Rust codecs are off. Only VERSION is extracted from the upstream compiler archive. No Rust compilation appeared in the 1154 Ninja commands for the selected pdfium target. The build script checks this before invoking Ninja. GN uses its upstream Python build scripts. Native build and link verification pending. Host libstdc++ headers and system libraries remain image dependencies.

Hosted CI run 52461115480 succeeded for 1226186 (includes PDFium header compilation only). M0 Protobuf checkpoint. Pinned zig-protobuf commit 622e9e84 (upstream tag v4.0.0, manifest version 3.0.0, minimum Zig 0.15.1). Upstream declares the same generator artifact twice, so Zig Build compiles its generator entry point directly. The official protoc 32.1 zip contains the same Linux executable digest as the earlier Maven download. zig build test proto passed 28 tests including generated Zig decode and exact re-encoding of a protoc-produced message. Bun wire verification and strict typecheck passed.

M1 adversarial checks. Added an explicit byte budget for reparsing semantic fields, rejected self-predecessors, repeated split targets and isolated merge entries. Corrected the mutation position in the test after its precondition identified a wrong byte. zig build test passed 31 tests, including 512 reproducible payload mutations with recomputed chunk and directory hashes, and each one-bit mutation of a compressed semantic frame with output canaries. This is bounded fuzz smoke coverage. Continuous coverage-guided fuzzing remains separate.

M0 notice checkpoint. Verified the pinned websocket source license. Collected notices for Xapian, GMP, m4 and the PDFium source tree in a local review bundle, including the third-party terms for AGG, Abseil, ICU, LCMS, HarfBuzz, FreeType, OpenJPEG and libjpeg-turbo. Both notice modes passed. bun audit reported zero advisories for seven locked development dependencies. This check covers the Bun registry only. TypeScript uses Apache-2.0, Prettier, @noble/hashes and @types/bun use MIT. Release SBOM, native vulnerability analysis and distribution permission remain separate.

M0 httpz compatibility. Exercised eight simultaneous loopback connections on an ephemeral port with two workers, two handler threads, bounded backlog, socket receive timeouts and explicit teardown. The initial debug allocator panicked in Zig 0.15.2 stack unwinding through libc thread entry. The threaded test now uses a thread-safe debug allocator with trace collection off and an explicit leak assertion. Both lifecycle tests and the complete 32-test Debug suite passed. This is a local concurrency probe, not an API load test.

M1 structural validation. Enforced QUILLDOC §§6–7 problem scope against the manifest root and checked every row's children even when the row appears outside a table. Added independently encoded scope and row fixtures with valid integrity hashes. Debug passed 32/32 tests including both rejection cases. Marked binary fixtures to preserve bytes across Git line-ending settings.

M1 lookup vectors. Pinned BLAKE3 values for the literary and textbook fixtures. Checked manifest-to-page lookup through native binary search, exact Unicode byte offsets across segments, both repeated page boundaries, cross-page problem spans and a missing problem in the other scope. All 34 Debug tests passed. These tests use embedded raw fixture bytes and do not establish range or WASM behavior.

M0 httpz shutdown correction. Hosted run 52463757090 aborted in worker shutdown despite the displayed test count. Local repetitions exposed a second race in accept and a leaked connection. Apply native/httpz-shutdown.patch to the SHA-256 pinned archive during preparation, leaving Zig's shared cache untouched. Join nonblocking workers before closing the listener, join pool threads before freeing the pool, preserve newly queued handovers when consuming a detached batch, and skip closing already released descriptors. The two unchanged Debug lifecycle tests passed in 300 consecutive processes after the patch. Full Debug suite passed 34/34. Reassess the patch on every upstream update. WebSocket shutdown is untested.

M0 PDFium link checkpoint. Built the complete static archive in 1,154 Ninja steps. The first linked Debug test faulted in FPDF_LoadMemDocument64. Selecting Zig LLVM and LLD for this test with GNU libstdc++ passed the synthetic one-page render, text length, first glyph identity and geometry, and truncated input checks. The exact backend failure remains undiagnosed. Regenerating the GN graph required no further Ninja work. Added a separate cold build job. Host libraries remain a reproducibility dependency.

Local regression after reapplying the httpz patch from the pinned archive passed 40/40 Debug tests across test, proto, epub-test, usearch-test, xapian-test, symengine-test, pdfium-headers and pdfium-test, and 34/34 ReleaseSafe tests for the test step. Bun lint, build, fixture checks and Protobuf integration passed. No ingestion, publication or cloud compatibility claims follow from these probes.

Hosted CI run 52464847965 passed both Linux and PDFium jobs for 6e4121b, including dependency preparation and the patched httpz lifecycle checks.

M1 codec limits. Full validation now checks Zstandard frame bounds, declared output size and window before allocating the output. The layout pass verifies all stored hashes first. Added zero-budget checks at 4 MiB and the next larger window, decoded and stored ceilings for every chunk type, and an optional extension whose bytes remain integrity checked. Unknown codecs cannot satisfy required semantic references. Debug passed 37/37.

M1 lookup normalization. Applied the index S encoding constraints to fields used as lookup labels (problem and subproblem labels, page namespace and printed label). Ordinary projection text remains byte-exact. Tests cover composed and decomposed UTF-8 and the 4096-byte ceiling. After clearing stale Zig cache metadata, the clean local Debug build passed 38/38. The previous codec checkpoint also passed 37/37 ReleaseSafe.
