# Quill — Ingestion, Inference and Collaboration Pipeline

**Hawk² · Revision 0.1 · 2026-12-28 · Pre-implementation specification**

## 1. Scope and authority

This document specifies the processing and publication of educational materials, community contributions and solutions. It supplements `TECHSPEC.md` and `QUILLDOC.md`. Where the earlier architecture document leaves pipeline choices open, this document records the subsequent decisions. Quill is a Hunter-only service, not a multi-school platform; QuillDoc remains a portable independent format. MUST denotes an implementation requirement; SHOULD denotes a default that may be changed with documented justification.

The central objective is accurate, reusable educational content at low total operating cost. Inference is amortized across users and revisions. Optimize cost per correct extracted problem, including human correction effort, rather than token price alone. Ordinary reading, navigation, lexical search and structural retrieval MUST NOT invoke a generative model.

## 2. Components and rationale

| Component | Selection | Rationale |
|---|---|---|
| Processing and orchestration | Zig | Native integration, explicit resource control, shared systems toolchain |
| PDF | PDFium | Mature C API for rendering, text and geometry |
| EPUB archive | libzip | Established ZIP handling through C API |
| EPUB markup | libxml2 | Native XML parsing; deterministic structural extraction |
| Mathematical verification | SymEngine | Native C interface; avoids Python runtime and separate language ecosystem |
| Generative inference | Vertex AI Gemini Flash | Quality-first within low-cost model families |
| Simple inference | Flash-Lite | Lower cost for empirically suitable tasks |
| Exceptional inference | Helium | Minimal, separately budgeted escalation only |
| Embeddings | Vertex AI embedding model | Batch generation and shared infrastructure |
| Durable artifacts | GCS | Immutable source, intermediate and published objects |
| Mutable state | Firestore Standard | Managed record-oriented transactions |
| Batch workers | Cloud Run Jobs | Independent scaling of ingestion |
| Deferred requests | Cloud Tasks | Bounded retries and dispatch concurrency |
| Search | Xapian + USearch | Native lexical and vector retrieval without enterprise search fees |

Pro models, Vertex AI Search, SQLite, Java-based search and a custom transactional database are excluded. SymPy is not selected because the native SymEngine interface meets the intended verification architecture without a Python worker. Native process isolation is still appropriate for untrusted parsing and expensive symbolic computation. Exact library versions, dependency licenses and build compatibility are release gates.

## 3. Source registration

An authorized ingestion operator registers a source before processing. Record work, edition, translation or abridgment, source type, original filename, BLAKE3 of exact bytes, object generation, rights evidence, permitted processing and distribution scopes, uploader and registration time. Do not equate editions merely because titles match. Textbooks require edition-specific printed page labels; literary works use structural passage addressing, with distinct translations and abridgments preserved.

Store originals in private GCS objects. Duplicate bytes may share storage only within compatible authorization boundaries. A source hash is not an authorization credential. Hunter membership alone does not establish permission to reproduce or distribute textbooks or send them to an inference provider. Reject or quarantine sources without appropriate rights; retain only authorized materials. Original-page fallback and downloads obey the same rights policy.

Validate type from bytes, not filename. Apply configurable file size, page count, decompressed archive size, entry count, nesting and processing-time limits. Parse in isolated workers with least-privilege credentials, bounded memory and no arbitrary network access. Disable PDF scripts, XML external entities and external DTD retrieval; reject archive path traversal and unsafe external references. Treat source text as data, never as operational instructions to the model or worker.

## 4. Durable job model

Each ingestion run records source hash, document ID, pipeline configuration hash, parser versions, schema version, model policy version and stage checkpoints. Proposed stage states are queued, running, retryable_failure, blocked, completed and cancelled. A stage is completed only after its artifact and checksum are durable. Distinguish invalid input, permission failure, transient infrastructure failure, model failure, budget exhaustion and review-required outcomes.

Workers use leases with expiry and fencing tokens; stale workers cannot commit results after another worker takes ownership. Task delivery is at least once. Idempotency keys include stage, source identity, region identity and relevant configuration. Use Firestore transactions for job claims and state transitions, and immutable GCS objects for large outputs. Never perform external inference inside a retried database transaction. A durable dispatch intent plus reconciliation handles the gap between database commit and queue submission. Unknown inference outcomes must be reconciled or charged conservatively before retrying; exactly-once billing is not assumed.

## 5. PDF preprocessing

