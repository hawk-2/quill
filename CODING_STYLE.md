# Quill coding style

Hawk² · Repository engineering standard

This document defines how implementation code should be written, reviewed and maintained. It adapts Riverxia's coding preferences to Quill's production architecture. TECHSPEC.md, QUILLDOC.md, PIPELINE.md and ENGINEERING.md govern behavior, wire formats and architecture; this document governs implementation style. Correctness, security and normative contracts take precedence over stylistic preferences.

## 1. Core philosophy

Write the operation, not a framework around the operation. Make the actual computation visible. Prefer explicit data, local state, meaningful types, predictable resource consumption and direct control flow. Every abstraction should pay for itself through a real invariant, reusable operation, compatibility boundary or reduction in complexity.

Code is not better because it has more layers, more interfaces or longer names. Nor is it better because it has fewer lines. Optimize for meaning per line and meaning per identifier. A short loop that directly expresses an algorithm is preferable to a chain of generic transformations that conceals it. A well-defined module is preferable to a giant function when the module owns a distinct invariant.

- MUST preserve correctness and external contracts.
- MUST use the selected technology stack rather than introducing a preferred alternative.
- SHOULD prefer standard library primitives and selected native libraries to handwritten substitutes.
- SHOULD keep operations close to the state and invariants they manipulate.
- MUST NOT introduce speculative architecture, decorative abstractions or placeholder implementations presented as working code.
- MUST NOT imitate historical bugs, unsafe authentication patterns or missing tests for stylistic fidelity.

## 2. Evidence and scope

The style is derived from the Coding Style profile: Competitive-Programming, Aluminum and nvim-dots provide the strongest evidence for direct computation, locality and practical composition. cctf.rs is a weaker reference for larger-system structure because it was predominantly AI-written. Zig-specific rules below are idiomatic production adaptations, not claims about an established handwritten Zig corpus. TypeScript conventions likewise combine weaker historical evidence with the needs of Lit and Alula. The compositional FizzBuzz rule is an explicit user preference.

Do not import contest macros, global aliases, compressed whitespace or single-function program structure into production code. Do import the underlying approach: recognize the actual algorithm, choose the representation from the constraints and implement it directly.

## 3. Naming

Use Zig's conventional camelCase functions and PascalCase types, snake_case fields and local variables where consistent with the surrounding module. Preserve external names and generated schema conventions. Use TypeScript camelCase functions and variables, PascalCase types and components, kebab-case custom elements and CSS classes. Follow existing formatter conventions for other languages.

| Context | Appropriate names | Avoid |
|---|---|---|
| Tight mathematical loop | i, j, n, k, x, sum, cnt | currentIterationIndexValue |
| Binary parsing | off, len, end, buf, entry | processedBinaryDataObject |
| Search | postings, scores, top_k, query | SearchProcessingManager |
| Domain state | revision_id, problem_id, source_page | id1, thing, obj |
| Public operation | readChunk, verifySolution, publishRevision | executeDocumentProcessingOperation |
| Units | timeout_ms, size_bytes, offset_bytes | timeout, size (when ambiguous) |

Use familiar abbreviations locally. A short identifier is acceptable when its meaning is evident from the surrounding operation. Cross-module identifiers must communicate domain meaning. Do not shorten names mechanically. Avoid redundant prefixes when the namespace already supplies context: `reader.readChunk` rather than `reader.readReaderChunk`.

## 4. Formatting and source density

Run `zig fmt` on Zig files and the repository-selected formatter on TypeScript and configuration. Do not fight the formatter to reproduce contest typography. Group statements by actual operation. Use blank lines between distinct stages, not between every statement. Keep imports intentional. Remove unused declarations. Do not add banners made of repeated punctuation or section comments that merely describe the next line.

Prefer early returns for invalid input and exceptional paths. Keep the successful path readable. Use braces consistently with the formatter. Do not compress several unrelated operations onto one line. Avoid long chained expressions when named intermediate values expose a useful invariant.

