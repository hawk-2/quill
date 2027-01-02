# Quill API v1

## GCP service

Build with `zig build api`. The service reads GOOGLE_CLOUD_PROJECT, QUILL_IDENTITY_API_KEY, QUILL_ARTIFACT_BUCKET and optional PORT (default 8080). It binds loopback locally and all interfaces inside Cloud Run. The attached service account supplies short-lived OAuth access tokens through the metadata service. The local integration suite uses injected adapters and does not require credentials.

Every GCP route requires a bearer ID token from Identity Platform with Google sign-in. Account lookup validates the token. Claims must match the configured project, returned UID and account validity window. Firestore must independently report approved, unexpired membership. Membership records use the lowercase BLAKE3 hex digest of the internal UUIDv7 encoded as 32 lowercase hexadecimal characters as document ID. No email domain participates. Backend services alone may write membership and publication data.

## Local service

Run `bun run dev` on Linux. Only 127.0.0.1 is bound, even with K_SERVICE set. PORT defaults to 8080. QUILL_LOCAL_DIR defaults to .quill-local relative to the working directory. Use a private directory for one operator. Each start replaces .token with a new bearer credential readable only by the owner. Never forward the port or share this token. The same REST paths below support local requests. Pass the token as the third argument to the TypeScript httpSource helper for an explicitly trusted API URL. Reopen the reader after restart.

Without catalog.json the server serves an authored synthetic exercise. To replace it, place authorized files in the local directory and write catalog.json there. An empty array starts an empty catalog. An example for an unreviewed document follows.

```json
[
  {"file":"lesson.quilldoc","original":"lesson.pdf","original_display":true}
]
```

Set original_display only with permission to display the original. Its BLAKE3 digest must match a manifest source. Set verified to true only after human verification. A verified document may omit the original. The operator is responsible for rights and verification. Use regular files with simple basenames, up to 256 MiB each. Stop the service before changing files. Startup validates each QuillDoc and rejects duplicate document IDs, missing required originals and malformed configuration. Up to 128 revisions appear in configuration order, one per document. Structural search uses the document itself as the index.

Optional jobs.json contains up to 256 objects with input matching Input in src/worker/jobs.zig and a positive max_attempts. Encode identifiers and hashes as JSON arrays of bytes. Startup prints each stage key. The server persists enqueue and cancellation under jobs/ across restarts. It does not dispatch work or invoke models. There is no synchronization with GCP.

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

A match also returns source_ordinal, a zero-based physical PDF page or null. The server requires display authorization, a matching manifest source digest and a single page across all provenance segments. Never substitute the printed page label. When requires_original is true, show the node only while that page is rendered and withhold descendants without their own mapping.

Limits are 16 KiB per body, 4 KiB per query, 128 requested problem labels, 256 hits, 128 artifact reads and 32 MiB transferred per lookup. The server pins one publication and returns its revision and original-display requirement. Structural requests never dispatch inference. Unsupported text queries on the structural-only build return 422.

## Internal inference accounting

Only trusted workers can request a reservation. No public route or local server dispatches a model. The approved ingestion_runs definition for an extraction or solution stage must include billing_member (the lowercase membership document ID) and inference (the exact Zig JSON serialization of models.Request). A trusted scheduler owns these fields. Missing or different values deny the reservation. The job determines the document. The reservation transaction checks the member, stage, active worker and lease fence.

Before enabling a window, provision inference_budgets documents with integer limit, held and spent in USD nanodollars. Start new accounts with zero held and spent. Keys are global_WINDOW, user_WINDOW_MEMBER and document_WINDOW_DOCUMENT. Use decimal nonzero window IDs and lowercase hexadecimal identifiers. Helium additionally requires helium_WINDOW and job_STAGE, where STAGE is the stage key across all attempts. Never reset an account with outstanding reservations. Keep old accounts available for reconciliation.

Each inference_reservations ID joins the stage key and decimal fence with an underscore. Only a successful new reservation authorizes a call. If the commit outcome is uncertain, inspect that reservation and reconcile before retrying. A duplicate is never permission to dispatch. Unknown usage remains held. Settlement uses the original window and rates even after a worker lease expires.

For a solution stage the trusted definition also stores solution_request as JSON matching src/solutions/request.zig. The worker recomputes the stage key before reservation. The scheduler must derive all references from authorized source content and include the generation policy digest. The private owner is the membership digest. Class access uses class_memberships keyed by lowercase class ID, underscore and membership digest. The billed member must still have access at reservation. Invalidate the definition on rights withdrawal. A stored candidate receipt alone grants no display rights or verification.

