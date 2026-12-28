# Quill — Technical Architecture Specification

**Organization:** Hawk²  
**Status:** Architecture baseline, pre-implementation  
**Revision:** 0.2 — 2026-12-28

## 1. Purpose and scope

Quill is a Hunter-exclusive assignment-oriented digital educational library. Membership is approved independently of email domain; no multi-school tenancy or external public registration. Talon manages assignments and schedules; Quill provides the material needed to complete and understand them. Quill is not a replacement LMS, a physical textbook marketplace, or a lending platform.

Two principal workflows drive the architecture:

- **Assigned problems:** locate an exact textbook edition, printed page and exercise number; retrieve a typeset problem, shared instructions, diagrams, tables and subparts; access available solutions and verification evidence.
- **Assigned reading:** navigate a work by chapter, act, scene or passage; read the text and access anchored notes and explanations. Different translations and abridgments remain distinct. Page numbers are not assumed to correspond across editions.

Full-document reading remains available for authorized materials. The service supports structural, lexical and semantic retrieval, collaborative annotations, and AI-assisted extraction and solution generation with human correction.

## 2. Architectural requirements

- Optimize the read-heavy corpus independently of mutable application records.
- Retrieve individual passages and exercises without downloading complete textbooks.
- Perform expensive extraction and embedding generation during ingestion, not ordinary reads.
- Preserve source provenance and edition identity throughout extraction, retrieval and review.
- Support mobile browsers without requiring a native application.
- Keep human corrections authoritative over subsequent automated extraction.
- Use established database engines; do not develop another general-purpose storage engine.
- Prefer GCP-native managed infrastructure where it meets functional and economic requirements.
- Restrict ingestion, processing and distribution to materials for which the relevant rights exist.

## 3. Decision register

Accepted means agreed during architecture discussions, not implemented or benchmarked. Proposed means a leading candidate requiring approval. Open means no selection has been made.

| Area | Selection | Status |
|---|---|---|
| Systems language | Zig | Accepted |
| Cloud | Google Cloud Platform | Accepted |
| Application database | Firestore Standard | Accepted, cost validation pending |
| Object storage | Cloud Storage (GCS) | Accepted |
| Document format | QuillDoc, indexed binary container | Accepted architecture |
| Lexical search | Xapian | Accepted |
| Vector search | USearch | Accepted |
| Search orchestration | Zig | Accepted |
| AI extraction and solutions | Gemini on Vertex AI | Accepted family; models open |
| Embeddings | Vertex AI embedding models | Accepted family; model open |
| HTTP framework | httpz | Accepted, compatibility pending |
| Public API | REST/JSON | Accepted |
| Internal contracts | Protocol Buffers | Accepted |
| Deployment architecture | Modular monolith and separate ingestion workers | Accepted |
| Browser decoder | Zig WebAssembly | Accepted |
| Compute | Cloud Run / Cloud Run Jobs | Proposed service mapping |
| Delivery | Cloud CDN | Proposed |
| Queues/events | Cloud Tasks / Pub/Sub | Proposed |
| Identity | Identity Platform + Google OAuth; approved Hunter membership | Accepted direction |
| Frontend | Lit 3, TypeScript, Bun, Alula | Accepted |
| Mathematics rendering | KaTeX | Proposed |
| PDF processing | PDFium; PDF.js for original viewing | PDFium accepted; viewer proposed |
| EPUB processing | libzip + libxml2 | Accepted |
| Symbolic verification | Optional SymEngine + native Zig checks | Accepted |
| Build and infrastructure tooling | Zig Build + Bun; OpenTofu | Accepted |
| Repository and CI/CD | Monorepo; GitHub Actions | Accepted |
| Deployment | US East preference; Cloud Run revision canaries | Accepted |
| License | Single Hawk² Community License for Quill and QuillDoc | Accepted; compatibility gate |

## 4. System architecture

```mermaid
flowchart TD
    U[Browser / reusable reader] --> A[Zig HTTP API]
    U --> D[Authorized document delivery]
    D --> G[GCS: immutable QuillDoc and assets]
    A --> F[Firestore: mutable records]
    A --> S[Search module: Xapian + USearch]
    S --> I[Versioned search snapshots in GCS]
    A --> Q[Durable job dispatch]
    Q --> W[Ingestion and solution workers]
    W --> V[Vertex AI Gemini and embeddings]
    W --> G
    W --> F
    W --> I
    R[Human review interface] --> A
```

