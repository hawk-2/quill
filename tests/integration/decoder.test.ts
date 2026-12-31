import { expect, test } from "bun:test";
import { QuillDoc, QuillDocError } from "../../web/packages/quilldoc";
import { httpSource } from "../../web/packages/quilldoc/http";
import type {
  Request as DecoderRequest,
  Reply,
} from "../../web/packages/quilldoc/worker";

const moduleBytes = await Bun.file("zig-out/bin/quilldoc.wasm").arrayBuffer();
const decoder = await WebAssembly.compile(moduleBytes);
const fixtures = "tests/conformance/";
const textbook = await Bun.file(fixtures + "compressed.quilldoc").bytes();

test("native and scalar WASM validation agree on every conformance fixture", async () => {
  expect(WebAssembly.Module.imports(decoder)).toEqual([
    { module: "wasi_snapshot_preview1", name: "random_get", kind: "function" },
  ]);
  const files = Array.from(new Bun.Glob("*.quilldoc").scanSync(fixtures));
  expect(files.length).toBeGreaterThanOrEqual(16);
  for (const name of files) {
    const path = fixtures + name;
    const native = Bun.spawnSync(["zig-out/bin/quilldoc", "validate", path]);
    const expected =
      native.exitCode === 0
        ? "valid"
        : native.stderr
            .toString()
            .trim()
            .replace(/^quilldoc: /, "");
    let actual = "valid";
    try {
      QuillDoc.validate(decoder, await Bun.file(path).bytes());
    } catch (error) {
      if (!(error instanceof QuillDocError)) throw error;
      actual = error.code;
    }
    expect({ name, result: actual }).toEqual({ name, result: expected });
  }
}, 30000);

test("HTTP ranges keep one strong validator and WASM verifies compressed bytes", async () => {
  const ranges: string[] = [];
  let mode = "normal";
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch(req) {
      const range = req.headers.get("Range") ?? "";
      ranges.push(range);
      const match = /^bytes=(\d+)-(\d+)$/.exec(range);
      if (!match) return new Response(null, { status: 416 });
      const start = Number(match[1]);
      const end = Number(match[2]);
      if (start !== 0 && req.headers.get("If-Match") !== '"rev1"')
        return new Response(null, { status: 412 });
      const bytes = textbook.slice(start, end + 1);
      if (mode === "corrupt") bytes[0] = bytes[0]! ^ 1;
      return new Response(mode === "oversized" ? textbook : bytes, {
        status: mode === "full" ? 200 : 206,
        headers: {
          ETag:
            mode === "changed"
              ? '"rev2"'
              : mode === "weak"
                ? 'W/"rev1"'
                : '"rev1"',
          "Content-Range": `bytes ${mode === "offset" ? start + 1 : start}-${end}/${textbook.length}`,
        },
      });
    },
  });
  try {
    const url = server.url.href;
    const source = await httpSource(url);
    const book = await QuillDoc.open(decoder, source);
    expect(ranges).toEqual(["bytes=0-127", "bytes=4920-8887"]);
    const first = await book.chunk(60, 5);
    const second = await book.chunk(61, 5);
    expect(
      new TextDecoder().decode(new Uint8Array([...first, ...second])),
    ).toBe("synthetic inert asset");
    for (const fault of ["changed", "corrupt", "full", "oversized", "offset"]) {
      mode = fault;
      const code =
        fault === "changed"
          ? "RevisionChanged"
          : fault === "corrupt"
            ? "Integrity"
            : "Io";
      await expect(book.chunk(60, 5)).rejects.toThrow(code);
    }
    mode = "normal";
    const worker = new Worker(
      new URL("../../web/packages/quilldoc/worker.ts", import.meta.url).href,
    );
    function send(message: DecoderRequest) {
      return new Promise<Reply>((resolve, reject) => {
        worker.onmessage = (event: MessageEvent<Reply>) => resolve(event.data);
        worker.onerror = reject;
        worker.postMessage(message);
      });
    }
    try {
      expect(await send({ op: "open", wasm: moduleBytes, url })).toEqual({
        ok: true,
      });
      const root = await send({ op: "node" });
      expect(root.ok && root.node?.kind).toBe("document");
      const result = await send({ op: "chunk", id: 60, kind: 5 });
      expect(result.ok && result.bytes).toEqual(first);
      mode = "changed";
      expect(await send({ op: "chunk", id: 61, kind: 5 })).toEqual({
        ok: false,
        code: "RevisionChanged",
      });
      expect(await send({ op: "chunk", id: 60, kind: 5 })).toEqual({
        ok: false,
        code: "Closed",
      });
      expect(await send({ op: "close" })).toEqual({ ok: true });
    } finally {
      worker.terminate();
    }
    mode = "weak";
    await expect(httpSource(url)).rejects.toThrow("Io");
  } finally {
    server.stop(true);
  }
});

test("WASM follows paged node references and reuses verified chunks", async () => {
  let reads = 0;
  const book = await QuillDoc.open(decoder, {
    size: BigInt(textbook.length),
    async read(offset, length) {
      reads++;
      return textbook.slice(Number(offset), Number(offset) + length);
    },
  });
  const root = await book.node();
  expect(root.kind).toBe("document");
  expect(root.children[2]).toBe("01900000000070008000000000000006");
  const problem = await book.node(root.children[2]);
  expect(problem).toMatchObject({
    kind: "problem",
    label: "1",
    text: "Show why",
  });
  expect((await book.node(problem.children[1])).text).toBe("B");
  const before = reads;
  expect(await book.node(problem.id)).toEqual(problem);
  expect(reads).toBe(before);
  await expect(
    book.node("019000000000700080000000000000ff"),
  ).rejects.toMatchObject({ code: "UnresolvedReference" });
});
