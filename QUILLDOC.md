# QuillDoc 1.0 — Format Specification

**Hawk² · Draft normative specification · 2026-12-28**

## 1. Scope and conformance

QuillDoc (`.quilldoc`) is an immutable, portable, randomly accessible semantic document container. It represents exact editions of textbooks and literary works, with independently addressable exercises, passages, printed pages and assets. It does not contain mutable annotations, solutions, user records, executable content, or external search indexes. No Quill service or cloud account is required to read a complete container.

MUST, MUST NOT, SHOULD and MAY have their RFC 2119/8174 meanings when capitalized. A conforming writer emits valid containers; a conforming reader implements all mandatory v1 types and rejects invalid or unsupported required structures. A lazy reader validates fetched structures before use; a full validator checks the entire container. This draft is not yet a released interoperability standard.

## 2. Primitive encoding

All fixed-width integers are unsigned little-endian. `u8`, `u16`, `u32`, `u64` occupy 1, 2, 4, 8 bytes respectively. UUIDs are 16 raw bytes in RFC 9562 network byte order, not little-endian integers. Hashes are 32 raw BLAKE3 output bytes. Byte ranges are half-open. All arithmetic on offsets and lengths MUST be checked for overflow before allocation or access. Reserved fields MUST be zero in v1.0. Strings are valid UTF-8; lookup labels MUST be NFC normalized. String ordering is unsigned lexicographic UTF-8 byte order. No implicit case folding or numeric interpretation occurs in the format.

## 3. File header

The header starts at byte zero and is exactly 128 bytes in v1.0.

| Offset | Bytes | Field |
|---:|---:|---|
| 0 | 8 | ASCII `QUILLDOC` |
| 8 | 2 | Major version (1) |
| 10 | 2 | Minor version (0) |
| 12 | 4 | Header length (128) |
| 16 | 8 | Required feature bits |
| 24 | 8 | Optional feature bits |
| 32 | 8 | Exact file length |
| 40 | 8 | Directory offset |
| 48 | 8 | Directory length |
| 56 | 16 | Document UUID |
| 72 | 16 | Revision UUID |
| 88 | 32 | BLAKE3 of exact directory bytes |
| 120 | 8 | Reserved |

Both feature masks are zero in v1.0; unknown required bits MUST cause rejection. Unknown optional bits MAY be ignored only when their data can be skipped. Unsupported major versions MUST be rejected. A later minor version is readable only if its required features and structures are supported. Header extensions in later minor versions are skipped using header length. No footer exists. Directory and chunks MUST start on 8-byte boundaries; alignment padding MUST be zero. The header, directory and stored chunks MUST NOT overlap. The directory ends at the declared file length. Unreferenced gaps other than alignment padding are prohibited in v1.0. Actual file length MUST match the header.

## 4. Chunk directory and codecs

The directory consists of 64-byte entries, sorted by strictly increasing nonzero chunk ID. Its length MUST be a nonzero multiple of 64. Chunk ID 1 MUST be the manifest. Directory hash MUST be verified before trusting entries.

| Offset | Bytes | Field |
|---:|---:|---|
| 0 | 4 | Chunk ID |
| 4 | 2 | Chunk type |
| 6 | 1 | Codec |
| 7 | 1 | Flags (bit 0 = optional; others zero) |
| 8 | 8 | Absolute stored offset |
| 16 | 8 | Stored length |
| 24 | 8 | Decoded length |
| 32 | 32 | BLAKE3 of stored bytes |

Chunk types: 1 manifest, 2 index root, 3 index page, 4 semantic records, 5 asset bytes, 6 revision map. Unknown types or codecs MUST be rejected unless the optional bit is set and no mandatory structure references the chunk. Codec 0 is raw (stored length equals decoded length); codec 1 is exactly one standard Zstandard frame (RFC 8878), without dictionaries, skippable frames, concatenation or trailing bytes. Frame output MUST equal decoded length. Verify stored hash before decompression. Manifest and indexes MUST use codec 0. Writers SHOULD use Zstandard level 6 for semantic chunks, targeting 256 KiB decoded size; maximum decoded semantic chunk is 1 MiB. Asset chunks are at most 4 MiB decoded; larger assets are split. Manifest and index roots are at most 16 MiB each; index pages at most 64 KiB; revision map chunks at most 1 MiB. Stored lengths MUST NOT exceed decoded limit + 64 KiB. Zero-length chunks are prohibited. Zstandard window size MUST NOT exceed 4 MiB. These limits apply before allocation.

## 5. CBOR profile and manifest