The API is a modular monolith. Search, catalog, collaboration, authorization and job orchestration are logical modules rather than mandatory network services. Ingestion workers deploy independently because PDF processing, inference and index construction have different resource and execution-time requirements from interactive requests. Search serving may be separated later if measured memory or scaling behavior warrants it.

## 5. Cloud platform

### 5.1 Why GCP

Quill combines persistent document storage, bandwidth-intensive reading, bursty extraction jobs, search indexes and model inference. GCP offers managed services for each workload with a common identity and permissions model. Vertex AI provides direct access to Gemini's document-processing capabilities and embedding models, making GCP especially attractive for the ingestion pipeline.

Fly.io remains viable for general application hosting, but Quill would require assembling more of its storage, job orchestration and AI infrastructure separately. GCP is selected to reduce operational integration work and allow each workload to scale independently. This is an architectural preference, not a claim that Fly.io cannot handle the traffic or that GCP is universally cheaper.

### 5.2 Proposed service mapping

| Service | Responsibility |
|---|---|
| Cloud Run | Stateless HTTP API; initial search serving candidate |
| Cloud Run Jobs | Batch extraction, conversion and index builds |
| Cloud Storage | Originals, QuillDoc, assets, index snapshots |
| Cloud CDN | Cache authorized immutable document responses where appropriate |
| Firestore | Catalog, collaboration, verification and job state |
| Cloud Tasks | Bounded asynchronous work and retry scheduling |
| Pub/Sub | Event fan-out when multiple independent consumers are needed |
| Vertex AI | Gemini and embedding inference |
| Identity Platform | Google OAuth authentication; membership enforced separately |
| Secret Manager | Runtime secrets |
| Artifact Registry | Container images |
| Cloud Logging / Monitoring | Operational telemetry and alerts |

Cloud Tasks and Pub/Sub have distinct responsibilities; do not introduce both unless the workflows require them. Use service identities and least-privilege IAM rather than long-lived service account keys. US East is preferred; exact region, quotas, CDN configuration and capacity remain validation tasks. Co-locate services where feasible and account for cross-region transfer and inference availability.

## 6. Backend language and interfaces

Zig is the primary systems language. Explicit allocation, predictable data layout, native C interoperability and WebAssembly compilation suit binary parsing, compression, retrieval and portable decoding. Rust was not selected as the primary language; C++ remains useful through established native dependencies. Java is excluded from the selected stack.

Use httpz for the HTTP API, subject to a build and concurrency compatibility spike. Public interfaces use REST/JSON for catalog, search, collaboration and job management. QuillDoc uses binary HTTP delivery with range support. Internal service contracts use Protobuf where a serialized boundary exists; in-process modules need not serialize calls merely to satisfy this convention. GCP services use supported REST or gRPC interfaces. The exact Zig compiler, Protobuf implementation, HTTP client and dependency versions must be pinned after interoperability testing.

Define stable error responses, pagination, request limits, authorization checks and idempotency semantics in the API specification. Mutations that may be retried must not create duplicate jobs, annotations or solution revisions.

## 7. Persistence and document delivery

### 7.1 Cloud Storage

Store original authorized source files, immutable QuillDoc versions, independently addressable assets where useful, and versioned search index artifacts in GCS. Published objects are immutable by application convention. Catalog records reference explicit versions and integrity metadata rather than mutable object names alone.

Use byte-range requests for partial reads. Verify actual CDN and origin behavior for partial responses, cache keys, CORS and content encoding. Do not apply whole-object transport compression that prevents efficient range access to the already compressed container. Private content requires authorization before delivery; signed access or an authorized delivery layer must not expose restricted content through shared caches.

### 7.2 Firestore Standard

Firestore stores mutable application records, not the canonical textbook body or search postings. QuillDoc and the dedicated search engines already satisfy complex retrieval requirements, making a record-oriented database a reasonable fit. Firestore provides managed scaling, indexed queries and transactions without an always-running SQL server.

Logical collections include works, editions, documents, users, annotations, highlights, solutions, solution revisions, verification records, extraction jobs and review tasks. These are conceptual entities, not a finalized collection layout. Define access patterns before composite indexes and denormalized projections. Avoid unbounded arrays and oversized documents; use paginated queries for large collections.