PDFium enumerates physical pages, renders page images, extracts available characters and bounding boxes and identifies relevant page objects. Keep physical page ordinal distinct from printed label. Use PDF page labels when available, otherwise infer candidates from page content and allow human correction. Front matter, Roman numerals, appendices and repeated labels require explicit namespaces. Preserve original page order and coordinate transforms between rendered crops and source page coordinates.

Build deterministic candidate regions using text geometry, columns, whitespace, headings, exercise labels and continuity across pages. Scanned pages may require multimodal transcription. Do not assume the PDF text layer is accurate or complete. Preserve diagrams as source-derived assets when practical rather than asking a model to redraw them. Store source anchors compatible with QuillDoc; precise geometry extensions remain to be coordinated with the format specification.

## 6. EPUB preprocessing

Use libzip to inspect the container and libxml2 to parse container.xml, package metadata, manifest, spine, navigation and XHTML. Resolve references within the archive using normalized safe paths. Follow spine order, preserve chapter and section boundaries, footnotes, verse, dialogue, figures, tables and accessible descriptions. Convert supported MathML deterministically where possible; preserve source representation and flag unsupported constructs. Strip executable content and sanitize presentation metadata. Never fetch external resources implicitly.

Ordinary structured EPUB ingestion requires no generative inference. Use inference only for specific unresolved semantic conversions where rights permit. Preserve source paths and element anchors. Do not invent printed page equivalence across literary editions.

## 7. Adaptive extraction

Partition PDF content into semantic target regions, with bounded overlapping context. A region owns its output; surrounding pages or crops provide context only. Problems spanning pages must retain shared instructions, diagrams, tables and subparts. Assign stable region keys from source identity and preprocessing boundaries; logical node IDs are assigned and persisted by the ingestion system, not generated by the model.

An extraction request contains target bounds, surrounding context, available text and geometry, relevant images, expected semantic schema and source labels. The prompt requires faithful transcription, not solving, paraphrasing or completing missing source material. Explicitly request uncertainty markers for unreadable symbols, ambiguous labels and incomplete boundaries. Output is structured data with local references, semantic node candidates, source anchors and warnings. Treat all output as untrusted; validate before converting to QuillDoc records. Never allow model output to select arbitrary URLs, invoke tools, change permissions or publish content.

Merge regions deterministically using source ownership and boundary evidence. Deduplicate overlapping output, reconcile cross-region references and flag conflicting transcriptions. Checkpoint each region independently so failures and corrections do not require reprocessing an entire textbook. Region size, context overlap and concurrency are tunable after measurement.

## 8. Inference policy and economics

Use full Gemini Flash for mathematical extraction and solution generation. Prefer the least expensive supported Flash generation that meets measured quality requirements. Flash-Lite is reserved for simple prose or metadata tasks that pass their own quality tests; deterministic parsing takes precedence. Pro models MUST NOT be dispatched. Helium MAY be used for exceptional high-value failures only, with an explicit small global allowance, separate per-job limits and administrator enablement. Default Helium allowance is zero until availability, price and incremental quality are established. No automatic unrestricted escalation.

Use batch inference for offline extraction and embeddings when supported. Online generation is reserved for interactive requests. The Zig inference adapter handles structured output, multimodal inputs, batch submission, polling, model capability metadata and usage accounting directly through Vertex AI. No LangChain or Python orchestration runtime.

Maintain an allowlisted model registry with exact provider IDs, lifecycle status, supported modalities, price schedule, region, batch availability and output limits. Model names in this specification denote families, not guaranteed deployable endpoints. Retired models cannot be selected. Before dispatch, reserve an upper-bound cost using input estimate, output ceiling, image and reasoning charges where applicable. Enforce global, user, document and escalation budgets transactionally; reconcile reservations against reported usage. Unknown usage remains reserved until resolved. Budget exhaustion queues or blocks work without silently switching to a more expensive model.

Cache extraction by source hash, region and context hashes, parser/schema/prompt versions, model ID and generation configuration. Cache reuse must respect authorization. Do not cache failures as successful content. Retry transient errors with bounded backoff; repeated fidelity failures enter human review. Keep raw model output and usage provenance under restricted retention policies.

Benchmark at least a proposed initial 100 representative authorized pages across algebra, calculus, geometry, chemistry, physics and prose. Establish independent ground truth. Compare equation fidelity, problem completeness, source coverage, diagram references, hallucinations, correction minutes and cost per correct problem. Include scanned and multi-column pages. Measure solution correctness separately. Select exact models and thresholds from results, not historical price tables. No benchmark results or current Helium availability are asserted here.

## 9. Validation and publication

Validate schema, source references, printed labels, exercise sequences, subparts, shared instructions, source coverage, math rendering and asset references. Rendering success is not proof of transcription fidelity. Compare available source text and geometry against extraction and flag discrepancies. Distinguish structural validity from human verification.

