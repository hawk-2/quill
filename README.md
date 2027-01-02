# Quill

Initial Linux x86_64 development build. Install Bash, curl, tar (gzip and xz), GNU Make, patch, unzip, coreutils and standard Linux development headers. Run from the checkout root.

```sh
bash native/prepare.sh
export PATH="$PWD/.tools:$PATH"
bun install --frozen-lockfile
zig build
bash native/epub.sh
zig build epub-test
bash native/usearch.sh
zig build usearch-test
zig build proto
zig build test
zig build conformance
bun run lint
bun run typecheck
bun run test
```

Preparation verifies SHA-256 of exact archives (normalized source trees for timestamped Gitiles downloads) and seeds Zig's content-addressed package cache. Preparation also applies the reviewed httpz shutdown patch to a local copy. Build only with the pinned tools. To recover a stale local build, remove the generated .tools, .zig-cache and zig-out directories and repeat preparation. Keep the PATH export for each new shell. Run bun run format before committing. See IMPLEMENTATION.md for coverage and licensing gates.

For local ABI checks after the preceding preparation and EPUB build, run the following. Xapian and SymEngine tests produce local linked binaries. Do not distribute those artifacts until the licensing gates in IMPLEMENTATION.md are resolved.

```sh
zig build pdfium-headers
bash native/xapian.sh
zig build xapian-test
bash native/symengine.sh
zig build symengine-test
```

The pdfium-headers step checks the C API. The Xapian probe uses local memory and exercises exception handling. SymEngine uses a static GMP build. Both source builds use GNU Make and require Linux build utilities including ar, ranlib, sed, awk and grep.

`zig build proto` generates `zig-out/proto/quill.pb` and `zig-out/proto/quill/v1.pb.zig`. The interop test compares the generated Zig codec with protoc 32.1 using the same binary artifact fixture. When changing the contract preserve compatibility with this fixture.

Use `bun audit` for locked development packages. Run `bash native/notices.sh` after preparation, or add `--pdfium` after the PDFium dependency checkout. The command checks notice files and generates a review bundle under `zig-out/`. Distribution still requires a release-specific SBOM and legal review.

## PDFium link and rendering check

After basic preparation, install GNU tar, g++, libstdc++ development headers, pkg-config and Python 3 for the upstream GN build scripts. Reserve several GiB for the source trees, compiler and build outputs. Run from the repository root on Linux x86_64.

```sh
bash native/pdfium-prepare.sh
bash native/notices.sh --pdfium
bash native/pdfium.sh
zig build pdfium-test --summary all
```

The GN build uses two Ninja jobs. It links PDFium statically and uses the host GNU C++ runtime. The test embeds a synthetic one-page PDF and checks rendering, glyph geometry, character extraction and rejection of truncated input. It never opens an external document.

## Pinned Linux build environment

Use a fresh Linux x86_64 checkout and Docker with BuildKit. Run the initial preparation, PATH export and frozen Bun install above. BuildKit needs network access to construct the image from the digest-pinned Debian base and signed Debian and security archive snapshots. The build commands then run without external network access. The loopback interface remains available for httpz tests.

```sh
bash native/offline.sh bash -euo pipefail <<'CHECKS'
zig build
zig build test --summary all
bun run lint
bun run build
bun run test
CHECKS
```

For the full native sequence use the commands in .github/workflows/check.yml. Prepare the PDFium sources before running its offline build. Avoid alternating host and container CMake builds in one checkout because CMake records absolute paths. The wrapper mounts the checkout writable and the prepared Zig package cache read-only. It places container build caches under .tools/container-home. Use it only with trusted build commands. No application image is published.

## QuillDoc tools

Run `zig build` and use the installed CLI on immutable, regular files. The following examples use the repository's synthetic fixtures.

```sh
zig-out/bin/quilldoc inspect tests/conformance/textbook.quilldoc
zig-out/bin/quilldoc validate tests/conformance/literary.quilldoc
zig-out/bin/quilldoc validate tests/conformance/compressed.quilldoc --previous tests/conformance/previous.quilldoc
```

Inspection reads the header, directory and manifest only. JSON output identifies that scope. Validation checks the complete structure, including decoded asset hashes. Supply the previous revision to check predecessor identity and old node references. Validation uses read-only private file mappings and a shared 128 MiB scratch budget. Do not modify or truncate the files while they are mapped. A shared file lock is advisory. Exit codes are 0 for success, 1 for an input or processing error and 2 for incorrect arguments.

## Range access and browser decoder

