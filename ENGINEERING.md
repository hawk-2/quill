# Quill — Engineering Specification

**Hawk² · Revision 0.1 · 2026-12-28 · Pre-implementation**

## 1. Authority and decisions

TECHSPEC.md defines architecture, QUILLDOC.md defines the wire format, and PIPELINE.md defines processing and collaboration. This document governs implementation and operations. The selected stack is a Zig/Bun monorepo, Lit 3 and Alula, pinned native source builds, OpenTofu, GitHub Actions, GCP with a preferred US East deployment, Cloud Run revision canaries, and a single Hawk² Community License (HCL) for Quill and QuillDoc. Exact versions, numerical service objectives and capacity limits require validation. The layout and CI gates below are engineering defaults introduced by this specification.

## 2. Repository and ownership

```text
build.zig
build.zig.zon
bun.lock
package.json
LICENSE
src/
  quilldoc/       # schema, codec, reader, writer, validation
  search/         # Xapian, USearch, ranking, snapshots
  catalog/        # edition and publication records
  storage/        # GCS and Firestore adapters
  ingest/         # PDF/EPUB parsing and region planning
  extraction/     # inference, validation and correction
  solutions/      # contributions and generation
  verification/   # SymEngine and native checks
  collaboration/  # anchors, reputation and review
  auth/           # identity and membership policy
  server/         # httpz API and composition root
  worker/         # native job entry points
  wasm/           # bounded QuillDoc reader ABI
  cli/            # inspection, validation, packing
native/           # C/C++ shims and pinned build recipes
proto/            # serialized internal contracts
web/
  packages/quilldoc/
  packages/quill-reader/
  apps/quill/
infra/
  modules/
  environments/{dev,staging,prod}/
tests/{integration,e2e,conformance}/
fixtures/
benchmarks/
docs/
.github/workflows/
```

Keep QuillDoc independent of cloud, application state and UI. Search depends on canonical node identities, not frontend components. Domain modules depend on narrow interfaces for persistence and inference; concrete adapters are assembled at entry points. No cyclic module dependencies. Internal calls remain native; Protobuf is used only at serialized boundaries. Alula remains an external version-pinned Hawk² dependency, not a copied divergent design system. The reusable reader must not depend on Hunter membership logic.

## 3. Build and dependency policy

Zig Build owns native and WASM artifacts; Bun owns TypeScript workspaces, frontend checks and browser builds. No Bazel, Buck2 or additional primary build orchestrator. Upstream CMake/GN/Ninja tooling may be invoked by pinned native build recipes where necessary, especially PDFium. Do not rewrite upstream build systems merely to remove tools. Pin Zig, Bun, C/C++ toolchains, generators, dependency revisions and checksums; record target triples, flags and enabled features. Commit lockfiles. Fetch source in a controlled preparation step, verify hashes and build without unpinned network downloads. Cache native artifacts by complete input/toolchain/target digest, never by branch name alone.

| Dependency | Boundary |
|---|---|
| PDFium | Public C API; isolated native parsing |
| libzip, libxml2 | C APIs; bounded archive and XML processing |
| Xapian | Small owned C ABI wrapper; translate C++ exceptions |
| USearch | Native C interface |
| SymEngine | C wrapper; resource-limited verification |
| Zstandard, BLAKE3 | Compatible native/WASM implementations; cross-target fixtures |
| httpz | Pinned Zig dependency |
| Lit, Alula, KaTeX, PDF.js | Bun-managed frontend dependencies; exact versions validated |

Do not link PDFium, search engines or SymEngine into the browser decoder. Disable unnecessary dependency features. Audit transitive licenses, notices, vulnerabilities and source obligations before distribution. Xapian's GPL licensing is a material compatibility gate for HCL distribution; a C ABI wrapper does not remove copyleft obligations. Obtain a compatible licensing arrangement or revisit the dependency if necessary. Do not silently relicense the project. Generate an SBOM for each release and retain source provenance. The repository-wide HCL applies to Hawk²-authored code and specifications, not third-party code or educational materials. Confirm the canonical HCL text and contributor permissions before release.

## 4. Native and frontend conventions

Use explicit allocator ownership, bounded allocations, checked arithmetic and documented lifetimes. Free resources on every failure path; translate foreign errors into typed Zig errors without allowing C++ exceptions across ABI boundaries. Validate untrusted input before allocation and before foreign calls. Avoid global mutable state except deliberately synchronized process resources. Separate pure transformations from I/O. Use cancellation and deadlines for external requests. Never log secrets or raw private content. Keep production optimizations measurable and retain safety checks at untrusted boundaries.

TypeScript uses strict checking, Lit components and Alula tokens. Render semantic content as DOM, not canvas-only text. Run bounded WASM decoding in a Web Worker; no mandatory shared memory or threads. Provide scalar fallback for optional SIMD. Define ABI ownership and explicit release of WASM buffers; validate offsets before reading linear memory. Cache by immutable revision and authorization context; handle eviction and membership revocation. Test mobile Safari and Android Chrome alongside desktop browsers. Target WCAG 2.2 AA with keyboard, screen-reader, zoom and contrast checks. KaTeX trusted mode stays disabled for untrusted input; original PDF rendering uses PDF.js with active content disabled.