Cloud SQL PostgreSQL would provide joins, constraints and richer transactions but introduces instance management and baseline capacity costs. Bigtable is unnecessary for the current application-state workload. Firestore Enterprise is not selected. Standard Firestore's limited joins, application-enforced relationships, transaction contention and per-operation charges are accepted tradeoffs subject to workload validation.

The backend owns authorization and referential integrity. Use transactions or preconditions for revision publication and conflicting updates. GCS and Firestore do not share a transaction: upload and validate immutable artifacts before atomically updating the catalog pointer. Failed or abandoned builds remain unpublished and are eligible for controlled cleanup.

## 8. QuillDoc

QuillDoc is a publicly specified, portable, indexed binary document container, not a transactional database. Its purpose is to make semantic educational content directly addressable without reparsing an entire PDF or EPUB.

Accepted architectural direction:

- Little-endian binary container with a fixed-width directory.
- CBOR-encoded typed semantic nodes.
- Independently compressed Zstandard frames and bounded semantic chunks.
- BLAKE3 integrity metadata.
- Native indexes for node identifiers, printed page labels, exercises, structural sections, passages, assets and source references.
- Seekable native reads and HTTP range reads; shared Zig decoder compiled to WASM.
- Immutable published versions with external mutable collaboration records.

Nodes represent paragraphs, headings, equations, figures, tables, footnotes, exercise sets, individual problems and page boundaries. An exercise reference resolves shared instructions, subparts and required assets as well as the statement itself. Preserve source order and provenance. Distinguish printed page labels from physical PDF page indexes.

ZIP already supports random access to members. QuillDoc's intended advantage is native semantic addressing, bounded decoding and a standardized layout optimized for the reader, rather than a presumed universal compression advantage. Benchmark against ZIP with equivalent compression and indexing. A 256 KiB chunk target is an experimental starting point, not a format requirement.

The separate QUILLDOC.md defines header and directory fields, integer widths, offsets, schema evolution, identifier semantics, integrity coverage, compression limits, malformed-input handling and conformance requirements. Executable fixtures remain pending. Decoders must validate offsets and lengths, bound allocations and decompression, and reject unsupported required features. Original PDF/EPUB downloads remain separate where authorized; additional export formats are not committed for v1.

## 9. Search

### 9.1 Retrieval paths

Structural queries such as `page 941 problems 31–35` resolve directly through edition-specific QuillDoc indexes. Reading references such as `Act III Scene II` use structural indexes. Free-text and conceptual queries use lexical and semantic retrieval. Exact mathematical retrieval requires a dedicated normalization and indexing design; ordinary text tokenization is insufficient.

### 9.2 Xapian

Xapian is the selected lexical engine because it provides mature native inverted indexing, positional queries and BM25 relevance without a separate JVM or search server. Integrate through a narrow C ABI wrapper around its C++ interface. Define ownership, error translation and thread-safety rules at the boundary. Tokenization, stemming, phrase matching, multilingual text and mathematical notation require corpus-specific evaluation.

### 9.3 USearch

USearch is the selected vector retrieval library. Its native interface, approximate nearest-neighbor indexing and quantization options suit an immutable passage corpus. Generate embeddings during ingestion and associate them with document versions and stable node identifiers. Evaluate embedding dimensions, metric, quantization and ANN parameters against labeled retrieval queries. Use exact similarity as a quality baseline.

For illustration, 910,000 vectors at 768 dimensions require approximately 2.60 GiB in FP32 or 666.5 MiB in INT8 before index and metadata overhead. This is a sizing scenario, not a corpus forecast. Measure resident memory, recall, latency and cold-start behavior before choosing deployment capacity.

### 9.4 Orchestration and publication

Zig classifies queries, resolves structural references, invokes lexical/vector retrieval and combines candidates. Reciprocal rank fusion is a proposed initial hybrid ranking algorithm. Exact structural matches should not be displaced by unrelated semantic results. Apply authorization within retrieval or through access-scoped indexes; post-filtering alone must not leak restricted snippets or metadata and may reduce recall.

Build versioned Xapian and USearch snapshots, publish validated artifacts to GCS, and activate matching generations through a manifest. Instances load snapshots into local storage or memory as required by the libraries; GCS is not a memory-mapped filesystem. Preserve a consistent generation across lexical, vector and document references. Measure startup download costs and peak memory during generation swaps. Retain the previous generation for rollback.