`quilldoc.reader.Reader.open` borrows a revision-stable source and an optional cache buffer. Release the owned directory with `deinit`. Use `quilldoc.query.Query.init` for one bounded set of lookups. Supply separate arena, scratch and cache buffers. Query results borrow the arena. Use `page`, `passage`, `problems`, `node` and `asset` to resolve structural keys. Call `exercise` with a selected problem ID to fetch shared instructions, descendants in preorder and indexed asset IDs. Fetch media bytes separately with `asset`. An empty result means no matching list. Missing node and asset IDs return UnresolvedReference. Only full validation checks unrelated chunks.

Run `zig build wasm` to install `zig-out/bin/quilldoc.wasm`. The scalar ReleaseSafe reactor uses Zig's bundled libc and a single Web Crypto entropy import. The module has an 80 MiB memory ceiling. Its fixed buffers reserve 16 MiB each for the directory, output and validation scratch, plus 16 MiB and 64 KiB for input. Complete-file validation in WASM is intended for bounded inputs. Large documents use ranges.

Bundle `@hawk2/quilldoc/worker` as a dedicated worker and provide the trusted build's module bytes and an application-selected URL. Send one message at a time and await each reply.

- `{ op: "open", wasm: ArrayBuffer, url: string }` opens a revision.
- `{ op: "chunk", id: number, kind: number }` returns integrity-checked, decoded bytes. Treat these as untrusted data until the corresponding schema is checked.
- `{ op: "close" }` drops the revision. Terminate the worker to interrupt a pending request.

The HTTP adapter requires 206 responses, identity encoding, exact ranges and a stable strong ETag. Cross-origin services must expose Content-Range, ETag and Content-Encoding and allow If-Match. A changed revision invalidates the worker session. The adapter never follows links from document metadata. `bun run test` builds the CLI and WASM, compares every fixture and exercises a Bun worker against a loopback range server.

## Local ingestion worker

Build both native dependency sets as described above. Run `zig build install ingest` and `bash tests/integration/worker.sh` with the pinned toolchain on PATH and Docker available. The integration test encodes the synthetic job in tests/integration/roman.textproto with protoc, validates the resulting QuillDoc, then checks rejection of changed input and exhaustion of a deliberately small address space.

For a trusted local job, run `bash native/ingest.sh job.pb source > draft.quilldoc` with a new output path. Only consume output on success. The launcher uses the pinned build image locally, mounts three read-only files, drops capabilities, runs as uid 65534, disables networking and sets process limits. Its private staging directory is removed on exit. Keep temporary storage private. The checkout and cloud credentials are never mounted into the parser. Set QUILL_INGEST_SECONDS, QUILL_INGEST_CPU_SECONDS or QUILL_INGEST_ADDRESS_BYTES to adjust the defaults of 120 wall seconds, 90 CPU seconds and 1536 MiB virtual address space. These are local limits awaiting corpus measurements.

The internal IngestDraft protobuf comes from a trusted operator or future catalog dispatcher. Never accept it from a public upload. Bind it to a registered object generation and BLAKE3 digest. Persist UUIDv7 identities before dispatch, with the document root first. A simple PDF then takes boundary and paragraph IDs per page and an explicit page namespace. EPUB takes retained semantic blocks in spine preorder and optional publisher passage paths. Include source, count, nesting and inflation limits. The worker emits an unreviewed initial revision only. The launcher stages output until successful worker exit. No job state, corrections, publication decision or inference request is written.

## Run the API locally or on GCP

After `bash native/prepare.sh`, export `PATH="$PWD/.tools:$PATH"` and run `bun run dev` from the repository root. This starts the loopback API on port 8080 with a synthetic book. No cloud account is needed at runtime. To build a standalone local executable, run `zig build local` and start `zig-out/bin/quill-local`.

In a second terminal in the same directory, list the catalog without putting the secret in the curl command line.

```sh
printf 'Authorization: Bearer %s\n' "$(cat .quill-local/.token)" |
  curl -fsS -H @- http://127.0.0.1:8080/v1/documents
```

For GCP, build with `zig build api` and run `zig-out/bin/quill-api` with an attached service account and the settings in [the API guide](docs/API.md). The two binaries share routes. The cloud binary has no local authentication fallback. Neither command provisions infrastructure or starts the frontend.

## Read locally

After preparing native dependencies, run the following from the checkout root.

```sh
export PATH="$PWD/.tools:$PATH"
bun install --frozen-lockfile
bun run local
```

This builds and starts the loopback API and browser together. Ctrl+C stops both. For separate terminals, use `bun run dev` for the API and `bun run web` for the browser.

