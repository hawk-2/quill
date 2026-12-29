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

  static async open(module: WebAssembly.Module, source: RangeSource) {
    const size = source.size;
    if (size < 128n || size > 0xffffffffffffffffn)
      throw new QuillDocError("InvalidFormat");
    const header = await exact(source, 0n, 128);
    const wasm = instantiate(module);
    put(wasm, header);
    check(wasm.openHeader(size));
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