CBOR follows RFC 8949 core deterministic encoding: definite lengths, preferred shortest encodings, deterministic encoded-key ordering, no duplicate keys. Only unsigned integers, negative integers, byte strings, text, arrays, maps, booleans and null are permitted. Tags, floats and indefinite containers are prohibited. Schema maps use unsigned integer keys. Maximum nesting depth is 32. Unknown fields numbered 128 or greater are optional extensions and MUST be skipped; unknown fields below 128 MUST be rejected. Missing required fields or wrong types are invalid. UUID and hash values are CBOR byte strings of exactly 16 and 32 bytes. `text` means CBOR UTF-8 string; `uint` means unsigned integer.

Chunk 1 is a single CBOR map with no trailing bytes:

| Key | Type | Meaning |
|---:|---|---|
| 1 | UUID | Document ID (matches header) |
| 2 | UUID | Revision ID (matches header) |
| 3 | text | Title |
| 4 | array of text | Authors |
| 5 | text | Edition description |
| 6 | text | Language (BCP 47 or `und`) |
| 7 | UUID | Root semantic node |
| 8 | map uint→uint | Index kind to root chunk ID |
| 9 | array of source maps | Source registry |
| 10 | text | Rights statement |
| 11 | UUID or null | Previous revision |
| 12 | array of uint | Revision map chunk IDs |
| 13 | text | Publisher or empty string |
| 14 | text | ISBN or empty string |

All fields are required. Source maps have keys 1 source ID (nonzero u32), 2 media type (text), 3 original byte hash (32 bytes), 4 source label (text), 5 URI (text or null). Source IDs are unique. URIs are informational and MUST NOT be fetched automatically. Rights metadata does not grant rights independently of applicable permissions. Index kinds 1–8 below MUST be present, including empty indexes. Revision maps are empty for an initial revision.

## 6. Immutable paged indexes

Index kinds: 1 node, 2 page, 3 problem, 4 structure, 5 passage, 6 asset, 7 provenance, 8 reading order. All roots and pages are raw chunks. Each root starts with `u16 kind, u16 version=1, u32 page_count`, followed by page descriptors: `u32 page_chunk_id, u32 first_key_length, first_key bytes`. No padding or trailing bytes. Descriptors are ordered by strictly increasing first key; each key MUST equal the first key in its referenced page. Empty index has zero descriptors. Pages MUST be nonempty and uniquely owned by one root. Lookup selects the last fence key not greater than the target. Each page starts with `u16 kind, u16 version=1, u32 record_count`, followed by `record_count` 16-byte slots (`u32 key_offset, u32 key_length, u32 value_offset, u32 value_length`) and a packed byte arena. Offsets are relative to page start. Arena consists of each record's key then value in slot order, with no gaps or overlap. Keys are strictly increasing. Writers SHOULD target 16 KiB pages; maximum 64 KiB. A record MUST fit a page. Large one-to-many values use the continuation scheme below. Root and page kinds MUST match. Keys are compared bytewise except for numeric components explicitly defined below, which compare by decoded integer value; composite keys compare component by component.

### 6.1 Key and value primitives

`S` is `u32 length` followed by NFC UTF-8 bytes (maximum 4096 bytes). `U` is a UUID. `H` is a hash. `span` is `U node, u32 start, u32 end` over the canonical textual projection. A whole-node span uses start=0, end=0xffffffff. Other spans MUST satisfy start <= end and valid UTF-8 boundaries. `list<T>` is `u32 count` followed by count encodings of T. To bound large lists, list-valued indexes append a `u32 segment` to the logical key; segments start at zero and are consecutive, each contains a nonempty list, and concatenation in segment order gives the complete value. Missing segment zero means no result. Segment enumeration crosses pages as necessary. Single-value indexes have no segment. No duplicate keys or trailing bytes are allowed.

| Kind | Key components | Value |
|---|---|---|
| 1 Node | U | u32 chunk ID, u32 record offset, u32 record length |
| 2 Page | S namespace, S label, u32 segment | list<span> |
| 3 Problem | U scope node, S label, u32 segment | list<U> |
| 4 Structure | U parent, u32 child ordinal | U child |
| 5 Passage | S canonical path, u32 segment | list<span> |
| 6 Asset | H, u32 segment | list<u32 chunk ID> |
| 7 Provenance | U, u32 segment | list<source anchor> |
| 8 Reading order | u64 ordinal | U node |

