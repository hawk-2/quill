# Quill API v1

Build with `zig build api`. The service reads GOOGLE_CLOUD_PROJECT, QUILL_IDENTITY_API_KEY, QUILL_ARTIFACT_BUCKET and optional PORT (default 8080). It binds loopback locally and all interfaces inside Cloud Run. The attached service account supplies short-lived OAuth access tokens through the metadata service. The local integration suite uses injected adapters and does not require credentials.

Every route requires a bearer ID token from Identity Platform with Google sign-in. Account lookup validates the token. Claims must match the configured project, returned UID and account validity window. Firestore must independently report approved, unexpired membership. Membership records use the lowercase BLAKE3 hex digest of the UTF-8 UID as document ID. No email domain participates. Backend services alone may write membership and publication data.

## Documents

Document and revision URL components are 32 hexadecimal characters encoding UUIDv7. Read routes are idempotent and return private, non-cacheable responses. Send requests to a trusted API origin only.

| GET route | Result |
|---|---|
| `/v1/documents?limit=10&cursor=…` | JSON items and nullable next cursor. Limit 1–25. Pass next unchanged as an encoded parameter. |
| `/v1/documents/{document}` | Current revision, title, edition, verification, original availability, required original display, artifact digest and search generation digest |
| `/v1/documents/{document}/revisions/{revision}/content` | QuillDoc bytes |
| `/v1/documents/{document}/revisions/{revision}/original` | Authorized source bytes |

The catalog uses Firestore document-name order and opaque page tokens. Filtering unavailable generations can yield short or empty pages. Stop only when next is absent. Each read resolves the active pointer and checks the corresponding generation. A subsequent publication may invalidate an earlier response. Start a fresh reader on HTTP 412. Unreviewed and reported records require simultaneous original display. The client must withhold those semantic views when it cannot display the authorized original.

Binary routes require a single closed byte range, at most 16 MiB. A successful response is HTTP 206 with Content-Range and a strong ETag. Send that ETag as If-Match for every later read. Transfer uses identity encoding. Do not fetch a source URI from a document.

## Errors

Application errors contain a JSON code. HTTP 400 denotes malformed parameters, 401 missing or invalid authentication, 403 membership denial, 404 unavailable content, 412 revision or generation changes, 416 invalid ranges and 503 an unavailable dependency. Retry transient reads with a bounded delay. Neither downstream error bodies nor credentials are returned to clients.

## Publication data

Only trusted validation jobs stage publication_generations. Keys join document, revision and search digest with underscores. A generation records validated and withdrawn booleans and a JSON publication descriptor in a string field. Immutable document and index bytes stay in GCS. The documents collection stores the active revision and search digest. Membership and generation eligibility are rechecked in the Firestore pointer transaction. The transaction writes a create-only publication_events entry alongside the pointer. Retrying the same active target is a no-op. A stale expected revision or search digest fails before publication.

## Stage jobs

An approved operator or administrator may use `/v1/jobs/{key}`. The lowercase 64-character hexadecimal key hashes the stage, document and revision IDs, source, configuration, region, parser versions, schema and model policy. A trusted dispatcher registers an approved definition with a finite retry allowance under ingestion_runs before enqueue. These requests have no body.

| Method | Behavior |
|---|---|
| PUT | Queue the registered stage once. Repeating the request returns the existing state. |
| GET | Return id, stage, state, attempts and nullable failure category. |
| DELETE | Cancel unfinished work. Repeating cancellation is safe. Completed jobs return HTTP 409. |

The Firestore region_jobs record stores a pending dispatch flag and the current lease and fence. Enqueue does not call an inference provider. Internal workers must claim, renew and complete through transactions. A stale lease cannot write a checkpoint. An expired model stage is blocked for outcome reconciliation. A completion receipt must describe an already durable artifact.

## Structural assignment search

POST JSON to `/v1/documents/{document}/revisions/{revision}/search`. The query field accepts page, problem, passage or act/scene references. For example, `{"query":"page 7 problems 1–3","namespace":"body"}`. Printed references require an edition namespace. A problem-only request may specify a scope UUID. A scene requires an edition-specific mapping. Missing references return an empty matches array. Each match supplies a node ID, optional scope, and UTF-8 start and end offsets. End 4294967295 denotes the complete node.

Limits are 16 KiB per body, 4 KiB per query, 128 requested problem labels, 256 hits, 128 artifact reads and 32 MiB transferred per lookup. The server pins one publication and returns its revision and original-display requirement. Structural requests never dispatch inference. Unsupported text queries on the structural-only build return 422.
