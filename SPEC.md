# Quill

**Project:** Hawk² / Quill  
**Status:** Initial design specification  
**Scope:** Product requirements and logical architecture

## 1. Overview

Quill is a digital educational resource platform developed by Hawk² (Hunter Architects of Webcrafting and Knowledge). It is designed around two common forms of schoolwork: assigned problems in mathematics and science, and assigned reading in English and history.

Quill provides structured access to educational documents, full-text search, collaborative passage annotations, and worked solutions. Rather than requiring students to navigate entire textbooks to locate individual assignments, Quill makes problems and passages directly addressable and retrievable.

Quill is entirely digital. Physical textbook sales, exchanges, lending, and marketplace functionality are outside its scope.

## 2. Design objectives

- Reduce the time required to locate assigned educational material.
- Provide accurate, readable mathematical and scientific exercises independently of the original page layout.
- Provide reflowable literary reading without requiring every classroom edition to have a separate digital counterpart.
- Enable students to share explanations, annotations, and worked solutions.
- Accumulate reusable, human-correctable educational content rather than repeatedly generating answers.
- Preserve access to downloadable resources and an openly specified document representation.
- Optimize the content retrieval path for a predominantly read-heavy workload.

## 3. Content and reading modes

### 3.1 Mathematics and science

Textbooks are indexed by edition, printed page label, chapter, section, exercise set, and problem identifier. Quill supports both opening the complete document and retrieving individual exercises or ranges of exercises.

For example, within a selected textbook edition, `page 941 problems 31-35` retrieves the five corresponding exercises, including their shared instructions, mathematical expressions, subparts, and required figures or tables.

Printed page labels must be distinguished from physical PDF page indices. Exercise numbers may repeat between sections or exercise sets; ambiguous queries must be resolved using additional context rather than silently selecting a match.

Mathematical content is rendered from LaTeX. The original source location remains available for comparison.

### 3.2 English and history

Quill provides reflowable reading, full-text search, structural navigation, and passage-level collaboration.

English classes may use different physical editions of the same work. Quill therefore provides a generic EPUB representation of the work where an appropriate authorized edition is available. Chapters, acts, scenes, and passage references are preferred over edition-dependent page numbers.

Translations, abridgments, and materially different textual versions must remain distinguishable. A generic edition is not guaranteed to match a classroom edition word for word. Cross-edition page alignment is a potential extension, not a launch requirement.

History resources support the same reading and annotation facilities while retaining edition-specific references where necessary.

### 3.3 Downloads and openness

Students can download available original resources, including PDF and EPUB files, where redistribution is authorized. QuillDoc is intended to be openly specified and independently implementable. Quill must not require its hosted reader to access material that can legitimately be distributed in a portable format.

Generated PDF, EPUB, HTML, and LaTeX exports are potential extensions. Original files should be preserved rather than replaced by converted representations. Content licensing and software licensing are independent; public accessibility alone does not establish redistribution or extraction rights.

## 4. QuillDoc

QuillDoc is the unified semantic representation used by Quill for rendering, indexing, extraction, and content addressing. Its logical schema is independent of the physical serialization and database engine.

### 4.1 Logical model

```text
Work
  Edition / TextualVersion
    Document
      Metadata
      Provenance
      SourceMappings
      ContentNodes
      Assets
```

A work represents an intellectual work; an edition or textual version identifies a particular published or canonical text; a document is an ingested representation of that version.

The proposed node vocabulary includes chapters, sections, headings, paragraphs, quotations, lists, poetry lines, equations, figures, tables, footnotes, exercise sets, problems, and subproblems. Page boundaries and source locations are represented without making physical pagination the primary structure of the document.

Nodes support ordered children and inline content as appropriate. Mathematical expressions retain LaTeX source. Assets are referenced independently of the document tree. Shared exercise instructions must be represented explicitly and included when individual problems are retrieved.

### 4.2 Identity and source mappings

Documents, nodes, problems, and assets require stable identifiers. A content reference must distinguish the document and relevant revision. Ordinary corrections should preserve identity; structural changes such as splitting or merging nodes require explicit mapping or invalidation of affected references.

Source mappings associate extracted content with the original document, printed page label, physical page index, and relevant source region or text span when available.

### 4.3 Physical representation

The format must support efficient partial retrieval, versioning, portability, and independent validation. A chunked, indexed container with a typed schema and database-native projections is a candidate design, not an adopted serialization format.

The final specification must define encoding, schema evolution, identifier semantics, integrity checks, asset packaging, and compatibility behavior. Collaborative content is maintained separately from canonical document content.

## 5. Ingestion and extraction

### 5.1 Pipeline

```mermaid
flowchart TD
  A[Authorized source document] --> B[Parse text, layout and page labels]
  B --> C[Identify structural regions and exercises]
  C --> D[Backend AI extraction]
  D --> E[Schema and rendering validation]
  E --> F[Candidate QuillDoc revision]
  F --> G[Human verification and correction]
  G --> H[Canonical content publication]
  H --> I[Content store and search indexes]
```