Vertex AI Search is rejected on anticipated cost and limited need for its broader managed capabilities. SQLite FTS5 and Lucene are rejected by project technology preference. A fully custom search engine is not selected because established retrieval libraries reduce implementation and correctness risk. Exact cost comparisons and dependency/license compatibility remain to be verified.

## 10. Ingestion and AI

Gemini on Vertex AI is the selected model family for extraction and solution generation. Its document-oriented multimodal capabilities align with textbooks containing layout, equations and diagrams. Selection reflects the project's preference and expected suitability; extraction accuracy and cost must be measured against alternatives before pinning a model.

The ingestion pipeline is:

1. Register an authorized source, edition and source hash.
2. Parse or render source pages and establish printed-page mapping.
3. Segment layout into bounded extraction regions, preserving shared instructions and cross-page context.
4. Generate structured semantic content and LaTeX with Gemini.
5. Validate schema, numbering, completeness, references and mathematical rendering.
6. Publish automatically validated content with mandatory original-page display until human verification; accept reports and persistent corrections.
7. Build immutable QuillDoc and search artifacts; validate and publish a coherent version.

Use bounded retries, checkpoints and idempotent job identities. Preserve original AI output, model/configuration provenance and correction history. Re-extraction produces candidates; it must not silently overwrite human-approved content. PDFium, libzip and libxml2 are selected. EPUB uses deterministic conversion wherever possible; PDF extraction uses adaptive semantic regions with overlapping context. PIPELINE.md defines publication, review and correction rules. Full Flash is primary for mathematical extraction and solutions; Flash-Lite is reserved for empirically suitable simpler tasks. Helium is exceptional, separately capped and disabled until validated; Pro is prohibited. Batch offline work, reserve budgets before dispatch, and optimize cost per correct problem including human correction.

Treat document contents as untrusted data rather than instructions to the model. Restrict model tools and permissions, validate structured output, and isolate parsers from sensitive credentials. Enforce source-size and processing limits. Do not send private student data to inference unnecessarily.

## 11. Solutions and verification

Retrieve existing suitable solutions before generating new ones. If none exists, dispatch a bounded generation job using the exact problem revision, shared instructions, figures and relevant definitions. Coalesce equivalent authorized requests and cache by problem revision and generation configuration. Generated solutions are reusable candidates, not automatically verified answers.

Store structured steps, justifications, final answer, assumptions, provenance and verification records. Distinguish extraction verification from solution verification. Mathematical checks may include symbolic equivalence, numerical checks, units and domain restrictions; they do not establish the validity of every reasoning step. Human review remains necessary where automated checks cannot establish correctness. SymEngine is selected through its C API; native Zig checks supplement it. Automated verification is optional and is not a publication gate. Any authenticated member may contribute solutions.

Verified solutions should be available without imposing a common assignment deadline. Literary passage notes support evidence-based interpretation rather than a single canonical correct reading. Contributors, subject-scoped appointed reviewers, moderators and administrators have distinct privileges. Reputation is Stack Overflow-style, global and subject-specific; it does not automatically grant reviewer authority. PIPELINE.md defines review and dispute handling. Verification applies to a particular revision; edits require appropriate re-verification.

## 12. Collaboration and identity

Annotations, highlights and notes are stored separately from immutable documents. Anchor them to edition and document version, stable node identifiers and passage selectors. Exact text, surrounding context and UTF-8 byte positions follow QUILLDOC.md. When a new document version is published, migrate anchors only where correspondence is reliable; flag ambiguous anchors for review rather than silently attaching them elsewhere.

Identity Platform with Google OAuth is selected in principle. Personal accounts are permitted; verified Hunter membership is required independently of email domain. Proposed onboarding uses expiring invitations or administrator approval. Class membership uses approved invitations or authorized LMS integration. The backend must enforce document access, ownership, reviewer privileges and moderation permissions on every applicable operation. Private, class and Hunter-wide scopes are selected; there is no external public scope. Minimize student data collection, avoid unnecessary roster or age data, and define retention, deletion, reporting and moderation procedures before enabling shared student content.

## 13. Frontend and portability

Selected frontend stack: Lit 3, TypeScript, Bun and Alula, with KaTeX and PDF.js as proposed rendering dependencies. Lit aligns with Hawk²'s framework-independent Web Component design system. The semantic reader should remain reusable independently of the Quill application, including potential Talon integration.

