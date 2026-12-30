import { QuillDocError, type RangeSource } from "./index";

const headerSize = 128;

async function request(
  url: string,
  offset: bigint,
  length: number,
  signal?: AbortSignal,
  expected?: { size: bigint; etag: string },
  token?: string,
) {
  const end = offset + BigInt(length) - 1n;
  const headers = new Headers({ Range: `bytes=${offset}-${end}` });
  if (token !== undefined) headers.set("Authorization", "Bearer " + token);
  if (expected) headers.set("If-Match", expected.etag);
  const response = await fetch(url, {
    headers,
    signal,
    redirect: "error",
    cache: "no-store",
  });
  const reader = response.body?.getReader();
  let finished = false;
  try {
    const etag = response.headers.get("ETag");
    if (response.status === 412 || (expected && etag !== expected.etag))
      throw new QuillDocError("RevisionChanged");
    if (
      !reader ||
      response.status !== 206 ||
      !etag ||
      !/^"[\x21\x23-\x7e\x80-\xff]*"$/.test(etag)
    )
      throw new QuillDocError("Io");
    const encoding = response.headers.get("Content-Encoding");
    const count = response.headers.get("Content-Length");
    const range = /^bytes (\d{1,20})-(\d{1,20})\/(\d{1,20})$/.exec(
      response.headers.get("Content-Range") ?? "",
    );
    if (
      (encoding && encoding.toLowerCase() !== "identity") ||
      (count !== null && count !== String(length)) ||
      !range ||
      BigInt(range[1]!) !== offset ||
      BigInt(range[2]!) !== end
    )
      throw new QuillDocError("Io");
    const size = BigInt(range[3]!);
    if (size <= end || size > 0xffffffffffffffffn)
      throw new QuillDocError("Io");
    if (expected && size !== expected.size)
      throw new QuillDocError("RevisionChanged");
    const bytes = new Uint8Array(length);
    let used = 0;
    for (;;) {
      const part = await reader.read();
      if (part.done) break;
      if (part.value.length > length - used) throw new QuillDocError("Io");
      bytes.set(part.value, used);
      used += part.value.length;
    }
    finished = true;
    if (used !== length) throw new QuillDocError("Io");
    return { bytes, size, etag };
  } finally {
    if (!finished) await reader?.cancel();
    reader?.releaseLock();
  }
}

/** Explicit application URL only. Never resolve a document's source metadata. */
export async function httpSource(
  url: string,
  signal?: AbortSignal,
  token?: string,
): Promise<RangeSource> {
  if (token !== undefined) {
    const target = new URL(url);
    if (
      target.protocol !== "https:" &&
      !(
        target.protocol === "http:" &&
        ["127.0.0.1", "localhost", "[::1]"].includes(target.hostname)
      )
    )
      throw new QuillDocError("Io");
    url = target.href;
  }
  const first = await request(url, 0n, headerSize, signal, undefined, token);
  return {
    size: first.size,
    async read(offset, length) {
      if (
        !Number.isSafeInteger(length) ||
        length < 1 ||
        length > (16 << 20) + (64 << 10) ||
        offset < 0n ||
        offset + BigInt(length) > first.size
      )
        throw new QuillDocError("Io");
      if (offset === 0n && length === headerSize) return first.bytes.slice();
      return (await request(url, offset, length, signal, first, token)).bytes;
    },
  };
}
