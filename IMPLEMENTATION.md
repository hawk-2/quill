# Quill implementation ledger

## Current checkpoint

The initial M0–M2 implementation passed Linux x86_64 and Bun checks locally and on GitHub Actions at 816bfa0. M3–M8 have partial implementations, including deterministic ingestion, retrieval libraries, authenticated local and cloud APIs, inference controls and a browser reader. M9 remains open. See the chronological entries below for verification evidence and limitations. Live GCP verification, representative performance comparisons and release licensing remain open.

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

M0 pinned Linux build environment. The digest-pinned Debian trixie base uses both signed snapshots from 2026-12-20 to match the glibc security update. The main snapshot alone lacked the matching development headers. Verified the resolved manifest of 165 packages by SHA-256 during image construction. GCC 14.2.0, libstdc++-14-dev 14.2.0-19 and libc6-dev 2.41-12+deb13u6. The offline wrapper mounts prepared Zig packages read-only, isolates the build cache and runs the compiler without external networking. Using the local image, the README sequence passed zig build, all 38 tests, formatting, strict TypeScript, fixture regeneration checks and Bun Protobuf integration. PDFium GN generated 797 targets offline. Full native cold builds in this image still require hosted verification. Digest pins and manifest checks alone do not prove bit-identical output.

M1 semantic registry conformance. Added a table of all 29 assigned node numbers with independent CBOR payloads, required field and unexpected field checks, and unknown type and schema version rejection. Local Debug passed all 39 core and integration tests in the test step and 45/45 with the native probes included. Bun lint passed. These registry cases check individual records. Whole-document references remain covered separately by the graph fixtures.

CI frequency. Keep full pull-request checks and group runs by workflow and ref so newer runs supersede older ones. Pushes limited to the README, goal, implementation ledger or docs tree no longer start checks on main. Specification and license changes still trigger checks. Use [skip ci] on intermediate direct-to-main checkpoints, then push a normal batch completion commit or use manual dispatch. Local ReleaseSafe passed 39/39 at the registry checkpoint.

M1 validation budgets. Charge chunk, node, source, asset, structure edge and old revision lookups to the same per-document reference budget. Grid positions also draw on this budget. A minimal fixture requires exactly 14 lookups. The new tests cover that threshold, zero permitted nodes and zero tree depth. Local Debug passed 40/40. The user requested removal of the LICENSE symlink in ENGINEERING's example tree. LICENSE.md remains the canonical HCL text.

M1 compressed interoperability. Bun 1.4.5 generated a synthetic 8,888-byte textbook with independent Zstandard frames for semantic records, two asset chunks and a revision map. Zig decoded and reconstructed the exact 9,456-byte uncompressed golden file, then validated its own compressed output against the previous revision. The comparison deliberately allows different valid compressed representations. Local runs passed 47/47 Debug with all probes, 41/41 ReleaseSafe for the test step, Bun lint, strict TypeScript, fixture comparisons and the Protobuf test.

M0 and M1 gate review. Both pinned offline builds passed in hosted run 52513829975 for 339b50e. Native probes cover all six selected libraries. M1 includes both directions of the wire, CBOR, semantic, manifest, revision and index codecs, a bounded full validator, and independent valid and malformed fixtures. The remaining cross-target tests and partial access requirements belong to M2. Release gates remain separate from local development. No linked artifacts have been distributed.

M0 dependency refresh. Upstream security fixes motivated new pins for zlib 1.4, libzip 1.12.1 (GHSA-m3wq-j48p-jxwh) and libxml2 2.15.4. Verified archive SHA-256 values, refreshed upstream license texts, disabled extra dependency features and checked linked versions. The OSV OSS-Fuzz entries OSV-2021-777 and OSV-2024-698 still list libxml2 2.15.4. Applicability remains open before production ingestion. This targeted review does not certify the full dependency graph. Local tests passed 49/49 including a DEFLATE round trip, XML parsing and Xapian relink. Bun lint, build and tests and the PDFium-inclusive notice bundle passed. This remains a library integration probe.

M2 range reader checkpoint. Shared directory verification retains 64-bit physical offsets on all targets. The native reader owns its validated directory, borrows a revision-pinned source and uses optional caller-provided cache bytes with eight bounded slots. Reads verify stored hashes and associated padding before cache insertion. A lazy open makes no whole-document claim. Positional file access preserves the file cursor. Private read-only mmap is opt-in for immutable files protected against truncation. Local Debug passed 44/44. The 1,240-byte minimal fixture opened with two reads totaling 896 bytes. Five root lookups used three further reads totaling 24 bytes under a 16-byte cache. Truncation, source change, padding and integrity errors were rejected. Both native file paths decoded all four compressed textbook frames. Network transport, structural queries, CLI and WASM remain separate.

M2 CLI. zig build installs quilldoc. Inspection reads the header, directory and manifest and emits escaped JSON labeled with this partial scope. Validation checks a mapped immutable file or a revision pair. A shared file lock is advisory. Local Debug passed 44/44 and three CLI subprocess checks including malformed input. Measured Zig Build MaxRSS on the compressed revision-pair test fell from 137M to 3M after reserving the 128 MiB scratch ceiling with anonymous private mmap. This is a local Debug observation on the small fixtures only.

M2 indexed retrieval. Query sessions borrow bounded caller memory and cache decoded ranges inside that allocation. Implemented node, page, problem, passage and inert asset lookups. The reader checks record boundaries, page fences, continuation gaps, label and scope identity, span endpoints and concatenated asset hashes. Outputs remain valid until the caller reuses the query arena. Local Debug passed 47/47 plus three CLI checks. Tests retrieve both occurrences of printed page 7 without fetching the entire compressed textbook, restrict problem 1 to its indexed scope, join Unicode passage segments across pages and reject a missing segment.

M2 WASM and HTTP. Hosted run 52530849115 passed both jobs for f37bac2. Zig Build now compiles a scalar wasm32-wasi ReleaseSafe reactor with the shared wire, schema, index, BLAKE3, utf8proc and Zstandard decoder. The default executable link expected main. The reactor uses Web Crypto for its sole entropy import, with no external WASI runtime or filesystem. Maximum linear memory is 80 MiB. Full validation has a 16 MiB scratch budget and is for bounded files. The browser range path verifies framing and chunk integrity only. Native queries own structural traversal.

TypeScript bindings and a dedicated worker enforce one active request, exact bounded HTTP 206 response bodies, a strong ETag and revision invalidation. The first worker test inherited an intentional wrong-offset response from the preceding negative case. Resetting that synthetic server mode fixed the test setup. Local Debug passed 55/55 with integration probes and three CLI subprocess checks. Frozen Bun install, lint, build and all three Bun tests passed. Native and WASM agreed on all 15 fixtures. The Bun loopback worker test covered a compressed asset, changed generation and invalidation. Real browsers, CDN behavior and mobile memory are unverified.

M2 exercise lookup. Query.exercise returns the selected statement, shared instructions, ordered descendants and indexed media IDs. Traversal is iterative, checks structure ordinals and enforces limits on depth and node count. Asset bytes remain demand-loaded and hash checked. A new synthetic fixture includes two subproblems and a figure linked to a split asset. Native and WASM validators agreed on all 16 fixtures. Local regression passed 56/56 Debug with native probes, 48/48 ReleaseSafe for the test step, three CLI checks, lint, strict TypeScript, fixture regeneration and three Bun tests with 33 assertions. Results include cached Zig steps. Hosted M2 verification pending.