AI-assisted extraction runs automatically on the backend during ingestion. It converts source regions into structured QuillDoc content, including LaTeX, prose, exercise boundaries, shared instructions, subproblems, and asset associations. Extraction must transcribe the source rather than solve, simplify, or rewrite its exercises.

Use native document text and layout information where available; OCR and visual model input can supplement insufficient source representations. Process bounded regions rather than submitting entire textbooks as single jobs. Preserve context across page and exercise-set boundaries.

### 5.2 Validation and human authority

Automated validation checks schema conformance, LaTeX parsing and rendering, numbering consistency, source coverage, and required asset references. These checks do not prove source fidelity.

Human verifiers must be able to compare source regions with rendered output, edit LaTeX and prose, correct boundaries and numbering, associate assets, and approve or reject candidate revisions.

Preserve original automated outputs and human corrections. Human-approved content takes precedence over subsequent automated extraction. Re-extraction produces a new candidate and must not silently overwrite an approved revision.

Track processing state, review state, and revision provenance separately. An extraction may be syntactically valid but not human-verified. Whether unreviewed content is publicly accessible remains an open publication-policy decision.

### 5.3 Execution model

Jobs should be asynchronous, resumable, incremental, and independently retryable. Record source hashes, extraction configuration, model identity, schema version, and output revision. Reprocessing unchanged content should avoid unnecessary inference. Publishing corrections updates affected content projections and indexes without requiring complete corpus reconstruction.

## 6. Retrieval and search

Quill supports full-text indexing of the document corpus in addition to structured retrieval.

| Retrieval path | Indexed information |
| --- | --- |
| Bibliographic | Title, author, ISBN, edition |
| Full-text | Document text and searchable exercise content |
| Structural | Chapter, section, act, scene, passage |
| Exercise | Edition, page label, exercise set, problem identifier |
| Collaboration | Passage-linked notes and problem-linked solutions, subject to visibility |

A problem-range query is resolved deterministically against structured identifiers, not by an LLM guessing which exercises match. Search results should retain their source context and link directly to the relevant document node.

Exact identifier matches should take precedence over approximate matches. Mathematical expression normalization and semantic formula search are potential extensions. Full-text search must respect content access restrictions, including snippets and cached results.

Index publication must be consistent with document revisions. Failed or delayed indexing must not cause stale content to be represented as the current verified revision.

## 7. Collaborative knowledge layer

### 7.1 Reading collaboration

English and history reading support shared highlights, annotations, passage notes, and explanations. Contributions are attached to canonical text rather than rendered screen coordinates.

The proposed anchoring model combines stable node identifiers, text ranges, exact selected text, and surrounding context. Anchors must survive ordinary reflow and typography changes. Document revisions require anchor migration or explicit unresolved-anchor states; ambiguous matches must not be silently reassigned.

Collaborative content has independent authorship, visibility, revision history, and moderation state. Literary interpretations may coexist; review assesses evidence and reasoning rather than enforcing a single interpretation.

### 7.2 Worked solutions

Problems support worked solutions that explain the method and intermediate steps, enabling students to check their work. Solutions are immediately available rather than gated by assignment deadlines, which vary across classes. The interface should distinguish problem statements, hints, worked reasoning, and final answers, with solutions collapsed by default as a proposed UX convention.

Multiple valid methods may coexist. A solution refers to a specific problem and relevant problem revision. Material changes to a problem require reevaluation of its associated solutions.

```text
Solution
  ProblemReference
  ProblemRevision
  Method
  Steps
    Explanation
    MathematicalContent
    Justification
  FinalAnswer
  Assumptions
  AuthorshipAndGenerationProvenance
  VerificationRecords
  RevisionHistory
```

This is a logical model, not a finalized schema. Human-authored and AI-generated solutions use compatible structured representations.

### 7.3 Verification

Verification authority consists of trusted student reviewers and automated checks, with optional teacher involvement. Automated checks may include symbolic equivalence, numerical consistency, domain constraints, and dimensional analysis where applicable.

Verification records identify the exact revision, check performed, outcome, and reviewer or automated verifier. Automated checks must not be represented as human review or as proof of every reasoning step. Popularity is not correctness.

Human reviewers can correct or reject solutions. Editing a solution invalidates verification records that no longer apply. Extraction fidelity and solution correctness are independent verification concerns.

### 7.4 On-demand AI solutions

Quill may provide AI solution generation on request. Existing suitable solutions should be retrieved first. If generation is requested, the backend supplies the exact structured problem, shared instructions, relevant figures, and authorized contextual material.

Generated solutions are candidates, explicitly identified by provenance and actual verification status. They can undergo automated checks and subsequent human review. Approved human corrections take precedence over generated replacements.

Reuse compatible generated solutions across requests and coalesce concurrent requests for the same problem revision and requested method. Generation should be asynchronous, bounded by configured inference budgets, and independently retryable. Model selection and publication policy for unreviewed candidates remain open.

