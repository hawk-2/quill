import { textRange } from "./offsets";
import { LitElement, html, nothing } from "lit";
import { ref } from "lit/directives/ref.js";
import katex from "katex";
import type { SemanticNode } from "@hawk2/quilldoc";
import type { Request, Reply } from "@hawk2/quilldoc/worker";

export interface SelectionAnchor {
  node: string;
  start: number;
  end: number;
}
export interface ReaderSource {
  document: string;
  revision: string;
  singleNode?: boolean;
  url: string;
  token?: string;
  worker: string;
  wasm: string;
}

class Session {
  private worker: Worker;
  private reject?: (err: Error) => void;
  private closed = false;
  constructor(url: string) {
    this.worker = new Worker(url, { type: "module" });
  }
  send(message: Request) {
    if (this.closed || this.reject) throw Error("Reader unavailable");
    return new Promise<Extract<Reply, { ok: true }>>((resolve, reject) => {
      this.reject = reject;
      this.worker.onmessage = ({ data }: MessageEvent<Reply>) => {
        this.reject = undefined;
        if (data.ok) resolve(data);
        else reject(Error(data.code));
      };
      this.worker.onerror = () => this.close();
      this.worker.postMessage(message);
    });
  }
  close() {
    this.closed = true;
    this.worker.terminate();
    this.reject?.(Error("Closed"));
    this.reject = undefined;
  }
}

/** No application identity or catalog dependency. Only open approved sources. */
export class QuillReader extends LitElement {
  static override properties = {
    problemActions: { attribute: false },
    highlights: { attribute: false },
  };
  declare problemActions?: (node: string) => unknown;
  declare highlights?: readonly SelectionAnchor[];
  private marked: Range[] = [];
  private clearHighlights() {
    const group = globalThis.CSS?.highlights?.get("quill-passage");
    if (group) {
      for (const range of this.marked) group.delete(range);
      if (!group.size) CSS.highlights.delete("quill-passage");
    }
    this.marked = [];
  }
  protected override updated() {
    this.clearHighlights();
    if (
      !this.isConnected ||
      !this.highlights?.length ||
      !globalThis.CSS?.highlights
    )
      return;
    const spans = new Map(
      Array.from(
        this.querySelectorAll<HTMLElement>("span[data-node]"),
        (span) => [span.dataset.node, span],
      ),
    );
    const group = CSS.highlights.get("quill-passage") ?? new Highlight();
    for (const anchor of this.highlights.slice(0, 128)) {
      const span = spans.get(anchor.node);
      if (!span) continue;
      const text = Array.from(span.childNodes).find(
        (child) => child.nodeType === Node.TEXT_NODE,
      );
      if (!text) continue;
      const offsets = textRange(text.textContent!, anchor.start, anchor.end);
      if (!offsets) continue;
      const range = this.ownerDocument.createRange();
      range.setStart(text, offsets[0]);
      range.setEnd(text, offsets[1]);
      group.add(range);
      this.marked.push(range);
    }
    if (this.marked.length) CSS.highlights.set("quill-passage", group);
  }
  protected override createRenderRoot() {
    return this;
  }
  private session?: Session;
  private pending: (string | undefined)[] = [];
  private seen = new Set<string>();
  private nodes: SemanticNode[] = [];
  private busy = false;
  private error = "";
  private encode = new TextEncoder();
  private abort?: AbortController;

  override disconnectedCallback() {
    this.close();
    super.disconnectedCallback();
  }
  close() {
    this.clearHighlights();
    this.abort?.abort();
    this.session?.close();
    this.session = undefined;
    this.nodes = [];
    this.pending = [];
    this.seen.clear();
    this.error = "";
    this.busy = false;
    this.requestUpdate();
  }