Open http://127.0.0.1:5173 and enter the key from `.quill-local/.token`. Use the same PORT in both terminals if you changed the API port. WEB_PORT changes the browser port. Keep both ports private. Restarting the API rotates the key. The browser keeps it in memory until sign-out or reload. No GCP account or billable inference is needed for local reading.

Choose Exercise, enter `page 7 problem 1` with the body namespace and select Find. Select text in a single passage and choose Add note. Save an empty note for a private highlight. Use View passage to return to that node. Notes remain on this machine. The reader highlights resolved selections on the current notes page in browsers with CSS Custom Highlight support. Unreviewed text requires a matching original page.

Run `bun run test:browser` with Chromium at /usr/bin/chromium or set CHROMIUM to its executable. This runs an isolated local instance with temporary data. The Bun loopback proxy is for development only. For the GCP build, use the browser configuration below.

For an authorized PDF configured as an original in [catalog.json](docs/API.md), choose Compare original to view physical pages alongside a reviewed edition. Unreviewed editions open on the PDF. Search for a page or problem to display an individual mapped match with its source. Unmapped text stays hidden. The current viewer accepts PDFs up to 512 MiB, subject to the local service's smaller 256 MiB limit. Encrypted sources and non-PDF originals are unsupported.

After preparing PDFium and EPUB dependencies, run `bun run test:browser:pdf` to exercise ingestion through the browser. It runs the native worker directly on the repository-owned synthetic Roman numeral PDF, validates its output and opens a temporary authenticated catalog. Use the isolated ingestion launcher for imported documents.

## GCP browser build

With the native toolchain on PATH and Bun dependencies installed, run `QUILL_WEB_IDENTITY_API_KEY=... bun run build:web:gcp` using an HTTP-referrer and API-restricted **public browser key** for the same Identity Platform project as the backend. The browser bundle includes this key. Keep service credentials and the backend key out of the web build.

Serve zig-out/web-gcp on an HTTPS origin with /v1 routed to quill-api. Configure Identity Platform's Google provider and authorize the site's exact origin and root callback URL, including its trailing slash. Allow connections to the same origin and https://identitytoolkit.googleapis.com in the web content security policy. Exclude callback query strings from access logs and analytics. Disable open account creation at the provider and provision identities through approved onboarding. Hunter membership is separately checked by the API on every request.

The Google authorization code flow uses a single-use, ten-minute browser session. The callback clears its URL, checks state and exchanges the response through Identity Platform. The ID token lives in memory until expiry, sign-out or reload. No refresh credential is persisted. Browsers must sign in again after that. No email domain is required.

Run `bun run test:browser:identity` for the isolated Chromium test with simulated provider responses. It uses zig-out/web-fixture and no real accounts. Keep the fixture and the loopback build out of production hosting. Live project configuration and sign-in still need authorized verification.

In the GCP browser, find a mapped passage in an unreviewed PDF and choose **Suggest correction** to submit a text change and reason. Appointed reviewers can open **Review corrections** and load the queue for that book. Compare the text with the displayed source before approving. Approval queues a change for rebuilding the document. The active edition stays unchanged until publication. These shared workflows require the cloud membership and review services.

For reviewed editions in the GCP browser, the notebook opens on **Only me**. Select **Hunter** or enter an assigned class ID and choose **View class notes** before selecting a passage to share. Check the audience on the submission button. Cancel a draft before changing audiences. The local operator notebook is private.

Open **Solutions** below a whole problem. Choose **Private solutions** and **Write solution** to save steps, justifications, assumptions, an answer and an optional hint. Open the list again to read your submission. The cloud build also offers Hunter and class lists. Submitted work starts unreviewed and does not trigger inference.

### Optional local polynomial checks

After the Linux SymEngine build above, run `zig build verifier` and `bun test tests/verification`. The executable links static GMP and remains local pending licensing review. No GCP credentials or model calls are involved.

```sh
echo '{"domain":"real","check":"candidate_root","candidate":[-2,1],"nodes":[{"variable":"x"},{"mul":[0,0]},{"integer":4}],"left":1,"right":2}' | timeout 4s zig-out/bin/quill-verify
```

Each invocation reads one JSON object up to 16 KiB. Nodes are signed 32-bit integers, rational pairs with positive denominators, the variable x, or add/sub/mul pairs of earlier zero-based indices. Use the keys `integer`, `rational`, `variable`, `add`, `sub` or `mul`. The example checks whether −2 satisfies x² = 4. It makes no claim about other roots. Omit candidate for `equivalent` (compare polynomials) and `antiderivative` (compare left with the derivative of right). Treat a timeout, signal, invalid output or unsuccessful exit as inconclusive. The input digest covers every stdin byte including trailing whitespace. The CLI checks only the supplied expression and does not change review status.