## Cloud Tasks reconciliation

Build with `zig build dispatch`. The resulting quill-dispatch binary is an internal Cloud Run job. Running it with real credentials can create billable tasks. It is separate from local development and requires an attached service account with Firestore read, region job update and Cloud Tasks enqueue permissions and permission to act as the task invoker. The worker must be private and enforce invoker authentication before processing the body. Never configure a public endpoint.

| Setting | Purpose |
|---|---|
| GOOGLE_CLOUD_PROJECT | Firestore and Cloud Tasks project |
| QUILL_TASK_LOCATION | Queue location |
| QUILL_TASK_QUEUE | Queue ID |
| QUILL_WORKER_ORIGIN | HTTPS worker origin without a trailing slash, also the OIDC audience |
| QUILL_TASK_INVOKER | Dedicated service account email with worker invoke permission |
| QUILL_DISPATCH_PAGES | Required limit of 1 to 32 pages per pass, 32 keys per page |
| QUILL_DISPATCH_AFTER | Optional last processed stage key from a previous pass |

Pass the returned after value to resume a scan. A null cursor completes a pass. Begin another pass from the start to pick up newly pending records. The process reports recovered, created, duplicate, skipped and failed counts. A failed pass needs another scan. A quota error stops the pass. No transaction stays open while a task is submitted.

The request body at /internal/stages is a quill.v1.StageDelivery Protobuf. It identifies the stage and expected next fence. Names are stable for one attempt. A duplicate submission can mean a recently deleted task and does not prove the worker received it. Dispatch intent stays set until the worker claims the job. A stale delivery cannot claim a later attempt. Retry deadlines are UTC timestamps derived from persisted epoch seconds. Only validation jobs are currently submitted by quill-dispatch. Other stage handlers and automatic scan scheduling are pending.

Each pass first checks up to 32 expired leases in expiry order. A transaction rechecks each claim so a renewal or completion between scan and recovery is respected. Deterministic work with remaining attempts and approval becomes pending. Expired extraction and solution work is blocked for usage reconciliation. Investigate persistent recovery errors promptly because a full page of invalid records can delay later recoveries.

## Private validation worker

Build with `zig build validation-worker`. Run quill-validate only behind Cloud Run IAM with unauthenticated access disabled and only the task invoker granted service invocation. The service relies on the Cloud Run proxy to authenticate OIDC and does not authenticate direct HTTP connections. Never expose its socket to other callers. K_SERVICE and PORT are supplied by Cloud Run. Configure GOOGLE_CLOUD_PROJECT and QUILL_ARTIFACT_BUCKET. The worker identity needs read access to approved definitions and pinned artifacts and transactional access to region_jobs. Use one concurrent request per instance.

A trusted validation definition includes validation_plan as a JSON string encoding src/worker/validation.zig Plan. The candidate and optional predecessor descriptors include immutable GCS generations, sizes and BLAKE3 digests. Pin Plan.digest in the stage input configuration, and the registered original source digest in source. The worker reads at most 256 MiB per file in 1 MiB ranges with a 128 MiB validation scratch budget. Provision memory for both files, scratch and request overhead. Use a Cloud Run timeout and task deadline compatible with the 900 second lease. These provisional bounds still need corpus measurements.

The worker verifies the registered source and checks predecessor mappings before completing the validation job. Completion does not publish a generation or imply human verification. A malformed request or unsupported stage cannot claim a job. Repeated delivery of an already claimed fence returns HTTP 204.

## Membership administration

After confirming Hunter membership and the exact Identity Platform subject in the configured project, an approved administrator can POST `{"subject":"provider-uid","confirmed":true}` to /v1/memberships/approve. This records an administrator attestation. The service does not consult school accounts. The transaction creates the identity link, an ordinary approved membership with no privileges, and an audit event. Repeating the request returns the same user_id while the membership is approved. Revoked, suspended or expired accounts require separate review. Unlinked users cannot sign in to Quill.

The identity_links key is lowercase hexadecimal BLAKE3 over the UTF-8 bytes of identity-platform, a zero byte, project ID, another zero byte and provider UID. The user_id string field contains the internal UUIDv7 in lowercase hex without separators. Only trusted provisioning may create the first administrator link and corresponding membership. Before enabling this build on existing data, migrate any provider-keyed memberships and dependent ownership, class and billing references to the internal identity. Check for duplicates and preserve original audit history. There is no legacy authentication fallback. No migration runs automatically.

