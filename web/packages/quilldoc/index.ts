export interface SemanticNode {
  id: string;
  kind: string;
  text: string;
  children: string[];
  label: string | null;
  math: string | null;
  alt: string | null;
}
export interface RangeSource {
  /** All reads must refer to the same immutable object generation. */
  readonly size: bigint;
  read(offset: bigint, length: number): Promise<Uint8Array>;
}

interface Exports extends WebAssembly.Exports {
  memory: WebAssembly.Memory;
  _initialize(): void;
  inputPtr(): number;
  inputCapacity(): number;
  outputPtr(): number;
  validate(length: number): number;
  openHeader(size: bigint): number;
  openDirectory(length: number): number;
  findEntry(id: number): number;
  decode(id: number, length: number): number;
  project(kind: number, length: number): number;
}

const errors = [
  "InvalidFormat",
  "Unsupported",
  "Integrity",
  "ResourceLimit",
  "UnresolvedReference",
  "Io",
  "RevisionChanged",
] as const;

export class QuillDocError extends Error {
  constructor(readonly code: (typeof errors)[number]) {
    super(code);
    this.name = "QuillDocError";
  }
}

function check(status: number) {
  if (status !== 0)
    throw new QuillDocError(errors[status - 1] ?? "InvalidFormat");
}

function put(wasm: Exports, bytes: Uint8Array) {
  if (bytes.length > wasm.inputCapacity())
    throw new QuillDocError("ResourceLimit");
  new Uint8Array(wasm.memory.buffer, wasm.inputPtr(), bytes.length).set(bytes);
}

function output(wasm: Exports, length: number) {
  return new Uint8Array(wasm.memory.buffer, wasm.outputPtr(), length).slice();
}

async function exact(source: RangeSource, offset: bigint, length: number) {
  const bytes = await source.read(offset, length);
  if (bytes.length !== length) throw new QuillDocError("Io");
  return bytes;
}