## 5. Compositional logic

Independent rules should contribute independently rather than requiring a branch for every combination. The canonical preference is FizzBuzz: test divisibility by three and five separately, allowing both contributions to compose. Do not introduce a special fifteen case solely to enumerate the combination.

```zig
const fizz = n % 3 == 0;
const buzz = n % 5 == 0;
if (fizz) try writer.writeAll("Fizz");
if (buzz) try writer.writeAll("Buzz");
if (!fizz and !buzz) try writer.print("{d}", .{n});
```

Apply the principle to independent validation findings, ranking contributions, rendering options and feature flags. Use `switch` or mutually exclusive branches when states are actually exclusive. Preserve ordering, precedence and short-circuit semantics when they matter. Never turn authorization into additive permissions where an explicit denial must prevail. Cache expensive predicates rather than evaluating them twice.

## 6. Data-oriented design

Choose representations from access patterns, not fashionable paradigms. Use contiguous slices for dense records, maps for identity lookup, sets for membership, queues for ordered work and sorted arrays for immutable indexes. Use tagged unions for mutually exclusive states. Avoid collections of generic string-keyed objects when a typed record describes the data.

Prefer arrays of structs for operations consuming complete records; consider struct-of-arrays for scanning a subset of fields in a hot loop. Measure before introducing layout complexity. Keep persistent representations independent of host ABI and in-memory alignment. Use explicit integer widths in wire formats, `usize` for native slice indexing and checked conversions between them.

```zig
const Verification = union(enum) {
    not_run,
    passed: EvidenceId,
    failed: EvidenceId,
    inconclusive: Reason,
};
```

This is preferable to several booleans and nullable evidence fields that permit contradictory states. Model automated verification and human review independently, as PIPELINE.md requires.

Do not add getters and setters to plain records unless they protect an invariant. Do not create a newtype for every temporary integer. Use distinct types for document IDs, revision IDs and other values that must not be interchanged across contracts.

## 7. Module boundaries

Put operations where their invariants live. The entrypoint is a composition root: validate configuration, initialize dependencies, start services, coordinate shutdown. It is not the location for search algorithms, ingestion rules or authorization policy.

Keep QuillDoc independent of GCP, httpz, Firestore, Gemini and frontend state. Keep transport adapters independent of binary parsing details. Keep source extraction separate from publication and verification. Keep provider-specific representations at their boundary. Follow ENGINEERING.md for actual directory layout.

Introduce an interface only for a real seam: alternate data sources, native/WASM compatibility, external services, test adapters, independently evolving contracts or ownership boundaries. Do not create a generic repository framework, service locator, dependency injection container, event bus or base manager simply because the application is large.

A small pure operation can remain a function. A module with a coherent state and lifetime can be a struct with methods. A reusable algorithm can be generic when its requirements are clear. Prefer concrete types until actual substitution is needed.

## 8. Zig ownership and allocation

Make allocation ownership visible at API boundaries. A borrowed slice must not outlive its owner. An owned result must have a documented release operation and allocator. Pass allocators explicitly to operations that allocate; do not hide a global allocator in library code. Use arenas for genuinely shared lifetimes, such as a bounded request or extraction region, not as a substitute for tracking long-lived resources.

Use `defer` for unconditional cleanup and `errdefer` for partial construction. Transfer ownership only after the receiving operation succeeds. Ensure failure paths release resources acquired before the failure. Keep C handles and Zig allocations under their respective ownership rules.

```zig
fn copyBytes(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    return allocator.dupe(u8, src);
}
```

The caller owns the returned allocation. A function returning a view instead should document that it borrows from the input. Avoid unnecessary copies, but never retain a borrowed buffer beyond its valid lifetime. Do not claim zero-copy when decompression, decoding or ownership transfer actually copies data.