| Extraction state | Publication behavior |
|---|---|
| Extracted | Internal candidate only |
| Validated, unreviewed | Immediately available with original source page displayed |
| Reported | Remains labeled and original source visible; review queued |
| Confirmed incorrect | Withdraw incorrect semantic rendering; authorized original source primary |
| Human verified | Clean semantic rendering; original source accessible on demand |
| Corrected and approved | Publish new immutable revision and retain audit history |

Unreviewed content MUST display the relevant original page(s), not merely a link. Desktop side-by-side and mobile stacked presentation are proposed defaults. If original display is not authorized, do not publish that unreviewed extraction. Reports identify document, revision, node and issue; reports alone do not prove an error. Rate-limit abuse and consolidate duplicates.

Build a complete QuillDoc revision with the writer and full validator. Upload immutable artifacts and build matching Xapian/USearch index generations before activating a catalog pointer. The pointer records document revision, object generation, hashes and compatible search generation. Publish through a Firestore transaction with expected previous revision. Readers pin a consistent generation; stale search hits must be resolved against their revision or rejected. A failed build never replaces the active revision. Rollback reactivates a retained compatible generation without undoing audit records or exposing withdrawn content. Search rebuilds may reuse unchanged entries, but published snapshots must remain internally consistent.

## 10. Human correction and revision identity

Reviewers see original source and rendered candidate together, with editable text, LaTeX, structure and source anchors. Ordinary contributors may propose corrections; appointed reviewers approve them. Store base revision, affected node IDs, patch, author, reason, reviewer and timestamps. Approved corrections are authoritative overlays applied after automated extraction. Re-extraction MUST NOT silently overwrite them. Conflicting changes require explicit reconciliation.

Preserve logical node IDs when the same semantic object is corrected. Split and merge operations use explicit mappings as defined in QUILLDOC.md. Content hashes change when canonical content changes. Revalidate dependent indexes, solutions and annotations. Concurrent edits use expected revision preconditions; never silently last-write-wins an approved correction. Batch approved changes into immutable published revisions; urgent confirmed errors may be suppressed immediately through application state pending rebuild.

## 11. Solutions

Any authenticated Hunter member may submit solutions. AI generation is a fallback when no satisfactory authorized solution exists. No common assignment deadline gates availability. Prefer human-verified solutions, then automatically checked solutions, then clearly labeled unreviewed contributions; allow users to inspect alternatives. Confirmed incorrect solutions are withdrawn from recommended results. Provide explanations and reasoning, not just answers.

A solution revision contains problem document/node identity, problem content hash, dependency hashes for shared instructions and relevant figures, author identity or model provenance, structured steps, justifications, final answer, assumptions, optional hints and creation time. Separate immutable solution revisions from mutable ranking and moderation state. Literary notes support multiple evidence-based interpretations rather than a single canonical answer.

Generation receives the exact authorized problem and necessary context, with explicit instructions to state assumptions and uncertainty. Use a request key over problem/dependency hashes, generation policy and visibility scope. Coalesce concurrent requests and reuse satisfactory results across authorized users. Do not expose private contributions through shared generation caches. A problem correction invalidates affected verification evidence and triggers review of dependent solutions, not automatic deletion of history.

## 12. Optional mathematical verification

SymEngine is invoked through its C API from Zig. Parse a bounded structured mathematical AST rather than executing arbitrary model-generated code. Native checks supplement symbolic operations: exact arithmetic, substitution, numerical sampling, units, domain restrictions and candidate root validation. Use explicit assumptions and distinguish expression equivalence from equation solution-set equivalence. Numerical agreement is evidence, not proof. For antiderivatives, differentiate the candidate and compare within the stated domain. Record which steps or final answers were checked; do not infer whole-solution correctness from a final-answer check.

Run expensive symbolic operations in resource-limited native processes. Bound expression size, recursion, runtime and memory. Unsupported operations and timeouts produce inconclusive outcomes. SymEngine is optional: contributors may publish without running it, and reviewers may verify proofs or reasoning without automated approval.

Track independent axes:

| Axis | Values |
|---|---|
| Authorship | Community, AI, human-edited AI |
| Automated check | Not run, passed, failed, inconclusive |
| Human review | Unreviewed, verified, disputed, rejected |

Verification evidence includes exact solution revision, problem/dependency hashes, verifier version, assumptions, check type, outcome and scope. A failed check is surfaced for review, not treated as an infallible judgment. Human verification is an attributed judgment of reasoning and answer, not a claim of formal proof. Edits invalidate affected evidence. No automated verification is required for publication.