POST /v1/memberships/revoke with user_id (the internal UUIDv7) and reason. Valid reasons are membership_ended, account_compromised, moderation and approval_error. An approved administrator is required. A single transaction marks the membership revoked, clears privileged flags and records an audit event without deleting the link. Retrying an existing revocation returns 204 without a duplicate event.

## Highlights and annotations

Use /v1/documents/{document}/revisions/{revision}/annotations. All operations use the current revision and require membership. The default visibility is private. To share deliberately use visibility=hunter or visibility=class with class set to a class UUIDv7. Use the same scope parameters for retrieval and deletion. Local development permits private access only.

PUT to the collection path followed by /{annotation} with a new client UUIDv7. Send JSON such as `{"node":"01900000000070008000000000000006","start":0,"end":4,"text":"Check the reasoning"}`. Omit text for a highlight. Offsets are UTF-8 bytes into canonical node text with an exclusive end. The server captures the selected text and context. Selections are limited to 4096 bytes, plain-text notes to 8192 bytes and the request to 16 KiB. Retrying the same selection and note returns 204. Reusing an ID for changed content returns 409. DELETE at that path removes the author's contribution in the selected scope.

GET the collection to read up to ten items in ID order. Pass next as cursor until null. A null node means that the anchor needs manual resolution. Never guess the position. The response omits stored source excerpts, surrounding context and internal account identifiers. Respect requires_original before displaying semantic material. Local notes use an atomic file per document with limits of 512 entries and 8 MiB. They do not synchronize with GCP.

## Same-node corrections

The GCP server accepts PUT at `/v1/documents/{document}/revisions/{revision}/corrections/{correction}`. The final path component is a fresh UUIDv7 in the same compact form as the other IDs. Send a JSON object of up to 128 KiB with the following fields.

| Field | Meaning |
| --- | --- |
| subject | Curriculum subject UUIDv7 assigned to the document |
| node | Existing node UUIDv7 |
| before | 64 hexadecimal characters of the base QuillDoc node content hash |
| record | Standard padded Base64 of one complete canonical replacement record |
| text | Alternative to record for plain text edits. Supply exactly one of text or record. |
| reason | Nonblank UTF-8 explanation up to 2048 bytes |

The replacement must preserve the ID, type and ordered children and must change the content. The server supplies the author and submission time. Identical retries leave the first timestamp intact. An authenticated independently appointed reviewer sends an empty POST to the same path followed by `/approve`. Success returns 204. Changing a proposal or attempting to replace an approval returns 409. A stale base returns 412. A decision records an overlay for a rebuild. Publication still requires a new validated revision and search generation.

Both transactions require active membership, a readable current generation, an authorized original and a matching document_subjects/{document} record with string field subject. A reviewer_appointments/{subject}_{member} document contains integer expires_ms and boolean revoked. The member key is the same internal identity digest used for memberships. Maintain both collections through trusted administration. Contributor requests cannot assign a subject or grant roles. Corrections are create-only by proposal ID. The correction_approvals key joins document, revision and node IDs with underscores. No external access to either collection is intended. The local single-operator binary has no independent reviewer and returns 404 on these routes.

A trusted rebuild reads Corrections.batch for its base document and revision. The batch digest binds those IDs and the ordered node IDs, immutable proposal IDs, reviewer hashes and approval timestamps. A staged publication_generations record must carry this digest in correction_batch as lowercase hexadecimal when changing a revision with approvals. Omit it when no approvals exist. Activation checks the current decision set inside the pointer transaction. An intervening approval requires rebuilding against a fresh batch. A same-revision search refresh does not consume pending decisions.

The current query reads up to 257 decisions and rejects sets over 256, without publishing a partial batch. Rebuilds need an arena sized for the proposal payloads. The immutable proposal and decision collections must remain server-only and create-only.

For a correction-only build, set validation_plan.correction_batch to the 32 digest bytes as a JSON integer array, and pin the predecessor artifact. The validation worker rejects missing approvals, a mismatched batch or any changes outside the approved records. The private staged generation uses the same digest in hexadecimal. Omitting correction_batch preserves the existing plan digest for ordinary ingestion. Validation without the Firestore review adapter cannot accept a batch-pinned plan.

## Subject reviewer administration

An active administrator may POST to `/v1/reviewer-appointments`. Use a new UUIDv7 event ID for each distinct decision and the same ID when retrying it. Send the internal member UUID in user_id, a curriculum subject UUID in subject and a nonblank reason of at most 512 UTF-8 bytes. The event, subject, user_id and previous fields use compact lowercase hexadecimal IDs.