  async open(source: ReaderSource, focus?: string) {
    this.close();
    const session = (this.session = new Session(source.worker));
    this.abort = new AbortController();
    this.busy = true;
    this.requestUpdate();
    try {
      const response = await fetch(source.wasm, {
        signal: this.abort.signal,
        redirect: "error",
      });
      if (!response.ok) throw Error("Decoder unavailable");
      await session.send({
        op: "open",
        wasm: await response.arrayBuffer(),
        url: source.url,
        token: source.token,
        expected: { document: source.document, revision: source.revision },
      });
      if (this.session !== session) return;
      this.pending = [focus];
      this.busy = false;
      await this.more(source.singleNode);
    } catch {
      if (this.session === session) this.fail();
    }
  }
  private fail() {
    this.close();
    this.error =
      "Unable to verify this revision. Reopen the document to try again.";
    this.requestUpdate();
  }
  private async more(singleNode = false) {
    const session = this.session;
    if (!session || this.busy) return;
    this.busy = true;
    this.requestUpdate();
    try {
      const nodes: SemanticNode[] = [];
      let bytes = 0;
      while (this.pending.length && nodes.length < 36 && bytes < 262144) {
        const { node } = await session.send({
          op: "node",
          id: this.pending.pop(),
        });
        if (this.session !== session) return;
        if (
          !node ||
          this.seen.has(node.id) ||
          this.seen.size >= 65536 ||
          node.children.length + this.pending.length > 32768
        )
          throw Error("Tree limit");
        this.seen.add(node.id);
        if (!singleNode)
          for (let i = node.children.length - 1; i >= 0; i--)
            this.pending.push(node.children[i]!);
        bytes +=
          this.encode.encode(node.text).length + (node.math?.length ?? 0);
        nodes.push(node);
      }
      this.nodes = nodes;
      this.busy = false;
      this.requestUpdate();
    } catch {
      if (this.session === session) this.fail();
    }
  }

  /** A browser Range uses UTF-16 code units. QuillDoc uses UTF-8 bytes. */
  selection(): SelectionAnchor | undefined {
    const selection = this.ownerDocument.getSelection();
    if (!selection || selection.rangeCount !== 1 || selection.isCollapsed)
      return;
    const range = selection.getRangeAt(0);
    if (
      range.startContainer !== range.endContainer ||
      range.startContainer.nodeType !== Node.TEXT_NODE
    )
      return;
    const text = range.startContainer.textContent!;
    const span = range.startContainer.parentElement;
    const node = span?.dataset.node;
    if (!span || !node || !this.contains(span)) return;
    const from = text.slice(0, range.startOffset);
    const selected = text.slice(range.startOffset, range.endOffset);
    if (!from.isWellFormed() || !selected.isWellFormed()) return;
    const start = this.encode.encode(from).length;
    const length = this.encode.encode(selected).length;
    if (!length || length > 4096) return;
    return { node, start, end: start + length };
  }

  private row(node: SemanticNode) {
    const text = html`<span data-node=${node.id}>${node.text}</span>`;
    if (node.math) {
      const source = node.math;
      return html`<div
        class="formula"
        ${ref((el) => {
          if (!el) return;
          try {
            if (source.length > 8192) throw Error("Formula too long");
            katex.render(source, el as HTMLElement, {
              displayMode: node.kind === "display_equation",
              throwOnError: true,
              trust: false,
              strict: "error",
              maxSize: 12,
              maxExpand: 500,
              output: "htmlAndMathml",
            });
          } catch {
            el.textContent = source;
          }
        })}
      ></div>`;
    }
    switch (node.kind) {
      case "page_boundary":
        return html`<div class="folio">Page ${node.label}</div>`;
      case "chapter":
      case "heading":
        return html`<h2>${text}</h2>`;
      case "shared_instructions":
        return html`<p class="instruction">${text}</p>`;
      case "problem":
      case "subproblem":
        return html`<p class=${node.kind}><b>${node.label}</b> ${text}</p>
          ${node.kind === "problem" ? this.problemActions?.(node.id) : nothing}`;
      case "quotation":
        return html`<blockquote>${text}</blockquote>`;
      case "diagram":
      case "figure":
      case "image":
        return html`<figure>
          <figcaption>${node.alt || "Figure"}</figcaption>
          ${text}
        </figure>`;
      default:
        return node.text ? html`<p>${text}</p>` : nothing;
    }
  }
  protected override render() {
    return html`<article aria-busy=${this.busy}>
      ${this.nodes.map((n) => this.row(n))}
      ${this.error ? html`<p role="alert">${this.error}</p>` : nothing}
      ${this.busy
        ? html`<p role="status">Reading…</p>`
        : this.pending.length
          ? html`<button @click=${() => this.more()}>Continue reading</button>`
          : nothing}
    </article>`;
  }
}
customElements.define("quill-reader", QuillReader);
export { OriginalPages } from "./original";