function view(bytes: Uint8Array) {
  return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

/** Instantiate in a dedicated worker. Each open document owns its WASM memory. */
export class QuillDoc {
  private constructor(
    private readonly wasm: Exports,
    private readonly source: RangeSource,
  ) {}

  static async open(
    module: WebAssembly.Module,
    source: RangeSource,
    expected?: { document: string; revision: string },
  ) {
    const size = source.size;
    if (size < 128n || size > 0xffffffffffffffffn)
      throw new QuillDocError("InvalidFormat");
    const header = await exact(source, 0n, 128);
    const wasm = instantiate(module);
    put(wasm, header);
    check(wasm.openHeader(size));
    if (expected) {
      const ids = Array.from(header.subarray(56, 88), (x) =>
        x.toString(16).padStart(2, "0"),
      ).join("");
      if (
        ids.slice(0, 32) !== expected.document ||
        ids.slice(32) !== expected.revision
      )
        throw new QuillDocError("RevisionChanged");
    }
    const data = view(header);
    const offset = data.getBigUint64(40, true);
    const length = Number(data.getBigUint64(48, true));
    const end = data.getUint32(12, true);
    const padding = (8 - (end % 8)) % 8;
    if (padding && (await exact(source, BigInt(end), padding)).some(Boolean)) {
      throw new QuillDocError("InvalidFormat");
    }
    put(wasm, await exact(source, offset, length));
    check(wasm.openDirectory(length));
    return new QuillDoc(wasm, source);
  }

  private readonly cache = new Map<string, Uint8Array>();
  private cachedBytes = 0;
  private manifest?: { root: string; index: number };

  private async project(
    id: number,
    kind: number,
    prefix: Uint8Array,
    resultSize: number,
  ) {
    const key = kind + "/" + id;
    let bytes = this.cache.get(key);
    if (!bytes) {
      bytes = await this.chunk(id, kind);
      const limit = 8 << 20;
      if (bytes.length <= limit && !this.cache.has(key)) {
        while (
          this.cache.size >= 32 ||
          this.cachedBytes + bytes.length > limit
        ) {
          const oldest = this.cache.keys().next().value!;
          this.cachedBytes -= this.cache.get(oldest)!.length;
          this.cache.delete(oldest);
        }
        this.cache.set(key, bytes);
        this.cachedBytes += bytes.length;
      }
    }
    const wasm = this.wasm;
    if (bytes.length + 64 > wasm.inputCapacity())
      throw new QuillDocError("ResourceLimit");
    const buffer = new Uint8Array(
      wasm.memory.buffer,
      wasm.inputPtr(),
      bytes.length + 64,
    );
    buffer.fill(0, 0, 64);
    buffer.set(prefix);
    buffer.set(bytes, 64);
    check(wasm.project(kind, bytes.length));
    if (kind === 4) {
      const length = view(output(wasm, 4)).getUint32(0, true);
      if (length > (16 << 20) - 4) throw new QuillDocError("ResourceLimit");
      return output(wasm, length + 4).subarray(4);
    }
    return output(wasm, resultSize);
  }

  /** Read a single validated node. Omitting the ID selects the manifest root. */
  async node(id?: string): Promise<SemanticNode> {
    if (!this.manifest) {
      const raw = await this.project(1, 1, new Uint8Array(), 20);
      this.manifest = {
        root: Array.from(raw.subarray(0, 16), (x) =>
          x.toString(16).padStart(2, "0"),
        ).join(""),
        index: view(raw).getUint32(16, true),
      };
    }
    const target = id ?? this.manifest.root;
    if (!/^[0-9a-f]{32}$/.test(target))
      throw new QuillDocError("InvalidFormat");
    const prefix = new Uint8Array(48);
    for (let i = 0; i < 16; i++)
      prefix[i] = parseInt(target.slice(2 * i, 2 * i + 2), 16);
    const descriptor = await this.project(this.manifest.index, 2, prefix, 36);
    prefix.set(descriptor.subarray(4), 16);
    const locator = await this.project(
      view(descriptor).getUint32(0, true),
      3,
      prefix,
      12,
    );
    prefix.set(locator.subarray(4), 16);
    const json = await this.project(
      view(locator).getUint32(0, true),
      4,
      prefix,
      4,
    );
    return {
      id: target,
      ...JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(json)),
    };
  }
  /** Full structural check for small, complete files. No predecessor is assumed. */
  static validate(module: WebAssembly.Module, bytes: Uint8Array) {
    const wasm = instantiate(module);
    put(wasm, bytes);
    check(wasm.validate(bytes.length));
  }

  /** Verified decoded chunk bytes. Semantic content still requires schema checks. */
  async chunk(id: number, kind: number): Promise<Uint8Array> {
    if (!Number.isInteger(id) || id < 1 || id > 0xffffffff)
      throw new QuillDocError("InvalidFormat");
    const wasm = this.wasm;
    check(wasm.findEntry(id));
    const entry = view(output(wasm, 64));
    if (entry.getUint16(4, true) !== kind)
      throw new QuillDocError("UnresolvedReference");
    if (kind < 1 || kind > 6 || entry.getUint8(6) > 1)
      throw new QuillDocError("Unsupported");
    const offset = entry.getBigUint64(8, true);
    const stored = Number(entry.getBigUint64(16, true));
    const length = stored + ((8 - (stored % 8)) % 8);
    const bytes = await exact(this.source, offset, length);
    put(wasm, bytes);
    check(wasm.decode(id, length));
    return output(wasm, Number(entry.getBigUint64(24, true)));
  }
}

// Zig's WASI libc reactor seeds its stack guard at initialization. Expose
// only Web Crypto entropy, without a WASI runtime, filesystem or host I/O.
function instantiate(module: WebAssembly.Module): Exports {
  const instance = new WebAssembly.Instance(module, {
    wasi_snapshot_preview1: {
      random_get(ptr: number, len: number): number {
        const memory = (instance.exports as Exports).memory;
        const dst = new Uint8Array(memory.buffer, ptr >>> 0, len >>> 0);
        for (let i = 0; i < dst.length; i += 65536)
          crypto.getRandomValues(dst.subarray(i, i + 65536));
        return 0;
      },
    },
  });
  const wasm = instance.exports as Exports;
  wasm._initialize();
  return wasm;
}