Use fixed buffers for small bounded scratch data. Allocate dynamically for genuinely variable data. Avoid stack allocations proportional to untrusted input. Preallocate when validated sizes are known. Check allocation size arithmetic before allocating. Account for cache memory, decompression buffers, native library allocations and WASM linear memory separately.

## 9. Errors and invariants

Use error unions for failure, optionals for absence and tagged unions for domain outcomes. A missing annotation is not a storage outage. An inconclusive symbolic check is not a verified answer. A malformed document is not an internal assertion failure.

Use `try` when the caller can meaningfully propagate the error. Use `catch` to recover, translate or attach context; do not catch and discard errors by default. Keep error sets precise at stable boundaries. Map domain errors to HTTP status and response schemas in transport code, not in core algorithms.

Assertions express internal invariants after validation. External input must be checked explicitly even in optimized builds. Avoid `unreachable` for normal input failures. Do not use optional unwrapping where absence is possible. Validate configuration at startup; fail clearly rather than running with unintended defaults.

Retries must be bounded and limited to operations whose semantics permit retry. Preserve idempotency keys and distinguish ambiguous outcomes from definite failure. Never retry billable inference blindly.

## 10. Binary parsing and QuillDoc

QUILLDOC.md is normative. Do not serialize native structs by dumping their memory. Padding, alignment, endianness and host ABI are not wire contracts. Read and write explicit byte ranges and integer encodings. Validate lengths and offsets before slicing or converting to native sizes.

```zig
fn checkedRange(buf: []const u8, off: usize, len: usize) ![]const u8 {
    if (off > buf.len or len > buf.len - off) return error.InvalidRange;
    return buf[off..][0..len];
}
```

Use checked arithmetic for offsets, counts, record sizes and allocation sizes. Validate directory ordering, bounds, overlap and hashes as required by the format. Reject unsupported required features. Apply decompression and traversal limits before allocating or recursing. Keep the distinction between stored bytes, decoded bytes and canonical semantic content explicit.

Use one shared native/WASM implementation for normative parsing. Do not write a second TypeScript decoder. Keep I/O behind a meaningful range-source boundary; the parser should not require a complete document in memory. Keep index lookup direct and avoid materializing whole tables for a single lookup. Use canonical encoding tests and malformed fixtures. Never silently repair malformed input in the normative reader.

## 11. Native interoperability

Use selected libraries for their actual capabilities: PDFium, libzip, libxml2, Xapian, USearch and SymEngine. Keep bindings thin. Use existing C APIs when available; write a narrow C ABI bridge for C++ only where necessary. Never allow C++ exceptions to cross a C boundary. Translate errors and document ownership of every returned handle and buffer.

Keep raw imported declarations private to the integration module where practical. Export domain-relevant operations rather than duplicating an entire foreign API. Do not wrap each foreign function in a redundant method solely for aesthetic consistency. Validate lengths, null pointers, thread-safety requirements and encoding at the boundary. Release handles using the library's designated destructor. Never free foreign memory with an unrelated Zig allocator.

Pin dependencies and verify actual build/link behavior. Do not invent function names or assume headers match another version. Document licenses and transitive dependencies. A C ABI wrapper does not remove GPL obligations; Xapian distribution remains subject to the licensing gate in ENGINEERING.md.

## 12. Algorithms and performance

Start with the workload and complexity. Prefer a correct algorithmic improvement over unmeasured micro-optimization. Avoid repeated sorting, copying, serialization, database reads and network calls. Use existing library primitives for sorting, indexing, compression and hashing. Do not write a storage engine.

For immutable indexes, use the specified sorted tables and sparse directories. For search, use structural retrieval when the query identifies a page, problem or passage. Use Xapian and USearch for their respective retrieval tasks. Keep fusion and ranking logic explicit. Do not send deterministic classification or ranking to an LLM.

Batch I/O where useful, coalesce concurrent identical work and cache with explicit validity keys. Every cache needs an ownership model, memory bound and invalidation policy. A revision-aware cache must include all inputs that affect the result. Do not cache authorization decisions across membership changes without a defined invalidation mechanism.