## 5. Build interfaces

Expose stable developer commands through Zig Build and Bun scripts. Proposed names below are implementation contracts to create, not commands verified to exist.

```sh
zig build
zig build test
zig build wasm
zig build conformance
zig build bench
bun install --frozen-lockfile
bun run typecheck
bun run test
bun run build
bun run test:e2e
```

Document bootstrap prerequisites and native build cache recovery. Produce Linux container binaries and browser WASM from pinned inputs. CLI and worker binaries share the same format validation library. Release manifests record Git commit, toolchain versions, native dependency digests, image digest, schema compatibility and build configuration. Rebuild independently and compare artifacts where deterministic tooling permits; document nondeterministic upstream components rather than claiming bit reproducibility without evidence.

## 6. Environments and infrastructure

Use separate GCP projects for development, staging and production where feasible. Local development uses synthetic fixtures, local adapters/emulators where supported, and fake inference by default; live paid inference is explicit. Never copy production student data into test environments. OpenTofu owns durable infrastructure and IAM; commit configuration and provider lockfiles, not secrets or state. Store state in a restricted versioned remote backend with locking; protect state as sensitive. Separate plan and apply permissions. Review destructive changes and require production approval. Document bootstrap and import of existing resources. Detect drift periodically.

Prefer US East, selecting an exact region only after verifying service and model availability, Firestore location constraints, latency and egress. Firestore location is a consequential creation-time decision. Co-locate GCS, compute and queues where supported; document any global inference endpoint or cross-region transfer. Provision private buckets, Firestore Standard, Cloud Run API/workers, Cloud Run Jobs, Cloud Tasks, Artifact Registry, Identity Platform, Secret Manager and monitoring. Enable CDN only after authorization/cache tests; add Pub/Sub only for justified fan-out. Use separate service identities for API, ingestion, publication and deployment; no long-lived service account keys. Set maximum instances, concurrency, timeouts and memory from measured workloads. Budget alerts supplement, not replace, application inference limits.

## 7. CI/CD

GitHub Actions runs on pull requests and protected main. Required checks: formatting, Zig build/tests, native dependency integration, TypeScript checks, frontend tests, format conformance, authorization integration, dependency/license audit and OpenTofu validation/plan for infrastructure changes. Run browser E2E and fuzz smoke tests on relevant changes; longer fuzz and performance runs on scheduled or release workflows. Pin third-party actions to immutable commit hashes. Untrusted PRs receive no production secrets, deployment identity or privileged writable caches. Use minimal workflow permissions.

On main, build and attest immutable images and WASM/web artifacts once, push to Artifact Registry, deploy staging by digest, run smoke and migration compatibility checks, then promote the same digest with approval. Authenticate to GCP through GitHub OIDC Workload Identity Federation restricted by repository, workflow/ref and environment. Production rollout uses Cloud Run revision traffic splitting; proposed progression 5%, 25%, 100%, with observation gates based on traffic volume and error/latency signals. For low traffic, supplement with synthetic probes. Roll back traffic to a known compatible revision on regression. Jobs are versioned independently; API and worker contracts must tolerate overlapping revisions. Never deploy incompatible Firestore changes with a traffic-only rollback plan.

## 8. Data evolution and publication

Use additive, backward-compatible Firestore fields and explicit schema versions. Deploy readers that understand old and new records before writers emit new shapes; backfill idempotently, verify, then remove old support in a later release. Provision required indexes before enabling queries. Avoid destructive migrations during canaries. Keep Protobuf field numbers stable and reserve removed numbers/names. QuillDoc compatibility follows its normative version rules, not application release numbers.

Document and search publication uses immutable GCS artifacts and transactional Firestore pointer swaps as defined in PIPELINE.md. Pin one coherent generation per request; retain previous compatible artifacts subject to rights and retention. Warm and validate new search snapshots before serving them. Rollback must not restore withdrawn content or revoked access. Clean orphaned artifacts only after checking active pointers, in-flight jobs and retention references. Keep job leases fenced and retries idempotent.

## 9. Testing strategy

| Layer | Required coverage |
|---|---|
| Unit | Codec, indexes, query parser, ranking, anchors, budget arithmetic, state transitions |
| Conformance | Golden valid/invalid QuillDoc fixtures, native/WASM agreement, deterministic encoding, range reads |
| Native integration | All six native libraries, ownership/error paths, malformed input, resource limits |
| Persistence | Firestore transactions, contention, retries, membership revocation, GCS generation preconditions |
| Pipeline | PDF/EPUB ground truth, cross-page problems, corrections, duplicate jobs, partial publication failure |
| Search | Exact structural lookup, phrase/math queries, ANN recall against exact baseline, scope isolation |
| Solutions | Optional verification, domain errors, inconclusive checks, reviewer attribution, revision invalidation |
| Browser | Mobile/desktop reading, original-page display, annotations, accessibility, cache eviction |
| Security | Unauthorized object/range requests, private search leakage, malicious archives/XML/PDF/CBOR, prompt injection |
| Recovery | Restore records/artifacts, replay jobs, rollback compatible generations, preserve withdrawals |