M2 measurement. The exercise microbenchmark measured 20 reads and 2,856 bytes on every repeated lookup with eight cache slots. Raw samples and the exact measurement scope are in benchmarks/. Local tests passed 48/48 after sharing the range trace helper.

CI follow-up. Run 52742991423 had one preparation failure on the zlib digest. Locally the official GitHub release and upstream archive matched the original pin. Preparation now tries those sources in order, holding both to the same digest. Tested rejection, fallback, failure cleanup and a fresh download compared with the original archive.

M2 cache follow-up. With 32 slots and the same 16 KiB caller cache, both measured runs reduced repeat reads from 20 to zero. Warm median latency was 25.548 and 26.329 microseconds. Fixed metadata grows by 576 bytes on x86_64. See benchmarks/README.md for raw data and scope. Debug with native probes passed 57/57 plus the CLI checks. Bun lint, build and all three tests passed. A regression test clears the query arena before the second lookup to isolate the reader cache.

## M2 verification and handoff

Both jobs in [hosted run 52743630491](https://github.com/hawk-2/quill/actions/runs/52743630491) passed on 816bfa0. The pinned offline Linux build passed 54 combined tests, the Xapian and SymEngine probes, native/WASM parity and worker HTTP checks. The separate PDFium job passed. Local ReleaseSafe passed 49/49 and three CLI subprocess checks. The 57-test local Debug run includes the additional native library probes.

Next, start M3 with bounded source validation and synthetic PDF and EPUB ingestion fixtures. Establish resource and process limits before handling imports, then add page geometry and printed labels, EPUB reading order, asset provenance and deterministic semantic conversion. Confirm outstanding library advisory applicability before production ingestion. Do not distribute Xapian-linked artifacts without clearing the licensing issue. Browser/device and ZIP comparison results remain unmeasured.

### M3 in progress — PDF page extraction

Added a serial PDFium adapter for borrowed source bytes and one open page at a time. Callers own returned BGRA rasters, UTF-8 labels, glyphs and top-level object bounds. Missing labels and unreadable characters remain explicit. Device coordinates map through PDFium to account for rotation and cropping. Resource caps are explicit inputs. The worker must separately constrain native allocations and time.

Local clean Debug regression build passed. Both PDFium build targets passed with 3/3 integration tests using synthetic unlabelled and Roman-labelled PDFs. Covered truncation, type and resource rejection, text, bounds, objects, rendered pixels and coordinate mapping. This does not establish ingestion readiness. Rights checks, isolated execution, inferred labels, region planning, semantic conversion, artifact writing and EPUB are outstanding.

### M3 in progress — EPUB archive and package

Added bounded in-memory OCF reads with libzip consistency checks, stored mimetype verification, cumulative inflated size and per-member caps. Local reference resolution allows legitimate parent references within the archive, rejects encoded separators and traversal, and never extracts files to disk. libxml2 uses NONET and NO_XXE. Container and package DTDs are rejected. The default first rootfile selects the rendition. Package metadata, manifest, navigation item and ordered spine are owned by one caller-released arena.

Local Debug epub-test passed 8/8, including synthetic compressed archives, invalid paths, limits, wrong namespaces, DTD, missing idref and spine order independent of ZIP order. This checks package structure, not XHTML content or complete EPUB conformance. XML tree memory and parser time still need worker-level isolation.

### M3 in progress — XHTML and inert assets

Added bounded preorder XHTML extraction with parent indices, source paths, anchors, navigation links, footnotes, verse, dialogue, tables, image descriptions and ordered mixed content. Strip active subtrees and discard arbitrary styling and event attributes. Allow the bare HTML doctype only for XHTML. External references fail closed. MathML supports a conservative token, row, root, fraction and script subset with a depth cap. Preserve serialized MathML as inert data with null LaTeX on unsupported input. Exact original bytes remain in the source archive. Read image members as inert bytes keyed by BLAKE3. Never treat a declared media type as proof of safe rendering.

Combined Debug suite passed 66/66 before adding the asset case. Debug epub-test then passed 12/12 including equal image keys across member paths. Lint passed before the asset case. Remaining work includes resolving links across chapters, asset decoding checks before display, mapping the extracted tree to QuillDoc records and indexes, and bounded worker orchestration. These tests use synthetic input only.

### M3 in progress — PDF region planning and printed labels

The planner keeps PDFium order and uses line gaps, column transitions, heading-size changes and decimal exercise labels as candidate boundaries. Geometry heuristics are provisional and have no measured corpus accuracy. Empty text pages receive a scan target. A bounded target can span physical pages. Continuation flags identify cuts, with separately bounded context and BLAKE3 ownership keys derived from the source hash and ordered page/glyph intervals. Context size belongs in downstream request configuration, outside the stable target key.

Printed page namespaces are supplied by the edition. An explicit correction overrides PDF metadata, then unambiguous margin candidates are considered. Margin strings are tentative, including Roman-character sequences, and require review. No labels are synthesized from physical ordinals.

Local ReleaseSafe passed the prior 15/15 ingestion tests including inert image extraction. Combined Debug now passed 69/69, including region coverage, overlap independence, line and region caps, scan fallback, conflicting margins and label precedence. Hosted run 52749397126 covers b41aeff, before region planning. Remaining work includes document-level assembly, diagram extraction, real worker resource isolation, source authorization and representative evaluation.

### M3 in progress — initial revision packing

Added src/ingest/pack.zig. It consumes preorder v1 records with caller-persisted UUIDs, source anchors, passage paths, page spans, exercise scopes and inert asset bytes. It builds and sorts the eight native indexes, segments large lists, deduplicates and splits assets, groups semantic records around 256 KiB, and runs full validation before returning output. Fixed initial root chunk IDs 2–9 allow deterministic page allocation. Inputs, output, directory, validation scratch and allocation budget belong to the caller. The worker must supply a bounded allocator.

Local Debug zig build test passed 51/51. Two new cases compare complete repeated builds and read passages, deduplicated assets, pages and scoped problems back through the shared reader. Local ReleaseSafe native ingestion tests passed 17/17 before the packer. These are prepared record tests. Mapping raw EPUB/PDF content into records, persistent job identity allocation and end-to-end ingestion are outstanding.

### M3 in progress — registration and PDF drafts

Added borrowed source registration records, checks against trusted operator and rights inputs, generation and exact byte verification, and a deterministic simple PDF text-layer draft path. The adapter uses persisted page/paragraph IDs and one unreviewed text projection per page. It rejects missing labels for review and requests separate region processing for nontext objects, scanned pages or unknown characters. Draft output is caller-owned and retains label origins separately. Added schema-checked CBOR record encoding for ingestion.

Debug registration suite passed 52/52 including earlier tests. PDFium headers and linked tests passed 6/6, including synthetic registered PDF to validated QuillDoc to printed page retrieval, and revoked permission denial. Both hosted jobs for b41aeff passed in run 52749397126. Later work requires separate CI. Registration is in memory. Operator authentication, persistent catalog, isolated worker execution, fallback display authorization, correction persistence and region processing remain open.

### M3 in progress — EPUB to QuillDoc

Added EPUB spine conversion, typed inline runs, anchor-based cross-chapter links, ordered sections, table rows and cells, images, inert assets and supported equations. One source entry retains the EPUB hash. Each XHTML member receives its own exact byte hash and source label, with conservative whole-member UTF-8 provenance ranges. Parsing and hashing share a single decompressed member. Caller-supplied passage paths and UUIDs map to retained semantic blocks in preorder. No printed labels are inferred.

Combined local Debug passed 74/74 and lint passed. New synthetic package test reads a formatted passage and verifies navigation target identity after full packing. Unsupported MathML, unresolved links and ambiguous mixed block order request further processing. Remaining limitations include coarse source ranges, no persisted identity registry, incomplete handling of mixed content and EPUB layouts, and untested representative corpus accuracy.

### M3 in progress — isolated local draft worker

Added the internal IngestDraft Protobuf contract, Zig worker and Docker launcher. A trusted dispatcher supplies the registered source snapshot, operator decision and persisted identities. The local worker verifies the original digest, enforces configured source and document limits, and emits only validated binary drafts. The container has no network, capabilities or repository mount. The script runs a single job under an unprivileged uid with a read-only root, timeout and process limits. Docker here reports no cgroup driver and rejected its address-space flag. The launcher instead sets the address-space limit in the container shell before exec. This is a local development harness. It does not establish cloud isolation, durable job state, publication rights or identity persistence.

Local Debug install, worker, native tests, CLI, Protobuf and conformance build passed 47/47 steps and 74/74 tests. Lint passed. Earlier ReleaseSafe core run passed 52/52. The synthetic Roman PDF ran through the isolated worker and passed CLI validation. A changed source returned SourceChanged with zero output. A separate 128 MiB address-space run returned OutOfMemory with zero output. Added these checks to the existing PDFium job. No new workflow trigger or billable action.

### M3 in progress — bounded crop rendering and parser seeds

PDFium renders a device rectangle directly into a caller-owned BGRA buffer, with the full-page transform retained for source coordinate lookup. The crop test compares all rows to the same rectangle on the full page and verifies a doubled-resolution crop that fits the pixel cap where a full render would exceed it. EPUB path resolution has a Zig fuzz target with eight seed inputs.

Debug native ingestion passed 21/21, including the seed corpus. This is not a sustained fuzz run. Bun build, typecheck and tests passed on the preceding worker batch (3 tests, 33 assertions). Hosted checks for 05c6873 started as run 52751876857.

### M3 measurement — isolated process memory

Hosted run 52751876857 passed both jobs for 05c6873. Added a strictly typed Bun benchmark and four raw CSVs under benchmarks. Each run validated the same synthetic draft across 101 worker processes. Corrected the initial CSV header to bytes per Bun's resourceUsage contract. In Debug the three fixed temporary allocations touched most of their memory even for one page. Switched them to one anonymous Linux mapping with the same bounded slices and explicit unmap. Maximum repeated child RSS fell from 422,002,688 to 30,564,352 bytes. See benchmarks/README.md for timings and limitations. Worker build, typecheck and lint passed.

### M4 in progress — exact assignments and reciprocal rank fusion

Added bounded Zig assignment parsing and direct QuillDoc lookup for printed pages, scoped problems, numeric ranges and named passages. Scene names require edition-supplied passage mappings because v1 paths are publisher-assigned. Exact misses remain empty. The query checks document and revision before retrieval. The caller supplies an authorized edition. Added deterministic reciprocal rank fusion with a configurable offset, exact-order precedence, duplicate suppression and rational comparisons. Reject mismatched audience, revision or generation before merging. Scope checks do not replace authorization or partitioned retrieval.

Debug zig build test passed 56/56 using independent compressed textbook and literary fixtures plus rank tests. Covered repeated page labels, stale revisions, range limits, deterministic ties and audience mismatch. Native engine snapshot binding, relevance and ANN comparisons, and publication are outstanding. GPL/HCL review continues to gate distribution of linked Xapian binaries.

### M4 in progress — USearch candidate generation

Implemented single-owner cosine indexes with configurable dimensions, precision, connectivity, expansion and row capacity. One-based keys reference the generation's node table. Reject nonfinite or degenerate embeddings. A successful snapshot seals the builder. Reload checks trusted digest, metadata, size and connectivity before queries. The caller must bound and authenticate artifact bytes before native loading.

Local Debug usearch-test passed 2/2. Synthetic cosine ordering after reload was correct for float32, float16 and int8. This small ordering check does not establish ANN recall or production embedding quality.

### M4 in progress — lexical candidate generation

Implemented a narrow exception-translating C++ boundary for Xapian. Zig owns single-threaded builder and reader lifetimes, validates input lengths and enforces dense passage ordinals. Builders commit to local staging and compact to exclusive single-file Glass databases without renumbering. BM25 and quoted phrase queries use native Xapian tokenization and positions. No implicit wildcard expansion or application-supplied query language.

Local Debug xapian-test passed 2/2 with real linking, compaction, reload, row count rejection, post-seal write rejection and phrase separation. Corpus-specific tokenization, math normalization and relevance evaluation remain open. No linked binary was distributed.

### M4 in progress — paired immutable search shards

Added a SearchShard Protobuf manifest with revision, audience, model, configuration, node table, ordered embedding input digest and both artifact digests. The generation key hashes the encoded manifest. Reconstruct only changed edition/audience shards, verifying artifacts before reuse. A per-shard mutex serializes engine access and activation. Replacement engines load before activation. Retain one prior generation for explicitly authorized rollback. Caller-owned result copies survive swaps. The caller must pin a validated document, authorize scope and protect local artifact paths from replacement.

Local xapian-test passed 3/3 including the paired native test over a compressed QuillDoc, mixed candidate ranks, lexical-only fallback, modified embeddings, unchanged reuse, corrupt vector rejection, wrong audience, stale generation and rollback. ReleaseSafe bench-vector ran twice against exact cosine. Recall@10 was .989 for float32 and float16 and .954 for int8. Raw samples and conditions are in benchmarks. No production precision selected. Catalog-wide dispatch, GCS publication, real embedding and relevance evaluation, generation swap memory and Xapian licensing remain open.

### M5 in progress — authenticated metadata and range delivery

Added modular httpz routes for document metadata and authorized revision-pinned binary content and original reads. Request-scoped checks separate Google sign-in from approval and reject expired, suspended or revoked memberships. Unreviewed and reported publications require original-display permission. Explicit closed byte ranges are bounded. Strong digest/generation ETags, If-Match, exact Content-Range, private no-store headers and generation checks prevent combining revisions. Added an HTTPS-only Google REST transport with fixed origins and no automatic redirects, Identity Platform accounts lookup plus issuer, audience, provider and revocation checks, and GCS create-only uploads and pinned reads.

An initial overlapping clean build saw a changed module graph and a test helper name collision. Renamed the helper and reran all targets. Debug combined passed 84/84, then zig build test passed 59/59 with GCS and Identity fixtures. Real loopback httpz requests exercise status and body behavior including revocation between reads. GCS fixture checked generation 9007199254740993. Google responses and membership decisions are explicit test adapters. No live cloud or provider compatibility claim. Firestore adapters, dispatch, discovery, jobs and production entry point remain open.

### M5 in progress — Firestore publication and server composition

Added Firestore REST transactions, account membership reads, paginated catalog pointers, staged generation eligibility checks and activation with operator recheck, prior pointer comparison and atomic audit creation. Added a bounded httpz server entry point and attached-service-account access token cache. The application requires an explicit project, API key and private bucket. REST contracts and storage assumptions are in docs/API.md.

Local zig build test api passed 25/25 steps and 60/60 tests including live loopback pagination and scripted Firestore responses. Fixtures exercise transaction URL escaping, revoked roles, stale preconditions, duplicate publication and withdrawal. No Firestore emulator or GCP deployment was used. Hosted search batch dd42bce passed run 52805800070. Jobs, search routes, generation staging, real account verification and cloud validation remain outstanding.

### M5 in progress — fenced jobs

Added job identity and lifecycle in src/worker/jobs.zig, transactional Firestore persistence, operator-only PUT/GET/DELETE routes and durable dispatch intent. A stage key covers the source, edition revision, region, parser and configuration inputs. Claims increment a fence, expire and have finite retries. Late completions fail. An expired inference stage blocks for reconciliation. Queue delivery, durable artifact verification by the dispatching worker, and automatic reconciliation are still pending.

Local zig build test api passed 62/62 including state transitions and Firestore request fixtures covering duplicate creation, cancellation, stale completion and approval withdrawal. No queue or inference request ran.

### M5 in progress — structural REST retrieval

Added a bounded QuillDoc range adapter over immutable object storage, explicit scene mappings in publication metadata and a revision-pinned POST search route. Requests require a current membership and readable publication. Results carry semantic IDs and byte spans. Local zig build test api passed 62/62 including the real httpz loopback route resolving page 7 problem 1 over the compressed fixture and rejecting a missing namespace. No inference or external request occurred.

### M5 in progress — local and GCP execution

The local execution request adds a separate quill-local binary to keep development credentials and local files outside the GCP startup path. Both entry points share httpz, authorization policy, publication checks, range serving, structural search and job transitions. Local mode uses one loopback operator with a fresh secret on each startup, validated read-only files and atomic per-job JSON records behind a process lock. The synthetic exercise is authored content. The cloud catalog rejects this development state. The web range source and decoder worker accept a caller-supplied bearer token for trusted HTTPS and loopback URLs.

Local verification on Linux passed 62/62 Zig tests with both executables built. A smoke run of bun run dev served the synthetic catalog on a custom port and directory. Running quill-api without configuration returned MissingConfiguration. The separate-process Bun test passed 19 assertions covering credential permissions and rotation, an explicit file catalog, WASM asset reads, structural lookup, job idempotency and restart persistence, and rejection of unreviewed content without an original. Live GCP access and deployment remain untested. Local mode has no automatic job dispatch, cloud synchronization, multi-user directory or model calls.

Bun lint, build, type checking and the conformance and integration command passed with 4 integration tests and 52 assertions.

### M5 checkpoint integrity

Worker completion now checks authorization and the current lease, releases the transaction, reads the pinned object in ranges up to 1 MiB and compares BLAKE3 before opening the final transaction. The final write rechecks approval and fencing. The receipt limit matches the current 256 MiB GCS upload bound. The API and local builds passed with 63/63 Zig tests, including short final reads, changed generations, corrupted content, approval withdrawal during verification and persisted completion using test transports. Live worker delivery remains pending.

### M6 in progress — model policy and reservations

Added src/extraction/models.zig and src/storage/budgets.zig. Exact provider ID and region, lifecycle, task evaluation, image and batch support and token ceilings gate a quote. Rates use integer USD nanodollars with checked arithmetic. No provider IDs or prices are enabled by default. Helium requires exceptional failure, explicit enablement and both escalation caps. The provisional Helium naming rule requires a helium prefix pending provider validation.

Firestore reservations are keyed by stage and lease fence. A duplicate never authorizes dispatch. Preconfigured global, UID digest and document accounts are scoped to a trusted budget window. Escalation also debits a window allowance and a stage allowance across retries. Counters and receipt change in one transaction. Unknown usage holds the reservation. Reconciliation uses the original rates, records overruns and rejects inconsistent repeats. This initial single global account needs contention measurements and bounded workload allocation before production.

Local zig build test api local passed 66/66 tests. Synthetic transport coverage includes each insufficient account, transaction conflict, duplicate reservation, unknown outcome, subsequent budget exhaustion, reconciliation and conflicting usage. These tests do not establish live Firestore concurrency. No billable requests occurred. Worker lease binding, real price validation, direct Vertex dispatch, durable reconciliation scheduling and production budget configuration remain pending. Hosted Linux and PDFium checks passed on 8fceccb (run 52809698530), before the checkpoint and model changes.

### M6 in progress — reservation authorization

Budget transactions now derive the document from the fenced job and the billed member from the approved stage definition. The request must equal the registered model policy and ceiling. Membership and live worker ownership are checked in the transaction. Settlement stays possible after job expiry. Local zig build test api local passed 66/66 with additional negative assertions for revoked approval, revoked membership, wrong worker and altered ceiling. See docs/API.md for account provisioning and retry semantics. No inference was dispatched.

### M6 in progress — online text solution transport

Added the initial Vertex generateContent adapter for interactive full Flash text solutions. The scheduler must pin the BLAKE3 digest of the exact serialized payload in the approved request. The adapter confines the regional host to Google, bounds input and output, requires a new reservation before sending, and reconciles known usage even for incomplete answers. It requests structured steps, justifications, answer, assumptions and uncertainty with no tools. Unknown outcomes remain reserved. This path requires support for disabling thinking. The serialized byte estimate plus 256 units of overhead is provisional and requires provider calibration.

Local zig build test api local passed 67/67. Synthetic HTTP and Firestore fixtures checked payload changes, endpoint selection, reservation order, one call per fence, truncated results, held unknown costs and settled known usage. No provider endpoint was contacted. No worker or public route invokes the adapter yet. Offline batches, images, embeddings, request coalescing, revision storage and quality evaluation remain open.

### M6 in progress — scoped solution jobs

Added a canonical solution job identity over the pinned document revision, problem node and content hash, ordered dependency IDs and hashes, policy digest and explicit private, class or Hunter scope. Firestore solution lookup checks active publication, current membership, applicable class access and definition approval in the job transaction. Equivalent requests return the existing job or a completed candidate receipt. Callers must retry conflicts by repeating authorization. The internal scheduler must supply trusted references and check for satisfactory existing contributions first. This interface does not expose candidates directly to readers.

Local zig build test api local passed 68/68. Firestore fixtures covered two users sharing one queue entry, a verified object receipt, withdrawal, stale revision, membership and class revocation, private access and changed dependencies or policy. Live transaction races and the public solution workflow remain pending.

Solution reservations now revalidate the registered request key, billed member's scope and active publication inside the budget transaction. Local zig build test api local passed 68/68 with new withdrawal and changed-scope assertions that observed zero synthetic endpoint calls.

### M6 in progress — region evidence

Added src/extraction/regions.zig with cache identity over source, target, context, parser, prompt, schema, model and generation configuration. Model output uses bounded ordered source-line ranges, local parents and context references. Context cannot claim output. The merge requires contiguous coverage, explicit continuation agreement and unambiguous target anchors. Overlapping siblings and contradictory continuations fail for review. Nested subparts can share their parent's span. Candidate text remains unverified and has no authority to assign persistent IDs.

Local zig build test api local passed 69/69 including cross-region shared instructions, changes in context, unowned spans, unexpected URL fields, conflicting siblings, nested subparts, gaps and continuation errors. The limits of 1 MiB per response, 1024 candidates per region and 65536 per merge are provisional. Scanned pages with ambiguous line ownership require review. Multimodal batch submission, persistent cache lookup and semantic conversion remain pending.

Bun lint, build, type checking and conformance passed. All four Bun integration tests passed with 52 assertions.

### M6 in progress — durable extraction reuse

Jobs.checkpoint reads completed region_jobs receipts from the same document and an explicitly selected revision. The plan derives the stage key from the full extraction cache identity. The worker rechecks both approved definitions and the unchanged receipt after the object read. No global cache scan or new storage layer is needed. Jobs.finishExtraction enforces plan binding and shares the generation, digest, ownership and warning checks with reuse. Generic completion cannot bypass this validation. Warnings return ReviewRequired for the caller to route to human review.

Local zig build test api local passed 70/70. Synthetic transport tests cover same-revision and earlier-revision hits, missing and pending work, a changed prompt, generation mismatch, bad digest, approval withdrawal during read, rejected warning output, generic completion denial and a successful fenced write followed by retrieval. Live GCS/Firestore reuse, dispatch and review queue integration remain untested.

### M6 in progress — bounded retry timing

Added a durable retry_at timestamp to the shared job state and Firestore index fields. Transient and model failures back off from 5 seconds to 300 seconds with a finite attempt limit. Early delivery cannot claim the job. Exhausted model failures block for human review. Unknown usage remains blocked. The delay cap is provisional until queue measurements are available.

Local zig build test api local passed 71/71, including restored deadlines, capped delays, cancellation and unknown-outcome handling. Both hosted jobs on cb7b048 passed in run 52930623817. No cloud resources were created.

### M5 and M6 in progress — Cloud Tasks dispatch

Added the StageDelivery Protobuf, Cloud Tasks REST transport, paged Firestore dispatch scan and quill-dispatch executable. A pass reads only pending keys and resumes after a validated document name. Submission rechecks approval and sends an OIDC-authenticated request outside the Firestore transaction. Stable task names include the next fence. Dispatch intent remains pending until a transactional worker claim. Even a successful task creation or duplicate-name response cannot prove delivery. The dispatcher shares attached service account token handling with the API and has no object store configured.

Local zig build test api local dispatch proto passed 73/73 tests. Synthetic transports checked cursor ordering and database identity, OIDC audience, scheduled UTC dates, delivery decoding, repeat submissions, stale fences and revoked approval. Starting the executable without configuration, with 33 pages, or with a short cursor returned MissingConfiguration, InvalidPageLimit and InvalidCursor respectively. Bun lint, build, type checking and conformance passed with 4 integration tests and 52 assertions. No live tasks were submitted. Pending work includes authenticated worker HTTP handling, abandoned lease recovery, scheduling scans and live IAM and queue verification.

### M5 and M6 in progress — abandoned lease recovery

quill-dispatch now scans up to 32 expired leases before each dispatch pass and rechecks the current job transactionally. Recovery clears the lease, blocks ambiguous model outcomes and exhausted attempts, and checks approval before restoring deterministic work. The dispatcher now needs update access for region jobs. Local zig build test api local dispatch passed 74/74 including renewal races, repeat recovery, approval withdrawal and both inference stages. This was synthetic transport verification. Live Firestore permissions and behavior remain untested.

### M5 and M6 in progress — private validation worker

Added quill-validate and a bounded httpz endpoint for StageDelivery requests. Only Cloud Run IAM is intended to authenticate the invoker. Deployment must enforce private ingress and an invoker binding restricted to the queue account. No public API or quill-local route was added. The dispatcher currently selects validation stages only. The worker verifies a configuration-bound plan, claims the expected fence and checks pinned candidate and predecessor bytes, registered original hash, IDs, structure and revision mappings. Completion remains separate from publication. The 900 second lease, 256 MiB per file and 128 MiB scratch limits are provisional. Unlike the lazy reader, this full validation pass holds the files in memory.

Local zig build test api local dispatch validation-worker proto passed 75/75. A real httpz loopback test exercised two identical Protobuf deliveries with synthetic Firestore and artifact adapters. It observed a single completion and rejected bad content type and malformed input. Direct validation rejected missing predecessor, changed source digest and wrong revision. The standalone binary returned MissingConfiguration without Cloud Run settings. No live invoker authentication, GCS reads or deployment were tested.

Bun lint, build, type checking, conformance and four integration tests passed with 52 assertions.

### M5 and M7 in progress — internal identities

Cloud requests now resolve the verified Identity Platform subject through a project-specific identity_links record before looking up membership. Added administrative confirmation and atomic, create-only enrollment with an ordinary membership and an audit event. Existing installations need the identity migration and first administrator provisioning described in docs/API.md. No production data was accessed. Local mode retains its isolated operator.

The API and validation worker compiled. Local zig build test local passed 76/76. Synthetic account lookup and Firestore tests verified refusal of unlinked accounts, administrator checks, no role grants, no raw subject in writes, stable retry identity, denial after revocation and malformed link rejection.

Added transactional membership revocation with a current administrator check, update-time precondition, bounded reason codes and a create-only audit event. Local zig build test api local passed 76/76 including lost administrator privileges, role clearing, repeated revocation and subsequent access denial.

### M7 in progress — revision-aware anchors

Added a bounded revision-map lookup to the native query session and a collaboration anchor module. Capture retains exact text and up to 32 context bytes on each side at UTF-8 boundaries. Resolution checks content hashes first, then uses the immediate predecessor's explicit mappings or preserved logical ID. Multiple matches, deletions and selections spanning more than one replacement do not move the annotation automatically. Selection size is provisionally limited to 4096 bytes. Strings borrow the query arena.

Local zig build test passed 77/77. Paired QuillDoc fixtures exercised unchanged and merged nodes, split and deleted selections, forged exact text, ambiguity and multibyte offsets. Persistence and client integration remain pending.

### M7 in progress — scoped annotation persistence

Implemented private-by-default highlight and note routes with server-derived anchors, author deletion, retry-safe creation and bounded pagination. Local mode persists private notes across restarts. The Firestore adapter partitions by document and audience, checks membership, class and active publication transactionally, and validates every returned record. Search and annotations share the same bounded reader session implementation. No private context is returned in the annotation list.

Local zig build api local test passed 78/78. Firestore fixtures covered private isolation, malformed cross-partition replies, role checks, class revocation, publication withdrawal and deletion preconditions. Bun lint, build, type checking and conformance passed with four integration tests and 64 assertions. The local process test now covers invalid offsets, conflicting writes, private-only enforcement and persistence. Live Firestore queries, blocking, reporting, moderation and browser selection remain unverified or pending.

### M2 and M8 — semantic WASM lookup

Added manifest root and node lookup to the worker. The Zig WASM projection validates node fences, index pages, record offsets and semantic fields before returning plain text, label, kind, mathematical source, alternative text and child IDs. The native and WASM readers share the record boundary check. The TypeScript reader keeps up to 32 decoded chunks totaling 8 MiB per document. It follows only requested nodes.

Local zig build test wasm passed 78/78. Type checking passed and three decoder tests passed with 39 assertions including a real Web Worker reading the root, indexed problem lookup, child traversal, cache hits and missing IDs. The returned representation is a subset of QuillDoc and does not yet include inline styling, image bytes or all table attributes.

### M8 — local browser library

Built the Lit 3.3.3 application and reusable reader with KaTeX 0.19.6 and real Hawk² Alula 1.0.0-rc.1. Bun locks the upstream Alula monorepo archive at ea7f236a881e6dda6b174249fb8a07632ef3d4f3 because the registry package was unavailable. The build runs its TypeScript configuration before bundling and includes the MIT Alula and KaTeX notices and BSD Lit notices in zig-out/web/licenses.txt. Playwright Core 1.66.1 (Apache-2.0) is test tooling only.

The development proxy binds IPv4 loopback, checks Host and Origin and forwards only selected headers. It buffers at most 16 KiB of request data to give httpz a known body length. Binary range responses stream. Each reader checks both UUIDs against the catalog before decoding. Semantic material requiring simultaneous source display stays hidden. Sign-out terminates the worker and clears the in-memory credential.

Chromium exercised the real local API, synthetic catalog, worker range reads, structural lookup, private note creation and deletion, 375px layout width and sign-out. Fixed two integration failures involving relative worker URLs and streamed POST bodies. Google sign-in, original comparison, full semantic rendering, reviewer tools and cloud browser validation remain open.

Local verification passed frozen installation, Bun audit (16 packages), lint, build, conformance regeneration checks, five integration tests with 72 assertions and the standalone Chromium flow. No performance or hosted browser measurements.

### M8 — authorized original PDF pages

Added original_available to the shared catalog and a reusable PDF.js 6.5.438 viewer (Apache-2.0 notice included in the web bundle). The viewer uses authenticated byte ranges, one strong ETag, an initial PDF signature check and physical page navigation. It bounds source size at 512 MiB, concurrent range requests at eight and display resolution at 1600 by 2200 pixels before rounding. These are browser limits chosen to bound resource use. Neither document scripts nor interactive forms are enabled.

Local frozen install, audit (29 packages), lint, web build and five integration tests with 72 assertions passed. Chromium rendered dark pixels from tests/integration/quill.pdf and kept unreviewed text hidden. An injected ETag change exposed a worker shutdown error. Checking the initial range before starting the PDF worker fixed this case. The browser recheck passed including removal of the old canvas on failure. The test uses intercepted catalog and original responses for the PDF cases. It does not validate production transport, complex PDFs or fidelity. Authorized reviewed books can show the original above the text. Unreviewed books currently show only their source, pending verified page pairing.

### M2, M5 and M8 — pair assignment matches with source pages

Structural search now resolves each authorized match through the paged provenance index, checks the source digest and PDF media type, and returns a nullable zero-based source_ordinal. Multiple pages, byte anchors or absent provenance cannot identify one physical page. The application keeps the original visible, waits for rendering, then opens only the matched node. Changing the page or losing the source clears paired text. Multi-page matches still need a simultaneous multi-page presentation.

Both the local and GCP API binaries built. The native suite passed 78/78 including physical ordinal 3 for printed label 12, a different digest and absent provenance. Lint and five integration tests passed with 72 assertions. Chromium passed synthetic mapped and unmapped search responses, child suppression and ETag failure. The intercepted pairing test uses simulated search metadata with the real WASM reader and PDF.js canvas. Full PDF ingestion through to live paired retrieval and production cloud validation remain open.

### M3, M5 and M8 — local PDF comparison from ingestion

Added a shared browser harness and an integration test using the repository-owned roman.pdf and IngestDraft contract. The direct local worker invocation is restricted to the synthetic test fixture. The test validates the draft with quilldoc, registers the original and draft in a temporary catalog, signs in, requests page iv in the front namespace and checks two source ordinals of zero. It verifies both the page boundary and paragraph with the original on screen. No browser responses are intercepted in this test.

The live Chromium run passed, including a 375px layout check and HTTP 401 for an unauthenticated original range. Added it to the existing PDFium job, with hosted execution pending. This checks the local path for a single synthetic text page. Multi-page rendering, cloud publication and deployed authorization remain separate.

### M7 and M8 — visible highlights and responsive comparison

The reusable reader paints resolved anchors with the CSS Custom Highlight API. It converts canonical UTF-8 offsets to DOM UTF-16 indices and rejects byte offsets inside scalars, malformed selections and ranges over 4096 bytes. Highlighting preserves text nodes and the browser selection. Each reader removes its ranges when the view changes or closes. Only the current notes page is painted. Browsers without this API retain the notes list and passage navigation.

Chromium verified the selected text and deletion against the local API. The live PDF test checked the physical placement of the original to the left of the passage on desktop and above it at 375px. Six integration tests passed with 84 assertions including multibyte boundaries. This does not cover highlighting inside rendered formulas.

### M6 and M7 — correction proposals and independent approval

Added revision-pinned same-node corrections, an immutable Firestore adapter and GCP REST submission and approval handlers. Canonical record patches preserve identity, type and ordered children. Firestore checks approved membership, the active generation, original availability and the document's assigned subject. Independent approval additionally requires an unexpired, unrevoked appointment in that subject. The first decision for a document, revision and node wins through a create-only precondition. A different proposal requires explicit reconciliation. The overlay function accepts replay of the approved record, restores it over the original base and rejects divergent extraction. A caller must use trusted server identity and time.

Local verification after a clean cache rebuild passed both API builds, WASM, six Bun integration tests with 84 assertions and both Chromium flows. Zig tests increased from 78 to 79 and passed after adding the correction cases. A loopback httpz test with a Firestore transport fixture checked authentication, malformed submission, idempotent retry and self-review denial. Adapter tests exercised canonical payload round-trip, a changed proposal, competing approval, revocation, subject mismatch, stale revisions and repeated application. Hosted checks for 1f88e2c succeeded in run 52996480332. This predates the new browser workflow changes.

Outstanding work includes the reviewer queue, role management, structural edits, source-anchor patches, appeals and wiring approved overlays into complete publication rebuilds. The single-operator server cannot independently approve its own corrections. The Firestore adapter has not been exercised against a live service.

### M1, M6 and M7 — immutable same-node correction drafts

Added backend.rebuild.corrected for trusted approval batches over authorized ingestion inputs. It preserves persistent IDs, orders decisions by node preorder, emits explicit identity replacement mappings for changed content, rebuilds all eight native indexes and validates both containers before returning the draft. Approval-only changes must preserve source metadata, rights, assets, reading order, structure, page and passage spans and provenance. Partial page spans on changed nodes require explicit reconciliation. This path accepts no split or merge changes.

Local zig build test api local wasm passed all 33 steps and 80 tests. A two-edit case verifies identical output for either approval order, prior file immutability, changed problem label lookup, passage text, predecessor mappings, preservation of physical-page anchors and rejection of duplicate approvals, unapproved content, rights changes and anchor drift. The caller still needs a consistent decision snapshot, regenerated lexical and vector indexes and transactional publication. No draft was published.

### M5 and M7 — consistent review batches

Added a bounded, revision-scoped Firestore query to load immutable approvals in node order. Its digest identifies the complete batch. Activation of a new revision recomputes the digest inside the publication transaction and requires it to match the trusted staged generation. Index-only refreshes leave pending corrections in place. More than 256 approvals for one base require a larger batch implementation and fail closed.

Local zig build test passed 80/80 with a transport fixture checking ordered range bounds, wrong-revision rejection and both mismatched and matching staged digests. No Firestore production credentials were used. Hosted CI and end-to-end cloud publication remain separate checks.

### M6 and M7 — validate the approved content of a draft

A correction_batch in the private validation plan now pins the review set in the job configuration. After verifying object digests and revision bindings, the worker reloads the immutable decisions and checks each changed record against the approved before and after hashes. Missing or divergent decisions require reconciliation. A plan without the review field retains its original digest.

Clean local build of test, validation-worker, api, local and wasm passed 36/36 steps and 80 tests. Checks include legacy configuration compatibility, rejection without a review adapter, unordered approvals and an incomplete approval set. Full Cloud Tasks delivery of a correction batch against GCS and Firestore is unverified. Hosted run 52999057431 for fcf50eb passed both Linux and PDFium jobs before the rebuild changes.

### M7 — subject reviewer administration

Added administrator-only appointment, renewal and revocation for the GCP membership service. An appointment names one subject and member, has an explicit expiry and requires current membership. Transactions recheck the administrator and write a versioned appointment and a create-only event atomically. An exact retry is acknowledged without replaying the old state. A legacy appointment without an event can be revoked before renewing. Administrators may not appoint themselves.

Local zig build test api local validation-worker passed all 33 steps and 81 tests. The Firestore transport fixture exercised administrative permissions, expired requests, inactive targets, stale event preconditions, duplicate commands and replay after revocation. A real loopback request by a nonadministrator returned 403. No production role changes were made. The single-operator local server does not grant reviewer roles.

### M7 — subject-scoped review queue

Added paginated pending correction retrieval under the active document revision. Firestore verifies membership, subject assignment and reviewer appointment inside the read transaction. The query checks returned document paths, ordering and proposal scope. It filters self-authored and resolved entries. The API validates the base hash and returns the canonical candidate and physical source ordinal without internal author IDs. Four proposals per page bound read size. Older proposal documents need a partition field backfill if present.

Local zig build test api local passed 30/30 steps and 81 tests. Transport cases cover filtering, cursor use, role revocation, wrong subjects and resolved decisions. Loopback GET checked the empty queue. Live Firestore indexing, reviewer UI and end-to-end review are pending.

### M8 — browser access in both modes

The default build keeps the loopback token flow. A separate HTTPS build uses Identity Platform Google authorization codes and a memory-only ID token. The production build rejected a missing public key and compiled with a fixture key. Removed the generated test output from the production path. Hosted CI passed both jobs at fcf50eb (52999057431).

Local lint, typecheck, isolated Chromium sign-in, local reader, PDF comparison and six Bun integration tests (84 assertions) passed. Simulated responses exercised state mismatch, replay, membership denial, catalog access and logout. Live Google provider configuration, onboarding and GCP hosting remain unverified.

### M7 — plain text correction review

PUT now accepts text as an alternative to a canonical record. The server preserves all fields outside the encoded text, validates the regenerated node and applies the same transactional checks. A reviewer gets a preview only for bounded supported edits with identical surrounding bytes and a mapped original. Arbitrary canonical replacements still require full record review.

Local zig build test api local passed 30/30 steps and 81 tests. Cases include hidden extension changes, preserving extension bytes across UTF-8 length changes, unchanged and oversized edits, HTTP retries across representations and mixed input rejection. No live Firestore calls.

### M8 — reviewer workspace

The HTTPS reader can load pending corrections for an assigned subject on unreviewed PDFs. It withholds candidate text and approval until the corresponding physical PDF page renders. Page changes close the comparison. A successful decision clears the queue. Complex records still require a separate full record comparison.

Local lint, TypeScript, local reader, ingestion comparison and isolated identity browser tests passed. Chromium used a synthetic PDF and simulated authenticated range requests. The test rejected an unavailable page, withheld a complex record and observed exactly one explicit approval. Live authorization remains untested.

### M7 and M8 — submitting extraction corrections

The access query discovers the subject from Firestore, checks current appointment status and returns eligible text and its base hash on request. The browser binds the draft to the displayed match and source page, reuses the proposal ID during retries and discards the form on page changes. Reviewers no longer need to enter subject identifiers.

Local zig build test api local passed 30/30 steps and 81 tests including access discovery and invalid parameter checks. TypeScript and the isolated Chromium test passed. The browser decoded a compressed fixture via WASM, paired it with a synthetic PDF, submitted a text correction and reviewed a separate fixture proposal. The test intercepts authentication, mapping and persistence. No live cloud verification.

### Local runtime — single command

After tool preparation and frozen dependency installation, bun run local builds the native local server, WASM and local web assets, then starts the browser proxy with its own loopback API child. The child receives only the port and local directory settings. A failed API stops the proxy. The existing separate commands remain available.

Ran bun run local with a temporary directory on ports 29183 and 29184. The proxy returned the Quill page and an authenticated Exercise catalog. SIGINT stopped the launcher and API. Chromium passed the local reader and ingestion comparison with the combined launcher, including rebinding the API port after shutdown. Seven integration tests passed with 86 assertions, including startup failure on an invalid catalog. Lint and typecheck passed.

### M6 — solution dependency resolution

Added bounded resolution from an authorized validated revision. The resolver binds a whole problem, shared instructions, descendants including figures and one level of direct references. Record content hashes cover embedded asset IDs. Subparts require their parent problem. Direct references never recursively expand. Caller-owned storage holds at most 128 dependencies with 512 direct references scanned.

The first test used the compressed fixture, which lacks the multipart figure. Switched to the dedicated exercise fixture. Local zig build test passed 24/24 steps and 82 tests including insufficient storage, parent requirements and cache invalidation for each dependency. Scheduler integration and inference remain pending.

### M0 — GNU source availability

Hosted run 53165986128 passed PDFium. Linux failed during preparation after four connection timeouts to ftp.gnu.org for m4. Added the kernel.org GNU mirror for m4 and GMP with the original host as fallback and a 15-second connection timeout. The archive versions and required hashes are unchanged. Both mirror downloads matched their pins. bash -n passed for both scripts. A local two-source test rejected an incorrect archive then accepted the exact pinned bytes.

### M8 — notebook audiences

The cloud notebook opens privately for each reviewed book. Readers can select Hunter or a class by compact ID. Loading, paging, writing and deleting use the selected scope. The composer locks the audience while drafting and names it on the submit button. The single-operator browser keeps private notes.

Local lint, typecheck and reader passed. Isolated Chromium exercised private, Hunter and class lists, class submission and returning to a private view using mocked authenticated endpoints. Live class lookup and Firestore deployment remain open.

### M7 — immutable community solutions

Added revision-scoped PUT and paged GET for authored steps, justifications, final answer, assumptions and hints. The server captures the author and derives the dependency set from the pinned problem. Shared Firestore helpers recheck active publication, membership and optional class grants. Create-only writes permit exact retries. Local storage is private, bounded per problem and atomically replaced. Unreviewed contributions publish without automated checks.

A clean build before this change passed 36/36 steps and 82 tests. After integration zig build test api local passed 30/30 steps and 82 tests. Firestore transport tests exercised revocation, author mismatch, idempotency, conflicts and wrong partitions. Seven Bun integration tests passed with 100 assertions, including private submission across restarts, invalid inputs and forged status rejection. No live GCP writes. Verification evidence, moderation, ranking and generated solution publication are pending.

### M8 — community solution interface

A generic problem action callback lets the application attach a problem-specific Lit panel to the reusable reader. The panel loads a selected scope on demand, supports multiple justified steps, shows hints separately and labels unreviewed submissions. Each form keeps one revision ID for retries.

Chromium created and reopened a two-step private solution with a hint against the real loopback server. Local PDF comparison and simulated cloud identity tests passed. Typecheck passed. A second formatting pass fixed wrapping in solutions.ts and lint passed on rerun. Cloud shared solution submission has transport coverage only.

### M7 and M8 — independent human solution review

The first independent review of a shared solution binds an appointed reviewer, subject, timestamp, assessments of reasoning and answer and a digest of the entire immutable revision. Version 1 uses server-serialized JSON for the digest. The API rechecks permissions and the browser requires an explicit outcome. Private solutions remain outside this workflow. Further dispute resolution and recommendation ordering are pending.

Hosted checks on 23ce254 passed both jobs (53167352388). For this change local zig build test api local passed 30/30 steps and 82 tests. Firestore fixtures exercised stale digests, self review, revocation, idempotency and conflicts. Seven integration tests passed with 104 assertions including private review denial. After fixing the decision selector to use its accessible role, Chromium passed simulated cloud and local reader tests. Typecheck and lint passed. No live GCP activity.

### M7 and M8 — shared solution recommendations

Shared submissions and human decisions now update a separate ordered Firestore pointer collection atomically. The top four use verified-first ordering across the partition. Disputed and rejected items remain inspectable under all submissions. Recommendations revalidate evidence and pointer ordering and fail closed on stale tiers. The future automatic-check tier is reserved. Older shared data needs a trusted backfill before rollout.

Local zig build test api local passed 30/30 steps and 82 tests. Transport tests exercised promotion, stale pointers, dispute and rejection removal and alternatives. Simulated Chromium, seven Bun integration tests (104 assertions), typecheck and lint passed. No live Firestore query was issued.

### M7 and M8 — contribution events and personal reputation

Accepted corrections and verified solutions now atomically create a source-keyed event with reviewer attribution and increment global and subject counts. The signed-in member can view personal counts across subjects or for one compact subject ID. Weights are configurable with no assumed points or automatic role assignment.

Local zig build test api local passed 30/30 steps and 82 tests after renaming a shadowed test variable. Firestore fixtures checked event keys, beneficiaries and both transforms. Loopback tests checked authentication, subject selection, missing counts, malformed IDs and weighted totals. Simulated Chromium, typecheck and lint passed. Live projection rebuilds, reversals, votes, reports and moderation remain pending.

### M7 and M8 — shared solution reports

Class and Hunter participants can submit one reasoned report per solution revision. An opaque key binds the member, permission partition and solution. The transaction rechecks membership and publication, rejects self-reporting, compares the immutable digest and uses create-only writes. Reports remain separate from ranking, reputation and public responses.

Local zig build test api local passed 30/30 steps and 82 tests after correcting an array-to-slice conversion. Seven Bun integration tests passed with 108 assertions, including malformed and forbidden local submissions. Simulated Chromium, typecheck and lint passed. Moderator triage and decisions remain pending.

### M7 and M8 — restricted report queue

The moderator view scans up to four reports from the current problem and shared scope, checks each against its immutable solution and excludes the actor's own reports and submissions. Returned cases omit user identifiers. The browser can close or page the queue.

A clean zig build test api local validation-worker wasm passed 36/36 steps and 82 tests, including moderator access, conflict exclusions, cursor ordering and class revocation. Isolated Chromium and typecheck passed. No production role assignment or live access test.

### M7 and M8 — moderation audit and compensating events

Authorized independent moderators can dismiss a case or confirm it and withdraw the exact shared solution. The transaction stores an immutable audit decision, suppresses withdrawn content, removes the recommendation and credits the confirmed report. For verified solutions it checks the original award before creating a compensating event and decrementing both projections. No reviewer, author or reporter may moderate their own case. Appeals and reinstatement remain open.

Local zig build test api local passed 30/30 steps and 82 tests after correcting a misplaced recommendation check. The transport fixture checks forbidden and stale decisions, dismissal, withdrawal, retry, conflicting outcomes, suppression and reversal writes. Bun integration passed seven tests with 112 assertions. Chromium passed local reading, ingestion comparison and simulated cloud moderation. Typecheck and lint passed. Live Firestore transactions remain unverified.

### M7 and M8 — useful votes

Shared solutions accept one positive vote per eligible member. Firestore checks the current digest and scope, serializes reciprocal votes on an unordered pair and creates a vote, award event and projections atomically. The configurable reciprocal window defaults to one day to discourage immediate exchanges. Withdrawal uses the transactionally maintained vote count for a compensating event. No automatic privileges or default vote points.

Both hosted jobs passed on 8bd517b (53292697229). A repeated local run caught a timestamp race in reciprocal checks. The timestamp now follows the pair read and future timestamps fail closed. Added a concurrent transport test that pauses one transaction after its reads and simulates Firestore rejecting the losing commit. Local zig build test api local passed 30/30 steps and 82 tests, followed by another 82-test pass. Seven Bun tests with 114 assertions, simulated Chromium, typecheck and lint passed. Live contention and broader abuse detection remain unverified.

### M7 — isolated polynomial checks

Added the optional Linux quill-verify process using the pinned SymEngine C API. It compares real univariate polynomials, substitutes one rational candidate on both sides or differentiates a proposed antiderivative. A flat backward-only graph bounds parsing and evaluation. The initial caps of 128 nodes, 512 unfolded nodes per expression, depth and degree 32 and 4,096 expanded terms constrain repeated squaring before native allocation. The worker limits address space to 256 MiB and CPU to two seconds. Unsupported requests are inconclusive. Valid results include the input BLAKE3, version, domain and scope.

Local zig build verifier symengine-test passed 6/6 steps and the ABI test. Five Bun tests ran 24 child processes with 72 assertions, including malformed references, oversized requests, unsupported domains and excessive expansion. Lint and typecheck passed. Added these checks to the offline CI job. Solution binding, supervised timeouts, persistent evidence, units and numerical checks remain open. No linked binaries distributed.

### M7 — symbolic worker supervision

The single-threaded CLI now forks after parsing and gives the symbolic child a three-second wall deadline in addition to the CPU and address-space limits. The parent reaps the child and maps abnormal exits and timeouts to inconclusive. Only two explicit child exit codes represent mathematical outcomes. The outer caller should still bound input delivery and process startup.

Local zig build verifier symengine-test passed 8/8 steps and two tests including a deliberately stalled child killed at a shortened deadline. All five Bun process tests (72 assertions) and lint passed again. Next bind checks to immutable solution revisions and retain evidence independently of human decisions.
