// Map canonical UTF-8 byte offsets to DOM UTF-16 offsets. A single pass
// covers both endpoints without allocating a copy of the passage.
export function textRange(
  text: string,
  start: number,
  end: number,
): [number, number] | undefined {
  if (
    !Number.isSafeInteger(start) ||
    !Number.isSafeInteger(end) ||
    start < 0 ||
    end <= start ||
    end - start > 4096 ||
    !text.isWellFormed()
  )
    return;
  let from: number | undefined;
  let bytes = 0;
  for (let index = 0; index < text.length; ) {
    if (bytes === start) from = index;
    if (bytes > start && from === undefined) return;
    const code = text.codePointAt(index)!;
    index += code > 0xffff ? 2 : 1;
    bytes += code < 128 ? 1 : code < 2048 ? 2 : code < 65536 ? 3 : 4;
    if (bytes >= end)
      return bytes === end && from !== undefined ? [from, index] : undefined;
  }
}