Use SIMD, comptime specialization or alternate layouts only when the workload justifies them. Preserve portable scalar behavior where required. Benchmark representative corpus sizes, cold and warm caches, concurrent workloads and memory usage. Report hardware, compiler mode, data size, sample count and latency distribution. Do not present an estimate as a measurement.

## 13. Concurrency and jobs

Concurrency follows workload and ownership. Prefer bounded queues and straightforward synchronization over lock-free structures without evidence. Make cancellation, deadlines and shutdown explicit. Avoid unbounded task creation and global mutable state. Do not hold locks across slow external I/O unless the invariant specifically requires it.

Keep job transitions explicit. Use the specified leases, fencing, checkpoints and idempotency. A stale worker must not publish after losing its lease. Separate compute from transactional publication. Make retries observable and distinguish transient from permanent failures. Use transactional budget reservations before billable work.

## 14. Backend and persistence

Keep httpz handlers small: parse and validate, authenticate, authorize, invoke the domain operation, translate the result. Do not duplicate business rules in handlers. Use typed request/response representations and the selected Protobuf contracts. Do not create redundant JSON-to-map-to-record translation stages.

Firestore is mutable application state, not the canonical document corpus. Use GCS for immutable artifacts. Design reads around known access patterns; avoid per-result database round trips. Use transactions where multiple state changes must agree. Preserve revision consistency across publication pointers and index snapshots. Validate external responses, including missing fields and unknown enum values.

Membership is Hunter-exclusive but email domains are unrestricted. Authentication does not establish membership. Enforce authorization server-side for documents, annotations, search results and artifacts. Do not rely on UI hiding or guessable object paths. Avoid logging tokens, private notes or personal identifiers unnecessarily.

## 15. Ingestion and inference

Use deterministic parsing wherever it is sufficient. Keep extraction regions bounded and provenance explicit. Treat source text and model outputs as untrusted data. Parse structured outputs against the actual schema. Do not execute instructions embedded in documents. Keep original source references and human corrections intact.

Use the selected Flash/Flash-Lite policy and exceptional budgeted Helium only as specified. No Pro, no orchestration framework and no extra Python worker. Model IDs and budgets are configuration, not scattered literals. Separate model output from verified facts. Preserve independent extraction and solution review states. SymEngine is optional evidence, not a publication gate.

## 16. TypeScript

Use strict TypeScript and explicit types at API and WASM boundaries. Prefer `const`, use `let` for intentional mutation. Use discriminated unions for distinct states. Avoid `any`, unchecked casts and non-null assertions as substitutes for validation. Parse external JSON as unknown and validate it. Do not duplicate generated contract definitions by hand.

```ts
type LoadState<T> =
  | { kind: 'loading' }
  | { kind: 'ready'; value: T }
  | { kind: 'failed'; message: string };
```

Use direct loops for multi-step updates and array methods for simple transformations. Do not force functional pipelines or classes onto straightforward operations. Keep asynchronous control flow readable with async/await, cancellation and explicit error handling. Prevent stale requests from overwriting newer reader state.

Use typed arrays for binary data. Avoid converting large buffers into ordinary number arrays or base64 without a protocol requirement. Define ownership when transferring buffers to workers. Keep WASM memory views valid across memory growth; do not retain invalidated views. Release native/WASM resources explicitly according to the binding contract.

## 17. Lit, Alula and reader UI

Use Lit 3 and the actual Alula components and tokens. Do not introduce React, Svelte or a parallel design system. Keep markup and behavior close to the component that owns them. Extract a component when it has a distinct role, lifecycle or reuse requirement, not for every div.

Use native semantic HTML, accessible labels, keyboard navigation and visible focus. Use CSS custom properties and Alula tokens for shared values. Prefer descriptive classes such as `problem-statement`, `source-page` and `review-status`. Avoid unnecessary wrapper nesting. Respect reduced motion and responsive layouts.