Use authorized, public-domain or synthetic fixtures with recorded provenance. Never commit student records or unauthorized textbook corpora. Test model adapters against deterministic recorded/synthetic responses; paid quality evaluation is a separate budgeted suite. Fuzz binary readers and parser boundaries with bounded resources, retain minimized regressions and use native sanitizers where supported. Verify native and WASM results against independently constructed fixtures, not only writer-reader round trips. Test failure injection at every publication boundary and concurrent budget reservation. No release may claim a passed check without recorded execution.

## 10. Performance and quality gates

Benchmark cold and warm runs separately on documented hardware, corpus, versions and concurrency. Report p50/p95/p99, throughput, memory and artifact size; repeat runs and retain raw results. Measure structural lookup and HTTP round trips, decoded bytes per request, mobile peak memory, lexical relevance, ANN recall@k, hybrid ranking, search snapshot startup and generation swap, Firestore reads/writes per session, ingestion cost and correction time. Compare QuillDoc with equivalently compressed/indexed ZIP baselines. Compare chunk sizes around the 256 KiB default without changing format limits. Measure inference fidelity on the representative corpus defined in PIPELINE.md. Establish numerical release thresholds after baseline measurements; do not invent performance guarantees. Regressions require investigation or an explicit reviewed exception.

## 11. Security and governance

Authentication is Identity Platform/Google OAuth with unrestricted email domains; access requires approved Hunter membership. Verify provider tokens and membership on the backend, enforce roles and class scopes on every access path. Use short-lived authorized object delivery; prevent shared cache leakage and stale authorization. Keep private notes out of shared indexes and model context. Limit parser and verifier CPU, memory, wall time and network access using native process/container isolation. Disable XML external entities and network resolution, reject archive traversal and decompression bombs, validate PDF and binary offsets. Treat source and model output as untrusted data; no model tool execution. Rate-limit abuse, reports and inference. Maintain audit records for privileged changes, with restricted access and retention. Provide student-appropriate reporting, blocking, moderation and deletion procedures. Content rights govern originals, derived content, snippets and downloads independently of software licensing.

## 12. Observability and cost

Emit structured logs with correlation IDs, revision/generation and error category; omit tokens, private notes, raw prompts and student identifiers unless strictly necessary and access-controlled. Monitor API latency/errors, queue age, lease failures, publication failures, search generation health, cold starts, memory, cache hit rates, Firestore operations and model usage. Alert on sustained failures, backlog and spending anomalies. Use sampled tracing and bounded log retention to avoid telemetry cost growth. Maintain a cost dashboard by environment and workload. Reserve inference budget transactionally before dispatch, reconcile usage, cap retries and Helium separately (zero until enabled); Pro prohibited. Set GCP budgets and alerts, maximum instances and queue dispatch limits. Document manual emergency switches for inference, ingestion and publication without disabling ordinary authorized reads.

## 13. Recovery and operations

Define and approve RPO/RTO before production; no untested recovery promises. Configure Firestore backups/export and recovery features as supported, GCS versioning/retention consistent with rights and deletion obligations, and protected infrastructure state. Keep backups access-restricted and test restoration into an isolated environment. Verify catalog pointers, object hashes, search generations and job reconciliation after restore. Reapply current withdrawals and membership revocations before serving restored data. Maintain runbooks for failed deployments, corrupt snapshots, runaway inference, quota exhaustion, compromised credentials, content takedown and membership incidents. Assign owners and escalation contacts before launch.

## 14. Implementation sequence and release gates

1. Pin toolchains and validate native dependency builds, licensing and Zig/httpz compatibility; establish CI and synthetic fixtures.
2. Implement QuillDoc reader/writer/validator/CLI and WASM conformance; benchmark range reads and mobile decoding.
3. Implement GCS/Firestore adapters, membership and catalog, authorized delivery and reusable reader.
4. Implement PDF/EPUB ingestion, adaptive extraction, corrections and coherent publication; benchmark model quality and costs.
5. Implement Xapian/USearch snapshots and hybrid search; measure recall and memory.
6. Implement community solutions, optional SymEngine checks, notes, reputation, reporting and moderation.
7. Provision staging, exercise recovery and canary deployment, audit rights and security, validate cost ceilings and accessibility before production.

Parallel work is permitted when interfaces are stable. Release blockers include unresolved license compatibility, unsupported native/WASM builds, invalid format fixtures, authorization leakage, missing source rights, untested recovery, unbounded paid inference and unavailable required regional services. Exact dependency versions, Protobuf generator, collection/index layouts, region, model IDs, SLOs, RPO/RTO and budget values remain implementation gates. No build, deployment or benchmark has been performed by writing this specification.