For the first appointment, send previous as null and expires_ms as a future Unix timestamp in milliseconds. For a renewal or subsequent appointment, set previous to the latest committed event for this member and subject. To revoke, set expires_ms to null and supply that same precondition. A legacy grant without an event can only be revoked with previous set to null. A reviewer appointment cannot restore membership. Administrators cannot appoint themselves.

HTTP 204 acknowledges a recorded decision. Replaying a prior successful event does not change current access. An event ID reused for different content or a stale previous event returns HTTP 409. The server updates reviewer_appointments and writes an immutable reviewer_events record together. Only trusted administrators should have access to the audit trail.

## Pending correction review

GET `/v1/documents/{document}/revisions/{revision}/corrections?subject={subject}` requires current membership and an active appointment for the document's assigned subject. The server scans four proposals at a time in ID order, excluding the reviewer's own submissions and nodes with a recorded decision. Pass next unchanged as cursor until null, even when items is empty.

Each item contains id, node, reason, submitted_ms, before, record, preview and source_ordinal. The record is a Base64 QuillDoc node. Treat all contributor content as untrusted. Keep the corresponding original page visible when reviewing it. A null ordinal cannot establish a single matching page. The response omits internal account identifiers.

The server accepts text changes to paragraphs, headings, problems, subproblems and shared instructions without inline runs. Both texts must fit 8192 UTF-8 bytes. The replacement must be nonblank. A preview contains current and proposed strings only when the source ordinal is available and the entire record outside the encoded text field is unchanged. For a null preview, require full record review. Never approve from a partial comparison.

The corrections.partition string joins the compact document, revision and subject UUIDs with underscores. Existing proposals written before this field was added need a trusted backfill from their metadata to appear in the queue.

GET the same corrections collection with `?access=1` to discover the assigned subject and whether the caller currently has a reviewer appointment. Include `&node={id}` for a potential edit. The response includes subject, reviewer, requires_original and edit. The edit is null unless the record supports plain text replacement and has a single matching original page. Otherwise it includes node, before, text and source_ordinal. Keep the matching original visible when editing. The access response grants no permissions. The server checks authorization again for every queue request and write.

## Community solution revisions

Use `/v1/documents/{document}/revisions/{revision}/problems/{problem}/solutions` for a whole problem. A subpart needs its parent problem so shared instructions remain in scope. Omit visibility for private submissions, or select `?visibility=hunter` or `?visibility=class&class={classId}` on the cloud API. The local operator can only use private visibility.

PUT to the collection followed by `/{solutionRevision}` using a fresh compact UUIDv7. Include an explicit assumptions string, which can be empty, and a nonblank final answer. Each of 1–64 steps must have an explanation and justification. Up to 16 hints are optional. The JSON body limit is 64 KiB with a combined 48 KiB of UTF-8 text. Each explanation, justification or answer can use up to 16 KiB. Each hint and the assumptions can use up to 4 KiB.

```json
{
  "steps": [
    {"explanation":"Add 3 to each side of x − 3 = 5.","justification":"Adding the same number preserves equality."}
  ],
  "answer":"x = 8",
  "assumptions":"x is real.",
  "hints":["Undo the subtraction."]
}
```

The service derives the author, timestamp, problem hash and dependency hashes. Identical retries return 204 and retain the original timestamp. A conflicting submission at that ID and scope returns 409. No model or symbolic checker runs on submission. The server stores community revisions in solution_revisions on Firestore or a private per-partition file locally. Local storage allows 128 submissions and 8 MiB per partition.

GET lists four revisions at a time in ID order. Pass next as cursor until null. The response includes problem_hash and requires_original. Keep a required original visible. This endpoint lists community submissions and their human assessments in ID order. It does not rank alternatives. Treat all text as untrusted. A new document revision gets a separate partition.

## Human solution review

A shared solution list includes digest, can_review, decision, reviewed_ms and human for each entry. An independently appointed subject reviewer can send POST to the collection followed by `/{solutionRevision}/review` with the same visibility and class parameters. Include the listed digest as expected and a decision object with outcome (verified, disputed or rejected), reasoning and answer. Both assessments must be nonblank and each may contain up to 2048 UTF-8 bytes.