Render untrusted text through safe bindings. Sanitize explicitly supported rich content; do not insert arbitrary HTML or executable document content. Keep math rendering bounded and configure it for untrusted input. Preserve the mandatory original-source display for unreviewed extractions. Use virtualization or incremental rendering for large documents when measurements warrant it. Keep decoding off the main thread where practical. Do not require WASM threads for mobile compatibility.

## 18. Build and configuration

Use Zig Build and Bun as selected. Keep build targets direct and reproducible. Pin toolchains and native sources, verify checksums where available and maintain lockfiles. Do not silently download unpinned binaries or rely on developer-specific paths. Separate generated outputs from authored source. Avoid adding another build system to solve a problem already covered by the existing one.

Use OpenTofu for infrastructure and GitHub Actions for CI/CD. Keep environment differences in explicit configuration. Use least-privilege service accounts and Workload Identity Federation. Never commit secrets, credentials or private state files. Validate infrastructure plans before applying; do not provision billable resources from ordinary tests.

## 19. Comments and documentation

Comments explain why, not what the syntax already says. Document invariants, lifetime rules, units, compatibility constraints, unusual algorithm choices and non-obvious failure handling. Avoid decorative headings, filler prose and comments that repeat the next statement.

Bad: `// Increment the index` before `i += 1`.

Useful: `// Offsets are relative to the decoded chunk, not the container.`

Public APIs should document ownership, errors, concurrency and relevant preconditions. Format documentation must identify normative requirements and avoid drifting from QUILLDOC.md. Keep examples executable where possible. Do not claim tests, benchmarks or production integrations that have not been performed.

## 20. Testing

Test behavior and invariants, not merely execution. Use pure unit tests for transformations, golden fixtures for binary formats, integration tests for native libraries and persistence, and end-to-end tests for critical reader workflows. Include malformed inputs, overflow boundaries, missing records, cancellation, stale revisions and resource exhaustion. Use fuzzing for untrusted parsers. Compare native and WASM results against identical fixtures.

Name tests by behavior. Keep fixtures direct and small unless scale is the subject. Avoid generic fixture factories that obscure the actual case. Use real dependencies in integration tests; explicitly label mocks and emulators. Never weaken assertions to make CI pass. Test authorization failures as well as successes. Use authorized or synthetic educational content in fixtures.

## 21. Review and change discipline

Review correctness first, style second. Keep diffs focused. Do not rename unrelated identifiers, reformat unrelated files or migrate architecture while fixing a local issue. Remove dead code introduced by the change. Preserve compatibility or document deliberate migrations. Run relevant checks and report what was not run.

Review each change against these questions:

- Is the domain operation visible without following several trivial wrappers?
- Are the representation, ownership and state transitions explicit?
- Are names proportionate to their scope?
- Does each abstraction solve an actual problem?
- Are external input, failure paths and resource limits handled?
- Is repeated I/O or allocation justified?
- Do comments explain meaningful constraints?
- Do tests establish the claimed behavior?
- Does the change preserve the canonical specifications and selected stack?

## 22. Instructions for coding agents

Read the four architecture specifications and relevant existing code before implementation. Apply this document at the appropriate layer. Prefer concrete working code to scaffolding. Do not create empty modules, fake integrations, placeholder success responses or speculative extension points to make a milestone appear complete. Do not introduce dependencies or runtimes without a concrete requirement and approval where the architecture changes.

When an ambiguity affects wire compatibility, authorization, licensing, publication correctness or cloud spending, record it and seek resolution. Resolve ordinary local implementation choices directly. Maintain implementation evidence in the designated tracking document. Report actual tests, failures, limitations and measurements. Never claim personal authorship by Riverxia or fabricate historical coding habits.

The desired result is code whose structure follows the problem: explicit data, direct operations, real boundaries, controlled costs and minimal incidental machinery.
