[@Coding Style](plugin://coding-style@created-by-me-remote/) Quill — Initial Implementation Mandate

You are implementing Quill, Hawk²’s digital educational library and collaborative study platform for Hunter.

The repository contains four canonical specification documents:

* TECHSPEC.md — overall architecture and technology decisions.
* QUILLDOC.md — normative QuillDoc binary format specification.
* PIPELINE.md — ingestion, AI inference, publication, collaboration and verification.
* ENGINEERING.md — repository organization, build systems, testing, infrastructure and deployment.

Read all four documents in their entirety before writing implementation code.

1. Specification authority

The architecture has already been deliberately designed. Your responsibility is implementation, not architectural redesign.

Follow the specifications closely. Do not substitute technologies, simplify architectural requirements, introduce additional runtimes or reinterpret the product’s scope without explicit approval.

Where specifications overlap, the document responsible for that subsystem takes precedence. Record genuine contradictions and implementation ambiguities. Do not silently resolve consequential architectural conflicts.

Minor implementation decisions may be made independently when they preserve the specified architecture. Document these decisions and their rationale.

2. Non-negotiable technology selections

* Zig as the primary systems language.
* Zig Build for native and WASM compilation.
* Bun for frontend tooling and package management.
* Lit 3 and Hawk² Alula for the frontend.
* httpz for the HTTP backend.
* REST/JSON public APIs and Protobuf internal contracts.
* Google Cloud Platform for production infrastructure.
* Firestore Standard for mutable application state.
* Google Cloud Storage for immutable document and index artifacts.
* Xapian for lexical retrieval.
* USearch for vector retrieval.
* Native Zig hybrid ranking and structural retrieval.
* PDFium for PDF processing.
* libzip and libxml2 for EPUB processing.
* SymEngine for optional symbolic mathematical verification.
* Vertex AI for Gemini inference and embeddings.
* Google Cloud Identity Platform for authentication.
* OpenTofu for infrastructure management.
* GitHub Actions for CI/CD.
* A single monorepo governed by the Hawk² Community License.

Use pinned, reproducible native dependencies and C interoperability where appropriate.

Do not introduce SQLite, Java, Python workers, Rust application components, Vertex AI Search, LangChain, another storage engine or unnecessary microservices.

Do not replace established native libraries with handwritten substitutes.

3. Initial repository audit

Before implementation:

1. Inspect the complete repository and its existing history.
2. Read all four specifications.
3. Identify existing code, configuration and infrastructure.
4. Identify specification inconsistencies and missing prerequisites.
5. Establish a dependency compatibility matrix.
6. Determine an appropriate pinned Zig toolchain.
7. Investigate native dependency compilation, linking, licensing and target compatibility.
8. Produce an implementation plan with dependency-ordered milestones.

Maintain an IMPLEMENTATION.md document tracking milestones, completed work, outstanding work, blockers, architectural decisions and verification evidence.

Do not overwrite existing work unnecessarily.

4. Implementation sequence

M0 — Repository and build foundations

Establish the repository structure specified in ENGINEERING.md.

Implement:

* Zig Build configuration and dependency manifests.
* Bun workspace configuration and lockfile.
* Native dependency acquisition and reproducible build infrastructure.
* Protobuf generation infrastructure.
* Formatting, linting and testing commands.
* GitHub Actions CI.
* Local development documentation.
* Third-party dependency notices and licensing inventory.

Validate native dependency integration using actual compilation and linking tests.

Investigate Xapian’s GPL obligations and compatibility with HCL before distributing linked artifacts. Do not assume a C ABI wrapper resolves licensing incompatibility.

M1 — QuillDoc core

Implement the normative QuillDoc format defined in QUILLDOC.md.

This includes:

* Fixed-width file headers and chunk directory records.
* Little-endian binary encoding.
* Deterministic CBOR serialization.
* Independent Zstandard compression frames.
* BLAKE3 integrity validation.
* Persistent identifiers and content hashes.
* Semantic node types and field registries.
* Native paged indexes.
* Source provenance and revision mappings.
* Strict decoder validation and resource limits.

Implement both reader and writer functionality.

Do not treat the specification as a loose suggestion. Exact byte layouts, encoding rules, limits and invariants must be respected.

Produce executable conformance fixtures, including malformed and adversarial inputs.

M2 — QuillDoc access and tooling

Implement:

* Random-access file reading.
* Memory-mapped access where appropriate.
* Abstract range-based data sources.
* Lazy chunk decoding.
* Bounded caching.
* Structural retrieval of pages, problems, passages and assets.
* QuillDoc inspection and validation CLI.
* Zig WASM decoder and TypeScript bindings.

The reader must not require loading an entire document into memory.

Validate native and WASM decoding against identical fixtures.

M3 — Deterministic ingestion

Integrate PDFium, libzip and libxml2.

Implement:

* Source document validation.
* PDF rendering and text geometry extraction.
* Printed page mapping.
* EPUB container and reading-order parsing.
* Semantic conversion.
* Asset extraction.
* Source provenance.
* Adaptive extraction-region preparation.
* Deterministic QuillDoc generation where AI is unnecessary.

Treat all imported document content as untrusted data.

Use synthetic, public-domain or otherwise authorized test documents. Do not obtain or redistribute unauthorized textbook copies.

M4 — Search infrastructure

Integrate Xapian and USearch.

Implement:

* Lexical index construction.
* Semantic vector indexing.
* Structured assignment-query parsing.
* Native QuillDoc index retrieval.
* Hybrid ranking.
* Revision-aware search results.
* Immutable search index snapshots.
* Incremental index reconstruction.
* Retrieval correctness and performance benchmarks.

Exact page, problem and passage queries should use structural retrieval rather than AI inference.

M5 — Backend and persistence

Implement the modular Zig backend using httpz.

Establish:

* REST API contracts.
* Internal Protobuf contracts.
* Firestore persistence interfaces.
* GCS artifact interfaces.
* Authentication and authorization.
* Hunter-exclusive membership without email-domain restrictions.
* Document catalog and publication state.
* Revision-consistent artifact retrieval.
* Job management and idempotency.

Use local fixtures, emulators or explicit test adapters where production credentials are unavailable.

Do not pretend that mock integrations establish production compatibility.

M6 — AI pipeline

Implement the ingestion and solution-generation workflows specified in PIPELINE.md.

Requirements include:

* Direct Vertex AI integration.
* Adaptive region extraction.
* Structured model outputs.
* Extraction caching.
* Bounded retries and checkpointing.
* Transactional inference budget reservations.
* Full Flash for complex mathematical extraction and solution generation.
* Flash-Lite for simpler tasks.
* Strictly limited Helium escalation, disabled unless explicitly configured.
* No Pro models.
* Persistent human correction overlays.
* Revision-aware solution caching and request coalescing.

Model identifiers and budgets must remain configurable.

Do not dispatch billable inference during automated tests or without an explicitly configured budget.

M7 — Collaboration and verification

Implement:

* Private, class and Hunter-wide visibility.
* Highlights and passage annotations.
* Community-authored solutions.
* AI-generated solutions.
* Optional SymEngine verification.
* Human verification.
* Extraction corrections and error reports.
* Reputation events.
* Subject-scoped reviewer privileges.
* Moderation and audit records.

Automated verification must not be a prerequisite for community solution publication.

Unreviewed extracted content must display its original source page until human verification.

M8 — Frontend

Implement the frontend using Lit, Alula and Bun.

Include:

* Document catalog and search.
* Structured assignment queries.
* QuillDoc reader.
* Mathematical rendering.
* Original-page comparison.
* Annotation and solution interfaces.
* Verification status.
* Reviewer workspace.
* Reputation and moderation interfaces.
* Responsive mobile layouts.

Use the actual Hawk² Alula design system. Do not recreate it or introduce an unrelated component framework.

Keep reusable QuillDoc decoding and rendering components independent of the application shell.

M9 — Infrastructure and operational readiness

Implement the OpenTofu infrastructure and GitHub Actions deployment workflows specified in ENGINEERING.md.

Include environment separation, least-privilege IAM, Workload Identity Federation, immutable artifacts, Cloud Run revision-based canaries, monitoring, backups and cost controls.

Do not provision billable infrastructure or deploy production resources without explicit authorization.

5. Engineering quality

Write production-oriented code rather than demonstrations or placeholder implementations.

Requirements:

* Explicit allocation ownership and resource lifetimes.
* Bounded memory and concurrency.
* Correct error propagation.
* Checked arithmetic for binary parsing.
* Deterministic serialization.
* Clear module boundaries.
* Minimal runtime dependencies.
* Reproducible builds.
* Meaningful automated tests.
* Fuzz testing for untrusted parsers.
* Compatibility fixtures.
* Actual performance measurements.

Avoid unnecessary abstractions, speculative extensibility, duplicated implementations and boilerplate.

Do not hardcode successful results, silently suppress errors, weaken tests to obtain passing CI or report functionality that has not been implemented.

6. Verification and reporting

For each milestone:

1. Implement the functionality.
2. Run the relevant builds and tests.
3. Investigate and repair failures.
4. Record actual verification results.
5. Update IMPLEMENTATION.md.
6. Document remaining limitations.
7. Ensure earlier milestones have not regressed.

Distinguish between implemented, tested, benchmarked and production-validated functionality.

Never invent benchmark measurements, passing test results, dependency compatibility or cloud deployment success.

7. Execution mandate

Begin with the repository audit, M0 and M1.

Continue through M2 if the preceding milestones are genuinely complete and the available execution environment permits it.

Do not attempt to superficially implement every milestone in one pass. Prioritize a correct, tested foundation over breadth.

Work autonomously through ordinary implementation problems. Escalate only consequential specification conflicts, licensing blockers, unavailable dependencies or actions requiring external authorization.

Keep changes reviewable and logically organized.

At the end of the session, report:

* Milestones completed.
* Files and modules implemented.
* Build and test results.
* Actual benchmark results, if measured.
* Architectural decisions introduced.
* Specification inconsistencies discovered.
* Remaining blockers.
* Exact next implementation steps.

The objective is to build Quill according to its specifications, not merely to produce a repository that resembles a completed project.

Begin implementation now.