Problem scope is a section, exercise set, page-boundary node or document root; repeated labels may return multiple nodes. Page-scoped lookup uses the page-boundary node identified by the page index. Page namespaces distinguish printed sequences (e.g. front matter and body). Passage paths are publisher-assigned NFC strings, unique within a revision as logical keys, with slash-separated nonempty components; literal slash and percent in components are percent-encoded as `%2F` and `%25`. Path comparison is exact. Source anchor binary encoding is `u32 source_id, u32 physical_page, u32 start, u32 end, u8 kind, 3 zero bytes`; kind 1 denotes original UTF-8 byte range (physical_page=0xffffffff), kind 2 denotes page reference (zero-based physical_page, start=end=0). More precise geometry is deferred. Reading order is zero-based preorder of the semantic tree, including root. Structure ordinals are zero-based and contiguous. Node index MUST cover every semantic record exactly once. Index references MUST resolve to the correct chunk types and nodes. Asset list concatenates decoded chunks in order; BLAKE3 of concatenation MUST equal asset key. Identical asset bytes share an asset ID.

## 7. Semantic records

Semantic chunks contain consecutive records without padding. Each record starts with a 24-byte envelope: `u32 total_length` (including envelope), `u16 node_type`, `u16 schema_version=1`, `16-byte node UUID`, followed by exactly one CBOR map. Total length MUST be at least 25 and fit entirely within its chunk. IDs are nonzero and unique. All nodes have common required fields: 1 children (array of UUIDs, ordered), 2 text (text, empty when absent). Optional common fields: 3 label (text), 4 language (text), 5 references (array of UUIDs), 6 asset references (array of hashes), 7 inline runs (array of run maps). The root is type 1. The child graph MUST be a rooted ordered tree: each nonroot has exactly one parent, no cycles, no disconnected nodes. Cross-references are not child edges and MAY form cycles; traversal MUST be bounded and MUST NOT recursively expand them automatically.

| Type | Name | Additional required fields |
|---:|---|---|
| 1 | Document | none |
| 2 | Part | none |
| 3 | Chapter | none |
| 4 | Section | none |
| 5 | Act | none |
| 6 | Scene | none |
| 7 | Heading | none |
| 8 | Paragraph | none |
| 9 | Quotation | none |
| 10 | Verse | none |
| 11 | Dialogue | 16 speaker (text) |
| 12 | Inline equation | 16 LaTeX (text) |
| 13 | Display equation | 16 LaTeX (text) |
| 14 | Theorem | none |
| 15 | Proof | none |
| 16 | Exercise set | none |
| 17 | Problem | 3 label, 16 shared instruction IDs (array UUID) |
| 18 | Subproblem | 3 label |
| 19 | Shared instructions | none |
| 20 | Figure | 16 asset hash, 17 media type, 18 alternative text |
| 21 | Diagram | same as figure |
| 22 | Image | same as figure |
| 23 | Table | 16 column count (uint) |
| 24 | Table row | none |
| 25 | Table cell | 16 column span (positive uint), 17 row span (positive uint) |
| 26 | Footnote | none |
| 27 | Citation | none |
| 28 | Cross-reference | 16 target UUID |
| 29 | Page boundary | 16 namespace (text), 17 printed label (text), 18 physical page (uint) |

Unknown node types or schema versions MUST be rejected by v1 readers. Table children MUST be rows, row children cells; spans MUST fit a rectangular grid without overlap. Problem shared instruction references MUST resolve to type 19. Page boundary nodes MUST be leaves and have empty text. Every page index logical key MUST include a whole-node span for its corresponding page-boundary node; subsequent spans describe page content. Multiple boundary nodes for a repeated printed label are permitted and all are returned. Mathematical LaTeX is data, not executable TeX; render with trusted mode disabled and bounded expansion. Figure asset media types MUST be checked against decoded content before rendering. HTML, SVG and other active-capable assets MUST NOT execute scripts or load external resources; sanitize or render in isolation. Unsupported assets may be exposed as inert bytes only.

Inline run maps: key 1 start byte (uint), 2 end byte (uint), 3 kind (uint: 1 emphasis, 2 strong, 3 code, 4 superscript, 5 subscript, 6 node reference), 4 target UUID (required only for kind 6). Runs refer to field 2 text, MUST be nonempty, ordered by start ascending then end descending, and MUST be nested or disjoint, never crossing. Reference runs MUST resolve. Canonical textual projection of a node is exactly UTF-8 encoding of field 2, without implicit normalization, child concatenation or markup. Equation nodes SHOULD provide a readable textual projection. Structural subtree text is obtained by explicit traversal, not by implicit projection.

## 8. Identity, revisions and annotations