## 8. Storage architecture

Quill requires a read-optimized content database. The canonical corpus is predominantly read-heavy, with ingestion and correction occurring less frequently than retrieval. Collaborative content introduces a separate transactional workload.

```mermaid
flowchart TD
  U[Quill client] --> A[Application services]
  A --> C[Read-optimized content store]
  A --> S[Search indexes]
  A --> T[Transactional collaboration store]
  A --> O[Document and asset storage]
  I[Ingestion and extraction workers] --> C
  C --> S
  G[Solution generation workers] --> T
  T --> S
```

These are logical responsibilities, not necessarily separate databases, processes, or repositories.

| Dataset | Dominant access pattern |
| --- | --- |
| Catalog and edition metadata | Indexed point and range reads |
| Problems and passages | Point, range, and sequential reads |
| Original documents and assets | Immutable blob retrieval |
| Search indexes | Full-text and structured queries |
| Annotations and solutions | Concurrent reads and transactional writes |
| Verification and revisions | Append and indexed retrieval |
| Ingestion jobs | Checkpointed state transitions |

Content retrieval should avoid decoding or transferring entire documents for individual problems or passages. Evaluate locality, cache behavior, read amplification, compression, concurrency, and incremental index maintenance against representative workloads. Collaboration writes must preserve revision consistency and authorization.

No database engine has been selected. Calamus and established read-optimized engines may be evaluated against hosted workload requirements; Tantivy is a candidate full-text indexing library. Neither is an adopted dependency.

## 9. Interfaces and user experience

The primary user flows are:

1. Select a textbook edition, enter a page and problem range, and retrieve readable exercises with source references.
2. Open a literary or historical work, navigate or search its text, select a passage, and read or contribute annotations.
3. Open a problem, inspect existing worked solutions and their verification status, or request generation where enabled.
4. Open or download the complete authorized resource.
5. Review an extracted region, correct its structured representation, and publish an approved revision.

The reader must support responsive layouts, accessible mathematical content, keyboard navigation, and reflowable text where the format permits. The reviewer interface must expose source and extracted representations together. Alula is a candidate shared design system; adoption has not yet been decided.

## 10. Access, privacy, and content governance

Use authorized source materials and preserve licensing and provenance metadata. Do not bypass access restrictions or redistribute material without appropriate rights. Model processing and exports must also respect applicable permissions.

Shared contributions require server-enforced authorization, reporting, moderation, and revision history. Student information should be minimized; public contributions must not expose private school records or contact details. Authentication, collaboration visibility, reviewer appointment, and moderation policies remain to be designed.

Treat documents, annotations, external metadata, and model outputs as untrusted input. Validate structured content, restrict document processing resources, sanitize rendered content, and keep model instructions separate from source material. Do not grant model outputs authority to publish verified content or modify access permissions.

## 11. Verification and evaluation

Before production use, evaluate:

- Extraction fidelity against manually checked source regions, including signs, exponents, subparts, shared instructions, and figures.
- Problem retrieval accuracy across repeated numbering, edition differences, and printed/PDF page offsets.
- Full-text search relevance and index freshness.
- Annotation anchoring under reflow and document revision.
- Solution verification accuracy, including cases where automated checks cannot establish correctness.
- Human override preservation after re-extraction or regeneration.
- Authorization and visibility boundaries across retrieval, search, downloads, and collaboration.
- Read latency, throughput, memory usage, storage amplification, concurrent collaboration writes, and inference cost.

Quantitative targets and benchmark workloads must be established before claiming performance or extraction accuracy. No benchmark or implementation results are asserted by this specification.

## 12. Proposed implementation sequence

1. Define QuillDoc logical schema, identity, source mappings, and revision semantics.
2. Establish an authorized representative corpus and implement ingestion and basic document rendering.
3. Implement automated problem extraction and human correction workflows.
4. Implement structured retrieval, full-text indexing, and downloadable source access.
5. Implement collaborative reading and stable passage anchors.
6. Implement worked solutions, reviewer authority, and verification records.
7. Evaluate and optionally introduce on-demand AI solution generation.
8. Benchmark, harden, and refine the integrated platform.

This sequence is proposed, not a committed release plan.

## 13. Open design decisions

- QuillDoc physical encoding, container layout, and formal schema.
- Programming languages, frontend and backend frameworks, and build tooling.
- Database engine, search implementation, asset storage, and deployment topology.
- Extraction and solution models, inference budgets, and verification tooling.
- Publication rules for unreviewed extractions and generated solutions.
- Authentication, collaboration visibility, reviewer selection, and moderation.
- Corpus acquisition, redistribution permissions, and source-specific access policy.
- Exact export formats, offline support, and cross-edition alignment.
- Integration with Talon, LMSpec, Alula, or other Hawk² projects.
- Performance targets, MVP boundaries, release milestones, and software license.

These decisions require maintainer approval. This document establishes the product direction and logical architecture; it does not authorize an implementation agent to independently select the remaining architecture or expand the product scope.