The transaction checks active membership, class access, the publication, current appointment, authorship and the immutable revision digest. The digest covers the version-one server JSON representation of the revision, including assumptions, steps, dependencies and final answer. Treat it as opaque. A stale digest returns 412. A successful decision creates a versioned verification_records entry with the reviewer, subject, digest, assessment and time. Exact retries return 204. Other attempts to replace the first review return 409. No private, local or self review is allowed. Human judgment is independent of automated checks. A dispute resolution workflow remains pending.

### Recommended solutions

For a shared class or Hunter list, add `view=recommended` to GET up to four recommendations. This view has no cursor. It orders verified contributions first, followed by unreviewed contributions in ascending revision ID order. Automatically checked contributions have a reserved intermediate tier pending verification integration. Disputed and rejected contributions remain visible in the full list. Private submissions never enter a recommendation index.

The service writes solution_recommendations pointers in the same Firestore commit as each shared submission or review. The pointer name includes the partition digest, tier and solution revision ID. The service rechecks the partition, revision and independent review in a single transaction before returning results. Existing shared records from earlier builds require a trusted pointer backfill before enabling this view or recording new reviews. No deployed data migration has been run.

## Personal reputation

GET `/v1/reputation` on the GCP API for the authenticated member's global contribution counts. Add `?subject={subject}` for one subject. There is no user selector. The response includes accepted_corrections, verified_solutions, confirmed_reports, useful_votes and points. Points are null until the operator sets QUILL_REPUTATION_WEIGHTS to a JSON object with accepted_correction and verified_solution integer weights in 0–65535. Optional confirmed_report and useful_vote weights default to zero. Changing weights recalculates points from counts. Scores do not grant privileges.

An accepted correction or verified community solution creates a reputation_events record and increments the global and subject reputation_counts documents in the decision transaction. The immutable event key uses the action and decision source key. Retries of a recorded decision do not award again. Only the backend should have access to member identifiers and source records. The counts are derived projections. Earlier decisions require reconciliation before relying on totals.

## Solution reports

POST to the shared solution path followed by `/report` in the same class or Hunter scope. Include the listed digest as expected, a category (incorrect, abuse, privacy or other) and a nonblank reason up to 2048 UTF-8 bytes. Do not include personal information.

Each member can file one immutable report per shared solution. Submitters cannot report their own work. An identical retry returns 204. Changed content at the same report key returns 409 and a stale solution digest returns 412. The reports collection contains sensitive audit data and must be accessible only to the backend. Reporting by itself neither removes the solution nor earns reputation.

### Restricted report queue

A moderator with current access to a shared problem can request `view=reports` on the solutions collection. The server checks the active revision and class membership inside the read transaction. It scans up to four reports and withholds reports involving the moderator as author or reporter. Responses include an opaque case key, submission time, category, reason and the exact solution content. Reporter and author identifiers stay internal. Pass next as cursor until null even on an empty page. Never log free-text reports.

### Moderation decisions

POST to a shared solution path followed by `/moderate` with report (the opaque case key), expected (the solution digest), outcome (dismiss or withdraw) and reason (1–2048 nonblank UTF-8 bytes). Moderators cannot decide reports involving themselves as reporter, author or prior verifier. The backend checks current scope, identity and case data in the same transaction as the decision.

A dismissal closes that report. Withdrawal hides the submission, drops its recommendation, closes outstanding cases for the submission and awards one confirmed report. If it had earned a verification award, a compensating event reverses that award against the original subject. The backend requires the earlier award to exist. Historical deployments must reconcile missing events first. Original submissions and reviews remain immutable. Full lists can have empty pages after removals. Follow next until null.

The moderation_events and solution_withdrawals collections are backend-only. The moderator's reason and identifier do not appear in the solutions response. Decisions cannot be overwritten through this endpoint. An appeal path remains pending.

## Useful votes

POST to the shared solution path followed by `/vote` with the listed digest as expected. Only unreviewed and verified shared solutions accept votes. Self-votes are forbidden. The same member voting again on the same eligible solution returns 204 without another award. The API checks class membership, publication, exact content and withdrawal state in the vote transaction. Clients can retry a transaction conflict.

A votes document is unique per permission partition, solution and member. The vote_pairs document for an unordered pair of members prevents rapid reciprocal awards across scopes. The default exclusion window is 86400 seconds. Set QUILL_RECIPROCAL_WINDOW_SECONDS to a positive integer to change it. The server does not disclose voter identities through public endpoints.

The transaction updates solution_votes for a bounded withdrawal cost. A confirmed withdrawal records an aggregate compensating event and subtracts the corresponding useful votes from the original subject and global counts. All original vote records remain available for reconciliation. A subject reassignment requires reconciliation before accepting more votes.
