import { QuillDoc, QuillDocError } from "./index";
import { httpSource } from "./http";

export type Request =
  | { op: "open"; wasm: ArrayBuffer; url: string; token?: string }
  | { op: "chunk"; id: number; kind: number }
  | { op: "close" };

export type Reply =
  | { ok: true; bytes?: Uint8Array }
  | { ok: false; code: QuillDocError["code"] | "Busy" | "Closed" };

const worker = globalThis as unknown as {
  onmessage: (event: MessageEvent<Request>) => void;
  postMessage: (reply: Reply, transfer?: Transferable[]) => void;
};

let current: QuillDoc | undefined;
let active: AbortController | undefined;
let busy = false;

async function execute(request: Request) {
  if (busy) {
    worker.postMessage({ ok: false, code: "Busy" });
    return;
  }
  busy = true;
  try {
    switch (request.op) {
      case "open": {
        active?.abort();
        current = undefined;
        active = new AbortController();
        const module = await WebAssembly.compile(request.wasm);
        const source = await httpSource(
          request.url,
          active.signal,
          request.token,
        );
        current = await QuillDoc.open(module, source);
        worker.postMessage({ ok: true });
        break;
      }
      case "chunk": {
        if (!current) {
          worker.postMessage({ ok: false, code: "Closed" });
          break;
        }
        const bytes = await current.chunk(request.id, request.kind);
        worker.postMessage({ ok: true, bytes }, [bytes.buffer]);
        break;
      }
      case "close":
        active?.abort();
        active = undefined;
        current = undefined;
        worker.postMessage({ ok: true });
        break;
      default:
        throw new QuillDocError("InvalidFormat");
    }
  } catch (error) {
    const code = error instanceof QuillDocError ? error.code : "Io";
    if (code === "RevisionChanged") {
      active?.abort();
      current = undefined;
    }
    worker.postMessage({ ok: false, code });
  } finally {
    busy = false;
  }
}

worker.onmessage = ({ data }) => void execute(data);