Document, revision and node IDs are UUIDv7 (RFC 9562). Writers assign IDs once and persist them; a correction preserves logical node ID where the semantic object remains the same. Physical chunk IDs and offsets are revision-local. Content hash is BLAKE3 of `u16 node_type || u16 schema_version || canonical CBOR payload` (excludes envelope length and node ID). It includes child references but not recursively hashed child contents. Asset hash is BLAKE3 of exact decoded asset bytes.

Revision map chunks contain a deterministic CBOR array of maps: key 1 old node UUID, 2 array of replacement UUIDs, 3 kind (1 replaced, 2 split, 3 merged, 4 deleted). Old IDs are unique across all map chunks. Replacement IDs MUST resolve in the new revision. Deleted has zero replacements, split at least two, replaced and merged exactly one. A merge is represented by multiple old IDs mapping to the same replacement. Unchanged IDs need no entry. Full cross-revision validation requires the previous container. Maps do not assert exact offset equivalence.

External annotation anchors SHOULD include document ID, revision ID, node ID, content hash, start/end UTF-8 byte offsets, exact text, prefix and suffix context. Reanchoring first checks unchanged identity and content, then revision mappings and exact context. Ambiguous matches remain unresolved. Never silently move an annotation to an unrelated passage. Solutions and verification records likewise remain external and reference exact revisions and node content hashes.

## 9. Random access and distribution

Readers fetch header, directory, manifest, relevant root/page, node record chunk, then referenced dependencies. They MAY cache immutable bytes keyed by document revision and trusted object identity. HTTP readers SHOULD request identity encoding and validate Content-Range, exact response length and stable strong ETag or immutable object generation. A server returning a full response MAY be accepted only within configured resource limits. Mixed revisions MUST NOT be combined. Range coalescing and prefetch are implementation choices. BLAKE3 detects corruption but does not authenticate publishers: authenticity requires a trusted external digest, signature or authenticated distribution channel. No signature format is defined in v1.

## 10. Validation and resource safety

Validate header and directory bounds, alignment, uniqueness, reserved fields, overlap, exact lengths and hashes before use. Validate decompression output and window limits, CBOR canonical form, UTF-8, schema, index order and references, tree structure and asset hashes. Full validation MUST check structure and reading-order indexes against the tree, page and passage spans against text, problem labels against nodes, provenance source IDs against registry, and node index offsets against actual record boundaries. Lazy validation MUST NOT claim whole-file validity. Readers MUST impose configurable limits on file size, directory entries, total decoded bytes, allocations, recursion, reference expansion and rendering work; resource-limit errors are distinct from malformed input. Implementations MUST NOT allocate directly from unchecked lengths or follow external URIs automatically. WASM and native readers share validation rules. Error categories: invalid format, unsupported version/feature, integrity failure, resource limit, I/O failure, unresolved reference. Partial reads MUST NOT expose unvalidated bytes as trusted semantic content.

## 11. Implementation and conformance plan

Zig packages: core, reader, writer, schema, WASM, CLI and tests. CLI SHOULD support inspect, validate, pack, unpack and benchmark. Xapian and USearch indexes are external derived artifacts. GCS and Firestore are deployment choices, not format dependencies.

Required fixture suite before release: minimal root-only document with all eight indexes; literary chapter with Unicode and verse; textbook with repeated page labels, shared instructions, multipart problems and cross-page spans; split asset; multi-page index and segmented values; corrected revision and split/merge mappings; malformed headers, overlap, overflow, duplicate IDs, invalid CBOR, invalid UTF-8, corrupt hashes, excessive Zstandard window, cyclic child graph and broken references. Fixtures MUST include expected bytes/hashes and expected lookup results. Native and WASM readers MUST agree. Fuzz parsers and decompression boundaries; benchmark range count, transferred bytes, decode latency and peak memory on desktop and mobile against ZIP+Zstandard baselines. Compare 64, 128 and 256 KiB targets. No fixtures or benchmarks are claimed to exist yet.

## 12. Design status and compatibility

This draft formalizes the agreed 128-byte header, 64-byte directory, CBOR, Zstandard, BLAKE3, UUIDv7 identities and immutable revisions. New editorial decisions include manifest chunk ID 1, exact index encodings and registries, segmented list values, explicit textual projection, asset and metadata limits, no footer, and no compression dictionaries in v1. The earlier conceptual `u128` node identifier is clarified as RFC UUID bytes. Index pages are slotted variable-key tables rather than separate string tables; this simplifies independent page decoding. These decisions require implementation review before freezing v1.0. The format does not guarantee smaller files than ZIP; its principal advantage is native semantic addressing and bounded random access. Format license, MIME registration, signature scheme, precise source geometry and executable conformance fixtures remain pending. No implementation or interoperability testing has been performed.