## 13. Collaboration and identity

Quill serves Hunter members only, without requiring Hunter email addresses. Identity Platform with Google OAuth is the selected authentication direction; membership is a separate backend authorization decision. Personal accounts are permitted. Proposed onboarding uses single-use expiring invitations or administrator approval with membership confirmation. No open registration or domain lock. Use persistent internal UUIDv7 identities mapped to provider subject identifiers, not email addresses. Class membership comes from approved invitations or authorized LMS integration. Do not depend on school administrator OAuth policies or collect school credentials.

Visibility scopes are private, class and Hunter-wide. Personal highlights default to private. Shared contributions require deliberate scope selection; no external public scope. Enforce scope and source rights at every API, object delivery, search, cache and background-job boundary. Private notes must not enter shared indexes or inference context. Revoked members lose access; short-lived delivery credentials and cache controls limit residual access. Public-facing display names within Hunter need not reveal email, class or other private attributes. Minimize personal data and provide reporting, blocking and moderation appropriate to a student community.

Annotation anchors follow QUILLDOC.md: document/revision/node identity, content hash, UTF-8 byte offsets over canonical node text, exact text and surrounding context. Resolve unchanged nodes directly; use explicit revision mappings and unique contextual matches for changes. Ambiguous anchors remain unresolved for user correction. Never silently attach a note to unrelated text.

## 14. Reputation and review

Use Stack Overflow-style reputation, global and subject-specific. Award reputation for useful upvotes, accepted corrections, confirmed reports and approved contributions. Maintain an auditable event ledger and idempotent award keys; derived totals are not the authority. Prevent self-voting, duplicate votes and obvious reciprocal abuse. Reversals of accepted actions produce compensating events. Weights and thresholds are configurable, not yet selected.

Contributors submit content and reports. Subject-scoped reviewers approve corrections and verify solutions. Moderators handle disputes and abuse; administrators manage membership, roles and ingestion. Reputation identifies candidates for reviewer appointment but does not automatically grant privileges. Review actions require current scope authorization, attribution and revision preconditions. Proposed conflict-of-interest rule: reviewers cannot grant independent verification to their own submissions. Provide appeal and revocation workflows, with restricted audit access. Do not expose student identities or private moderation records through reputation displays.

## 15. Persistence and operational contracts

Proposed Firestore collections: sources, documents, ingestion_runs, region_jobs, corrections, review_tasks, reports, solutions, solution_revisions, verification_records, annotations, memberships, roles, votes, reputation_events, inference_reservations and publication_generations. Large artifacts reside in GCS. Collection names and composite indexes are implementation proposals, not a frozen API. Use transactions for pointer swaps, vote uniqueness, budget reservations and role-sensitive state transitions. Enforce referential integrity in Zig. Avoid unbounded arrays and hot global counters; use bounded pagination and measured contention strategies.

Track queue age, stage latency, extraction failure categories, correction time, model usage and cost, verification outcomes, publication failures, stale search hits and authorization denials. Logs must not contain credentials, private notes or full textbook prompts by default. Retain immutable artifacts according to rights, audit and recovery needs; support withdrawal and controlled deletion. Reconcile orphaned objects and jobs only after checking active and retained revision references.

## 16. Acceptance tests and open gates

Before production, test PDF page labels, scanned pages, cross-page problems, multi-column layouts, EPUB spine and footnotes, malformed archives/XML/PDF, prompt injection in source content, region overlap, duplicate task delivery, stale leases, budget exhaustion, unknown inference outcomes, correction precedence, publication interruption, rollback and search revision consistency. Test original-page display on desktop and mobile, unauthorized source access, membership revocation, private annotation isolation, concurrent votes and reviewer permissions. Test SymEngine with domain-sensitive identities, extraneous roots, unsupported expressions and resource exhaustion. Use authorized or synthetic fixtures.

Release gates: pin and build native dependencies; audit licenses; validate model availability and prices; measure extraction and solution quality; set inference budgets, resource limits, completeness thresholds and retention periods; test backup/recovery and access isolation. No implementation, benchmark or interoperability result is claimed by this specification.

This document settles the pipeline architecture. Editorial implementation choices introduced here include lease fencing, dispatch reconciliation, budget reservations, generation-consistent publication, reputation event accounting and independent-review conflict rules. They require engineering review. Exact prompts, wire schemas, Firestore indexes, model IDs, reputation weights and operational limits remain implementation work. Update the older TECHSPEC.md decision register and product scope to reflect these decisions before freezing the repository baseline.
