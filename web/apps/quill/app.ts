import "./solutions";
import { keyed } from "lit/directives/keyed.js";
import { cloud, begin, callback, finish } from "./identity";
import { LitElement, html, nothing } from "lit";
import "@hawk2/quill-reader";
import type {
  OriginalPages,
  QuillReader,
  SelectionAnchor,
} from "@hawk2/quill-reader";

interface Hit {
  node: string;
  source_ordinal: number | null;
}
interface Edit {
  node: string;
  before: string;
  source_ordinal: number;
  text: string;
}
interface Access {
  subject: string;
  reviewer: boolean;
  edit: Edit | null;
}
interface Correction extends Hit {
  id: string;
  reason: string;
  preview: { current: string; proposed: string } | null;
}
interface Book {
  document: string;
  revision: string;
  title: string;
  edition: string;
  verification: string;
  requires_original: boolean;
  original_available: boolean;
}
interface Note {
  start: number | null;
  end: number | null;
  id: string;
  node: string | null;
  mine: boolean;
  text: string | null;
}
interface Page<T> {
  items: T[];
  next: string | null;
}
function uuid() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  let time = Date.now();
  for (let i = 5; i >= 0; i--) {
    bytes[i] = time % 256;
    time = Math.floor(time / 256);
  }
  bytes[6] = 112 | (bytes[6]! & 15);
  bytes[8] = 128 | (bytes[8]! & 63);
  return Array.from(bytes, (x) => x.toString(16).padStart(2, "0")).join("");
}
class Library extends LitElement {
  protected override createRenderRoot() {
    return this;
  }
  #key = "";
  private expiry?: number;
  override connectedCallback() {
    super.connectedCallback();
    const response = callback();
    if (response)
      void this.run(async () => {
        const signal = this.active!.signal;
        const session = await finish(response, signal);
        signal.throwIfAborted();
        this.#key = session.token;
        this.expiry = window.setTimeout(
          () => this.signOut(),
          session.seconds * 1000,
        );
        await this.fetchCatalog("");
      });
  }
  private googleLogin() {
    void this.run(() => begin(this.active!.signal));
  }
  private library?: Page<Book>;
  private book?: Book;
  private comparing = false;
  private notes?: Page<Note>;
  private anchor?: SelectionAnchor;
  private paired = false;
  private results: Hit[] = [];
  private status = "";
  private active?: AbortController;
  private problemActions = (node: string) => {
    if (!this.book || (this.book.requires_original && !this.paired))
      return nothing;
    const path = this.base + "/problems/" + node + "/solutions";
    return keyed(
      path,
      html`<quill-solutions
        .path=${path}
        .newId=${uuid}
        .request=${this.api.bind(this)}
        .run=${this.run.bind(this)}
      ></quill-solutions>`,
    );
  };
  private get reader() {
    return this.querySelector<QuillReader>("quill-reader");
  }
  private get base() {
    return (
      "/v1/documents/" +
      this.book!.document +
      "/revisions/" +
      this.book!.revision
    );
  }
  private signOut() {
    this.reputation = undefined;
    window.clearTimeout(this.expiry);
    this.active?.abort();
    this.active = undefined;
    this.reader?.close();
    this.#key = "";
    this.library = undefined;
    this.resetBook();
    this.status = "";
    this.requestUpdate();
  }
  override disconnectedCallback() {
    this.signOut();
    super.disconnectedCallback();
  }
  private resetBook() {
    this.audience = "private";
    this.classId = "";
    this.matched = undefined;
    this.draft = undefined;
    this.queue = undefined;
    this.reviewing = undefined;
    this.subject = "";
    this.paired = false;
    this.comparing = false;
    this.querySelector<OriginalPages>("quill-original")?.close();
    this.reader?.close();
    this.notes = undefined;
    this.anchor = undefined;
    this.book = undefined;
    this.results = [];
  }
  private async run(task: () => Promise<void>) {
    if (this.active) return;
    const active = (this.active = new AbortController());
    this.status = "";
    this.requestUpdate();
    try {
      await task();
    } catch (e) {
      if (this.active !== active) return;
      if (!this.library) {
        this.#key = "";
        window.clearTimeout(this.expiry);
      }
      this.status =
        e instanceof Error && e.name === "LibraryError"
          ? e.message
          : "Unable to reach Quill. Check the service and try again.";
    } finally {
      if (this.active === active) {
        this.active = undefined;
        this.requestUpdate();
      }
    }
  }
  private async api<T>(
    path: string,
    method = "GET",
    body?: unknown,
  ): Promise<T> {
    const signal = this.active!.signal;
    const response = await fetch(path, {
      signal,
      method,
      credentials: "omit",
      redirect: "error",
      cache: "no-store",
      headers: {
        Authorization: "Bearer " + this.#key,
        ...(body ? { "Content-Type": "application/json" } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    const result =
      response.ok && response.status !== 204
        ? await response.json()
        : undefined;
    signal.throwIfAborted();
    if (!response.ok) {
      if ([401, 403].includes(response.status)) {
        this.signOut();
        this.status = cloud
          ? "Access denied. An approved Hunter membership is required."
          : "Access denied. Check your key and try again.";
        this.requestUpdate();
      }
      throw Object.assign(
        Error(
          "Request failed (" +
            response.status +
            "). Check your input and retry.",
        ),
        { name: "LibraryError" },
      );
    }
    if (result?.requires_original === true && !this.book?.requires_original) {
      this.resetBook();
      throw Object.assign(Error("This revision requires its original page."), {
        name: "LibraryError",
      });
    }
    return result;
  }
  private catalog(cursor = "") {
    return this.run(() => this.fetchCatalog(cursor));
  }
  private async fetchCatalog(cursor: string) {
    const page = await this.api<Page<Book>>(
      "/v1/documents?limit=20" +
        (cursor ? "&cursor=" + encodeURIComponent(cursor) : ""),
    );
    this.library = page;
    this.resetBook();
  }
  private login(event: SubmitEvent) {
    event.preventDefault();
    if (this.active) return;
    const form = event.currentTarget as HTMLFormElement;
    this.#key = String(new FormData(form).get("key")).trim();
    form.reset();
    void this.catalog();
  }
  private read(node?: string) {
    const book = this.book;
    if (!book || (book.requires_original && (!this.paired || !node))) return;
    void this.reader?.open(
      {
        document: book.document,
        revision: book.revision,
        url: new URL(this.base + "/content", location.origin).href,
        worker: "/worker.js",
        singleNode: book.requires_original,
        wasm: "/quilldoc.wasm",
        token: this.#key,
      },
      node,
    );
  }
  private choose(book: Book) {
    return this.run(async () => {
      this.resetBook();
      this.requestUpdate();
      await this.updateComplete;
      if (!this.active) return;
      this.book = book;
      this.comparing = book.requires_original;
      this.requestUpdate();
      await this.updateComplete;
      if (this.book !== book) return;
      if (book.requires_original) {
        this.openSource();
        return;
      }
      await this.loadNotes();
      this.read();
    });
  }
  private openSource() {
    void this.querySelector<OriginalPages>("quill-original")?.open(
      new URL(this.base + "/original", location.origin).href,
      this.#key,
    );
  }
  private async compare() {
    this.comparing = !this.comparing;
    this.requestUpdate();
    await this.updateComplete;
    if (this.comparing) this.openSource();
  }
  private audience: "private" | "hunter" | "class" = "private";
  private classId = "";
  private annotations(id = "", cursor = "") {
    const params = new URLSearchParams();
    if (this.audience !== "private") params.set("visibility", this.audience);
    if (this.audience === "class") params.set("class", this.classId);
    if (cursor) params.set("cursor", cursor);
    return (
      this.base +
      "/annotations" +
      (id ? "/" + id : "") +
      (params.size ? "?" + params : "")
    );
  }
  private async loadNotes(cursor = "") {
    this.notes = await this.api<Page<Note>>(this.annotations("", cursor));
  }
  private showNotes(audience: "private" | "hunter" | "class", classId = "") {
    if (this.anchor) return;
    void this.run(async () => {
      this.notes = undefined;
      this.audience = audience;
      this.classId = classId;
      this.requestUpdate();
      await this.loadNotes();
    });
  }
  private scopes() {
    if (!cloud || this.anchor) return nothing;
    return html`<div class="scopes">
      <button
        aria-pressed=${this.audience === "private"}
        @click=${() => this.showNotes("private")}
      >
        Only me
      </button>
      <button
        aria-pressed=${this.audience === "hunter"}
        @click=${() => this.showNotes("hunter")}
      >
        Hunter
      </button>
      <form
        @submit=${(event: SubmitEvent) => {
          event.preventDefault();
          const fields = new FormData(event.currentTarget as HTMLFormElement);
          this.showNotes("class", String(fields.get("class")));
        }}
      >
        <input
          aria-label="Class ID"
          name="class"
          placeholder="Class ID"
          pattern="[0-9a-f]{32}"
          required
          autocomplete="off"
        />
        <button>View class notes</button>
      </form>
    </div>`;
  }
  private clearPair() {
    this.matched = undefined;
    this.draft = undefined;
    this.reviewing = undefined;
    if (this.book?.requires_original) {
      this.reader?.close();
      this.paired = false;
      this.requestUpdate();
    }
  }
  private matched?: Hit;
  private draft?: Edit & { subject: string; id: string };
  private async suggest(hit: Hit) {
    const access = await this.api<Access>(
      this.base + "/corrections?access=1&node=" + encodeURIComponent(hit.node),
    );
    if (this.matched !== hit) return;
    const edit = access.edit;
    if (
      !edit ||
      edit.node !== hit.node ||
      edit.source_ordinal !== hit.source_ordinal
    ) {
      this.status = "This match requires full record editing.";
      return;
    }
    this.draft = { ...edit, subject: access.subject, id: uuid() };
  }
  private editor() {
    const hit = this.matched;
    if (!hit) return nothing;
    const draft = this.draft;
    if (!draft)
      return html`<button @click=${() => this.run(() => this.suggest(hit))}>
        Suggest correction
      </button>`;
    return html`<form
      class="reviews"
      @submit=${(event: SubmitEvent) => {
        event.preventDefault();
        const fields = new FormData(event.currentTarget as HTMLFormElement);
        void this.run(async () => {
          if (this.draft !== draft || this.matched !== hit) return;
          const { id, subject, node, before } = draft;
          await this.api(this.base + "/corrections/" + id, "PUT", {
            subject,
            node,
            before,
            text: fields.get("text"),
            reason: fields.get("reason"),
          });
          this.draft = undefined;
          this.status = "Correction submitted for independent review.";
        });
      }}
    >
      <label
        >Corrected text<textarea
          name="text"
          rows="5"
          required
          maxlength="8192"
          .value=${draft.text}
        ></textarea>
      </label>
      <label
        >Reason for correction<textarea
          name="reason"
          required
          maxlength="2048"
        ></textarea>
      </label>
      <button>Submit correction</button>
      <button
        type="button"
        @click=${() => {
          this.draft = undefined;
          this.requestUpdate();
        }}
      >
        Cancel
      </button>
    </form>`;
  }
  private queue?: Page<Correction>;
  private subject = "";
  private reviewing?: Correction;

  private async loadQueue(subject: string, cursor = "") {
    this.clearPair();
    this.queue = undefined;
    this.subject = subject;
    const params = new URLSearchParams({ subject });
    if (cursor) params.set("cursor", cursor);
    this.queue = await this.api<Page<Correction>>(
      this.base + "/corrections?" + params,
    );
  }
  private async inspect(item: Correction) {
    this.clearPair();
    const book = this.book;
    const viewer = this.querySelector<OriginalPages>("quill-original");
    if (
      !item.preview ||
      item.source_ordinal === null ||
      !(await viewer?.displayOrdinal(item.source_ordinal))
    ) {
      this.status = "The original page must load before review.";
      return;
    }
    if (book === this.book && this.queue?.items.includes(item))
      this.reviewing = item;
  }
  private async approve(item: Correction) {
    if (
      item !== this.reviewing ||
      !item.preview ||
      !/^[0-9a-f]{32}$/.test(item.id)
    )
      return;
    await this.api(this.base + "/corrections/" + item.id + "/approve", "POST");
    this.clearPair();
    this.queue = undefined;
    this.status = "Correction approved for the next rebuild.";
  }
  private reviews() {
    const item = this.reviewing;
    const next = this.queue?.next;
    return html`<details class="reviews">
      <summary>Review corrections</summary>
      <button
        @click=${() =>
          this.run(async () => {
            this.clearPair();
            this.queue = undefined;
            const access = await this.api<Access>(
              this.base + "/corrections?access=1",
            );
            if (access.reviewer) await this.loadQueue(access.subject);
            else
              this.status =
                "An active subject reviewer appointment is required.";
          })}
      >
        Load queue
      </button>
      ${this.queue?.items.length === 0
        ? html`<p>No pending corrections on this page.</p>`
        : nothing}
      ${this.queue?.items.map((entry, i) =>
        entry.preview && entry.source_ordinal !== null
          ? html`<button @click=${() => this.run(() => this.inspect(entry))}>
              Review ${i + 1} · page ${entry.source_ordinal + 1}
            </button>`
          : html`<p>Correction ${i + 1} requires full record review.</p>`,
      )}
      ${next
        ? html`<button
            @click=${() => this.run(() => this.loadQueue(this.subject, next))}
          >
            Next corrections
          </button>`
        : nothing}
      ${item?.preview
        ? html`<article>
            <h3>Current text</h3>
            <p dir="auto">${item.preview.current}</p>
            <h3>Proposed text</h3>
            <p dir="auto">${item.preview.proposed}</p>
            <h3>Reason</h3>
            <p dir="auto">${item.reason}</p>
            <button @click=${() => this.run(() => this.approve(item))}>
              Approve correction
            </button>
            <button @click=${() => this.clearPair()}>Close comparison</button>
          </article>`
        : nothing}
    </details>`;
  }
  private async match(hit: Hit) {
    const book = this.book;
    if (!book) return;
    if (!book.requires_original) {
      this.read(hit.node);
      return;
    }
    this.clearPair();
    const viewer = this.querySelector<OriginalPages>("quill-original");
    if (
      hit.source_ordinal == null ||
      !(await viewer?.displayOrdinal(hit.source_ordinal))
    ) {
      this.status = "No verified source page available for this match.";
      this.requestUpdate();
      return;
    }
    if (book !== this.book) return;
    this.paired = true;
    this.matched = hit;
    this.requestUpdate();
    await this.updateComplete;
    if (book === this.book && this.paired) this.read(hit.node);
  }
  private search(event: SubmitEvent) {
    event.preventDefault();
    const fields = new FormData(event.currentTarget as HTMLFormElement);
    void this.run(async () => {
      this.results = [];
      const result = await this.api<{ matches: Hit[] }>(
        this.base + "/search",
        "POST",
        Object.fromEntries(fields),
      );
      this.results = result.matches;
      if (this.results.length) await this.match(this.results[0]!);
      else this.status = "No matching passage in this edition.";
    });
  }
  private capture() {
    if (this.active || !this.notes) return;
    const selection = this.reader?.selection();
    if (!selection) {
      this.status = "Select text within one passage first.";
      this.requestUpdate();
      return;
    }
    this.status = "";
    this.anchor = selection;
    this.requestUpdate();
    void this.updateComplete.then(() =>
      this.querySelector("textarea")?.focus(),
    );
  }
  private save(event: SubmitEvent) {
    event.preventDefault();
    const text = String(
      new FormData(event.currentTarget as HTMLFormElement).get("text"),
    ).trim();
    void this.run(async () => {
      if (!this.anchor) return;
      await this.api(this.annotations(uuid()), "PUT", {
        ...this.anchor,
        text: text || undefined,
      });
      this.anchor = undefined;
      await this.loadNotes();
      this.status =
        this.audience === "private"
          ? "Saved privately."
          : "Shared with " +
            (this.audience === "hunter" ? "Hunter." : "your class.");
    });
  }
  private removeNote(id: string) {
    return this.run(async () => {
      await this.api(this.annotations(id), "DELETE");
      await this.loadNotes();
    });
  }
  private notebook() {
    return html`<aside>
      <h2>
        ${this.audience === "private"
          ? "Private notes"
          : this.audience === "hunter"
            ? "Hunter notes"
            : "Class notes"}
      </h2>
      ${this.audience === "class"
        ? html`<p>Class ${this.classId}</p>`
        : nothing}
      ${this.scopes()}
      ${this.anchor
        ? html`<form @submit=${this.save}>
            <textarea
              name="text"
              aria-label=${this.audience === "private"
                ? "Private note"
                : "Shared note"}
              placeholder="Leave blank for a highlight"
            ></textarea
            ><button>
              ${this.audience === "private"
                ? "Save"
                : this.audience === "hunter"
                  ? "Share with Hunter"
                  : "Share with class"}</button
            ><button
              type="button"
              @click=${() => {
                this.anchor = undefined;
                this.requestUpdate();
              }}
            >
              Cancel
            </button>
          </form>`
        : !this.notes
          ? nothing
          : html`<p>Select a passage to highlight it or add a note.</p>
              <al-button
                variant="outline"
                @mousedown=${(e: Event) => e.preventDefault()}
                @click=${this.capture}
                >Add note</al-button
              >`}
      ${this.notes?.items.map(
        (note) =>
          html`<section>
            <p>${note.text || "Highlight"}</p>
            ${note.node
              ? html`<button @click=${() => this.read(note.node!)}>
                  View passage
                </button>`
              : "Needs review"}${note.mine
              ? html`<button @click=${() => this.removeNote(note.id)}>
                  Delete
                </button>`
              : nothing}
          </section>`,
      )}
      ${this.notes?.next
        ? html`<button
            @click=${() => this.run(() => this.loadNotes(this.notes!.next!))}
          >
            More notes
          </button>`
        : nothing}
      <button @click=${() => this.run(() => this.loadNotes())}>
        Refresh notes
      </button>
    </aside>`;
  }
  private reputation?: {
    subject: string;
    accepted_corrections: number;
    verified_solutions: number;
    confirmed_reports: number;
    useful_votes: number;
    points: number | null;
  };
  private reputationPanel() {
    const record = this.reputation;
    return html`<details class="reviews scopes">
      <summary>My reputation</summary>
      <form
        @submit=${(event: SubmitEvent) => {
          event.preventDefault();
          const subject = String(
            new FormData(event.currentTarget as HTMLFormElement).get("subject"),
          );
          void this.run(async () => {
            this.reputation = undefined;
            const counts = await this.api<
              Omit<NonNullable<Library["reputation"]>, "subject">
            >(
              "/v1/reputation" +
                (subject ? "?subject=" + encodeURIComponent(subject) : ""),
            );
            this.reputation = { ...counts, subject };
          });
        }}
      >
        <label
          >Subject ID (optional)<input
            name="subject"
            pattern="[0-9a-f]{32}"
            placeholder="All subjects"
            autocomplete="off"
        /></label>
        <button>Show contributions</button>
      </form>
      ${record
        ? html`<p>${record.subject || "All subjects"}</p>
            <p>Accepted corrections · ${record.accepted_corrections}</p>
            <p>Verified solutions · ${record.verified_solutions}</p>
            <p>Confirmed reports · ${record.confirmed_reports}</p>
            <p>Useful votes · ${record.useful_votes}</p>
            ${record.points === null
              ? nothing
              : html`<strong>${record.points} points</strong>`} `
        : nothing}
    </details>`;
  }
  private workspace() {
    const book = this.book;
    return html`<main>
      <nav>
        <h2>Library</h2>
        ${this.library!.items.map(
          (item) =>
            html`<button
              aria-current=${item === book}
              @click=${() => this.choose(item)}
            >
              ${item.title}<small>${item.edition}</small>
            </button>`,
        )}
        ${this.library!.next
          ? html`<button @click=${() => this.catalog(this.library!.next!)}>
              Next page →
            </button>`
          : nothing}
        <button @click=${() => this.catalog()}>Refresh library</button>
        ${cloud ? this.reputationPanel() : nothing}
      </nav>
      ${!book
        ? html`<section class="intro">
            <h1>
              ${this.library!.items.length
                ? "Choose a book"
                : "No books on this page"}
            </h1>
          </section>`
        : html` <div class="paper">
              <small>${book.verification}</small>
              <h1>${book.title}</h1>
              ${book.original_available && !book.requires_original
                ? html`<button @click=${this.compare}>
                    ${this.comparing ? "Hide original" : "Compare original"}
                  </button>`
                : nothing}
              <div class="study">
                ${this.comparing
                  ? html`<quill-original
                      @pagechanging=${this.clearPair}
                    ></quill-original>`
                  : nothing}
                <div class="passage">
                  ${cloud && book.requires_original ? this.reviews() : nothing}
                  ${book.requires_original
                    ? html`<p>
                        Use a printed page or problem number to compare a match
                        with its original.
                      </p>`
                    : nothing}
                  <form class="search" @submit=${this.search}>
                    <input
                      name="query"
                      aria-label="Assignment"
                      required
                      placeholder="Page 7 problem 1"
                    /><input
                      name="namespace"
                      aria-label="Namespace"
                      value="body"
                      required
                    /><button>Find</button>
                  </form>
                  ${book.requires_original
                    ? nothing
                    : html`<button @click=${() => this.read()}>
                        From beginning
                      </button>`}
                  ${this.results.map(
                    (node, i) =>
                      html`<button
                        @click=${() => this.run(() => this.match(node))}
                      >
                        Match ${i + 1}
                      </button>`,
                  )}
                  ${cloud && book.requires_original ? this.editor() : nothing}
                  ${!book.requires_original || this.paired
                    ? html`<quill-reader
                        .problemActions=${this.problemActions}
                        .highlights=${this.notes?.items.flatMap(
                          ({ node, start, end }) =>
                            node && start !== null && end !== null
                              ? [{ node, start, end }]
                              : [],
                        )}
                      ></quill-reader>`
                    : nothing}
                </div>
              </div>
            </div>
            ${book.requires_original ? nothing : this.notebook()}`}
    </main>`;
  }
  protected override render() {
    return html`<header>
        <svg width="32" height="36" viewBox="0 0 32 36" aria-hidden="true">
          <path
            fill="#f4ce87"
            d="M3 30L8 9 30 2 24 23 6 32 16 20A4 4 0 1 0 13 18Z"
          /></svg
        >Quill <small>Hunter study library</small>${this.library
          ? html`<button @click=${this.signOut}>Sign out</button>`
          : nothing}
      </header>
      <div role="status">${this.status || (this.active ? "Loading…" : "")}</div>
      ${this.library
        ? this.workspace()
        : cloud
          ? html`<section class="login">
              <small>Hunter membership</small>
              <h1>Open your library</h1>
              <p>Use the Google account linked to your approved membership.</p>
              <al-button ?disabled=${!!this.active} @click=${this.googleLogin}
                >Sign in with Google</al-button
              >
            </section>`
          : html`<form class="login" @submit=${this.login}>
              <small>Local workspace</small>
              <h1>Open your library</h1>
              <label
                >Access key<input
                  name="key"
                  type="password"
                  autocomplete="off"
                  required
              /></label>
              <p>
                Use the key from <code>.quill-local/.token</code> on this
                computer.
              </p>
              <button>Open library →</button>
            </form>`}`;
  }
}
customElements.define("quill-app", Library);
