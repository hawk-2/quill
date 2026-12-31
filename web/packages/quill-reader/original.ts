import { LitElement, html, nothing } from "lit";
import { httpSource } from "@hawk2/quilldoc/http";
import type { RangeSource } from "@hawk2/quilldoc";
import {
  PDFDataRangeTransport,
  GlobalWorkerOptions,
  getDocument,
  type PDFDocumentLoadingTask,
  type PDFDocumentProxy,
  type RenderTask,
} from "pdfjs-dist";

GlobalWorkerOptions.workerSrc = "/pdf.worker.min.mjs";

class Transport extends PDFDataRangeTransport {
  private pending = 0;
  constructor(
    private source: RangeSource,
    initial: Uint8Array,
    private signal: AbortSignal,
    private fail: () => void,
  ) {
    super(Number(source.size), initial, true);
  }
  override requestDataRange(begin: number, end: number) {
    if (this.signal.aborted) return;
    if (++this.pending > 8 || end - begin > 16 * 1024 * 1024) {
      this.fail();
      return;
    }
    void this.source
      .read(BigInt(begin), end - begin)
      .then((bytes) => {
        if (!this.signal.aborted) this.onDataRange(begin, bytes);
      })
      .catch(() => {
        if (!this.signal.aborted) this.fail();
      })
      .finally(() => this.pending--);
  }
}

export class OriginalPages extends LitElement {
  protected override createRenderRoot() {
    return this;
  }
  private abort?: AbortController;
  private task?: PDFDocumentLoadingTask;
  private pdf?: PDFDocumentProxy;
  private drawing?: RenderTask;
  private canvas?: HTMLCanvasElement;
  private page = 0;
  private busy = false;
  private failed = false;

  override disconnectedCallback() {
    this.close();
    super.disconnectedCallback();
  }
  close() {
    this.dispatchEvent(new Event("pagechanging"));
    this.abort?.abort();
    this.drawing?.cancel();
    void this.task?.destroy().catch(() => {
      this.failed = true;
      this.requestUpdate();
    });
    this.task = undefined;
    this.pdf = undefined;
    this.drawing = undefined;
    this.canvas = undefined;
    this.busy = false;
    this.page = 0;
    this.requestUpdate();
  }
  private fail() {
    this.close();
    this.failed = true;
    this.requestUpdate();
  }
  async open(url: string, token: string) {
    this.close();
    this.failed = false;
    this.busy = true;
    const { signal } = (this.abort = new AbortController());
    try {
      const source = await httpSource(url, signal, token);
      if (signal.aborted) return;
      if (source.size > 512n * 1024n * 1024n) throw Error("PDF size limit");
      const initial = await source.read(
        0n,
        Math.min(65536, Number(source.size)),
      );
      if (signal.aborted) return;
      if (new TextDecoder().decode(initial.subarray(0, 5)) !== "%PDF-")
        throw Error("Expected PDF");
      const range = new Transport(source, initial, signal, () => this.fail());
      const task = (this.task = getDocument({
        range,
        rangeChunkSize: 65536,
        disableStream: true,
        disableAutoFetch: true,
        stopAtErrors: true,
        useWasm: false,
        useWorkerFetch: false,
        enableXfa: false,
        maxImageSize: 16000000,
        canvasMaxAreaInBytes: 64000000,
      }));
      task.onPassword = () => {
        if (!signal.aborted) this.fail();
      };
      const pdf = await task.promise;
      if (signal.aborted) return;
      this.pdf = pdf;
      this.busy = false;
      await this.show(1);
    } catch {
      if (!signal.aborted) this.fail();
    }
  }
  async displayOrdinal(ordinal: number) {
    if (!Number.isSafeInteger(ordinal) || ordinal < 0 || !this.pdf || this.busy)
      return false;
    if (this.page !== ordinal + 1) await this.show(ordinal + 1);
    await this.updateComplete;
    return (
      !!this.canvas?.isConnected && !this.busy && this.page === ordinal + 1
    );
  }
  private async show(number: number) {
    const pdf = this.pdf;
    if (
      !pdf ||
      this.busy ||
      !Number.isInteger(number) ||
      number < 1 ||
      number > pdf.numPages
    )
      return;
    this.dispatchEvent(new Event("pagechanging"));
    this.busy = true;
    this.requestUpdate();
    try {
      const page = await pdf.getPage(number);
      if (pdf !== this.pdf) return;
      const view = page.getViewport({ scale: 1 });
      const scale = Math.min(1600 / view.width, 2200 / view.height);
      if (!Number.isFinite(scale) || scale <= 0)
        throw Error("Invalid viewport");
      const viewport = page.getViewport({ scale });
      const canvas = document.createElement("canvas");
      canvas.width = Math.ceil(viewport.width);
      canvas.height = Math.ceil(viewport.height);
      if (
        !canvas.width ||
        !canvas.height ||
        canvas.width > 1601 ||
        canvas.height > 2201
      )
        throw Error("Page size limit");
      canvas.setAttribute("aria-label", "Original PDF page " + number);
      this.drawing = page.render({ canvas, viewport });
      await this.drawing.promise;
      if (pdf !== this.pdf) return;
      page.cleanup();
      this.canvas = canvas;
      this.page = number;
      this.busy = false;
      this.requestUpdate();
    } catch {
      if (pdf === this.pdf) this.fail();
    }
  }
  protected override render() {
    return html`<section aria-label="Original PDF" aria-busy=${this.busy}>
      ${this.failed
        ? html`<p role="alert">Unable to display the original PDF.</p>`
        : nothing}
      ${this.pdf
        ? html`<button
              ?disabled=${this.busy || this.page <= 1}
              @click=${() => this.show(this.page - 1)}
            >
              Previous
            </button>
            Page ${this.page} of ${this.pdf.numPages}
            <button
              ?disabled=${this.busy || this.page >= this.pdf.numPages}
              @click=${() => this.show(this.page + 1)}
            >
              Next
            </button>`
        : nothing}
      ${this.busy ? "Loading original…" : nothing}${this.canvas}
    </section>`;
  }
}
customElements.define("quill-original", OriginalPages);