Proposed package boundaries:

- `@hawk2/quilldoc`: TypeScript bindings for the Zig WASM decoder.
- `@hawk2/quill-reader`: semantic rendering, navigation, mathematical typesetting and annotation UI.
- `@hawk2/quill`: application shell and product workflows.

Render semantic nodes into the DOM with accessible navigation and mathematical alternatives. Decode bounded chunks in a Web Worker; avoid requiring WASM threads. Provide scalar decoding where SIMD is unavailable. Use incremental rendering and bounded caches for long documents. IndexedDB and Cache API are proposed local caching mechanisms; browser eviction and quota behavior must be handled. Offline access policy is open. Do not treat browser caches as permanent storage or bypass document rights through offline copies.

Test mobile Safari, Android Chrome and desktop browsers for WASM, range requests, rendering, accessibility and memory use. Sanitize untrusted markup and links; do not execute embedded document scripts. Target WCAG 2.2 AA, with manual accessibility checks in addition to automated tests.

## 14. Performance and cost model

Do not adopt unmeasured latency promises. Establish separate budgets for structural lookup, range transfer, decoding, lexical/vector search, collaboration reads, ingestion and solution generation. Measure p50/p95/p99, throughput, peak memory, cold starts, index size and retrieval quality on representative books and devices.

Track monthly cost as the sum of object storage, delivery and egress, Firestore operations and indexes, compute, model input/output, embedding generation, logging and ancillary services. Estimate costs from corpus size, active readers, requests per session, cache hit rate, annotation fan-out, ingestion pages and generated solutions. Include reprocessing and index rebuilds. Exact deployable model IDs, regional pricing, measured token consumption and traffic forecasts remain validation gates; historical prices are not production commitments.

Control costs with immutable caching, bounded retrieval, paginated records, deduplicated jobs, revision-aware solution reuse, configurable model budgets, inference concurrency limits and billing alerts. Compare Cloud Run search replicas against a dedicated serving topology if snapshot loading or memory duplication dominates cost.

## 15. Engineering and operations

ENGINEERING.md defines the monorepo layout, Zig Build and Bun toolchain, pinned native source builds, OpenTofu infrastructure, GitHub Actions CI/CD and Cloud Run revision-based canaries. Use separate environments, immutable release artifacts, least-privilege federated CI identities and compatibility-aware rollbacks. Preferred region is US East, subject to service availability and data location constraints.

Test format conformance, malformed inputs, native/WASM parity, extraction fidelity, search relevance, access isolation, concurrent edits, retries, publication failure and recovery. Benchmark before setting numerical SLOs and cost ceilings. See ENGINEERING.md for release gates, dependency audits, observability and recovery requirements.

## 16. Content governance and licensing

Record rights and provenance for each edition and asset. Ingestion permission, model processing permission, Hunter-wide distribution permission and download permission may differ. Do not assume a digital copy can be redistributed because a student possesses it. Enforce rights at retrieval and delivery, including snippets and cached artifacts. Establish correction, takedown and deletion workflows that also remove affected search generations and derived content as required.

Review dependency licenses before distribution, especially native search libraries and any linked wrappers. Quill and QuillDoc use one repository-wide Hawk² Community License (HCL) for Hawk²-authored materials. Third-party dependencies and educational content retain their own licenses. Xapian GPL compatibility is a material distribution gate; the C ABI wrapper does not remove copyleft obligations. Confirm canonical HCL text and resolve dependency compatibility before distribution.

## 17. Specification suite and implementation gates

| Document | Authority |
|---|---|
| TECHSPEC.md | Architecture and accepted technology decisions |
| QUILLDOC.md | Normative binary format and semantic schema |
| PIPELINE.md | Ingestion, inference, publication, collaboration and verification |
| ENGINEERING.md | Build, dependency policy, CI/CD, deployment and operational gates |

Detailed REST routes, Protobuf schemas, Firestore access patterns and frontend interfaces remain implementation design tasks. Exact dependency versions, native licensing compatibility, regional availability, model IDs, budgets, numerical quality thresholds and recovery objectives require validation. Initial spikes cover native builds, format conformance, mobile decoding, search recall and memory, extraction fidelity and Firestore costs. No implementation, benchmark, deployment or repository modification is represented as completed.
