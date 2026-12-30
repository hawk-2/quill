import { blake3 } from "@noble/hashes/blake3";

const join = Buffer.concat;
const hash = (b: Buffer) => Buffer.from(blake3(b));
function le(value: number, width = 4) {
  const b = Buffer.alloc(width);
  if (width === 8) b.writeBigUInt64LE(BigInt(value));
  else b.writeUIntLE(value, 0, width);
  return b;
}
const id = (n: number) =>
  Buffer.from(
    "019000000000700080000000000000" + n.toString(16).padStart(2, "0"),
    "hex",
  );
const root = id(3);
const hex = (s: string) => Buffer.from(s, "hex");
const indexHeader = (kind: number, n: number) =>
  join([le(kind, 2), le(1, 2), le(n)]);
const page = (kind: number, key: Buffer, value: Buffer) =>
  join([
    indexHeader(kind, 1),
    le(24),
    le(key.length),
    le(24 + key.length),
    le(value.length),
    key,
    value,
  ]);
const record = join([le(29), le(1, 2), le(1, 2), root, hex("a201800260")]);
// All 14 manifest fields. Synthetic title Q and an empty source registry.
const manifest = join([
  hex("ae0150"),
  id(1),
  hex("0250"),
  id(2),
  hex("036151048005600663756e640750"),
  root,
  hex("08a80102020303040405050606070708080909800a600bf60c800d600e60"),
]);
const chunks = [manifest];
for (let k = 1; k <= 8; k++) {
  const key = k === 1 ? root : k === 8 ? le(0, 8) : null;
  chunks.push(
    key
      ? join([indexHeader(k, 1), le(k === 1 ? 10 : 11), le(key.length), key])
      : indexHeader(k, 0),
  );
}
chunks.push(
  page(1, root, join([le(12), le(0), le(29)])),
  page(8, le(0, 8), root),
  record,
);
await fixture("minimal", chunks);

function literary(fault: string) {
  const child = fault === "cycle" ? root : fault === "missing" ? id(9) : id(4);
  const verse = Buffer.from("雪 falls");
  function node(n: number, kind: number, payload: Buffer) {
    return join([
      le(24 + payload.length),
      le(kind, 2),
      le(1, 2),
      id(n),
      payload,
    ]);
  }
  const doc = node(3, 1, join([hex("a2018150"), child, hex("0260")]));
  const chapter = node(4, 3, join([hex("a2018150"), id(5), hex("0260")]));
  const line = node(
    fault === "duplicate" ? 4 : 5,
    10,
    join([hex("a201800269"), verse]),
  );
  const path = Buffer.from("chapter/line");
  const passage = (segment: number) =>
    join([le(path.length), path, le(segment)]);
  const span = (start: number, end: number) =>
    join([le(1), id(5), le(start), le(end)]);
  const entries: [number, Buffer, Buffer][] = [
    [1, root, join([le(20), le(0), le(doc.length)])],
    [1, id(4), join([le(20), le(doc.length), le(chapter.length)])],
    [
      1,
      id(5),
      join([le(20), le(doc.length + chapter.length), le(line.length)]),
    ],
    [4, join([root, le(0)]), child],
    [4, join([id(4), le(0)]), id(5)],
    [5, passage(0), span(0, fault === "utf8" ? 1 : 3)],
    [5, passage(fault === "segment" ? 2 : 1), span(3, verse.length)],
    [8, le(0, 8), root],
    [8, le(1, 8), child],
    [8, le(2, 8), id(5)],
  ];
  const roots: Buffer[] = [];
  for (let k = 1; k <= 8; k++) {
    const descriptors = entries.flatMap(([kind, key], i) =>
      kind === k ? [join([le(i + 10), le(key.length), key])] : [],
    );
    roots.push(join([indexHeader(k, descriptors.length), ...descriptors]));
  }
  return [
    manifest,
    ...roots,
    ...entries.map(([kind, key, value]) => page(kind, key, value)),
    join([doc, chapter, line]),
  ];
}
for (const name of [
  "literary",
  "cycle",
  "missing",
  "duplicate",
  "utf8",
  "segment",
])
  await fixture(name, literary(name));

async function fixture(
  name: string,
  chunks: Buffer[],
  extra: number[] = [],
  revision = 2,
) {
  const body: Buffer[] = [],
    directory: Buffer[] = [];
  let offset = 128;
  chunks.forEach((chunk, i) => {
    const kind =
      i === 0
        ? 1
        : i < 9
          ? 2
          : i < chunks.length - 1 - extra.length
            ? 3
            : (extra[i - (chunks.length - extra.length)] ?? 4);
    const codec = name === "compressed" && kind >= 4 ? 1 : 0;
    const stored = codec ? Bun.zstdCompressSync(chunk, { level: 6 }) : chunk;
    directory.push(
      join([
        le(i + 1),
        le(kind, 2),
        le(codec, 2),
        le(offset, 8),
        le(stored.length, 8),
        le(chunk.length, 8),
        hash(stored),
      ]),
    );
    const pad = Buffer.alloc((8 - (stored.length % 8)) % 8);
    body.push(stored, pad);
    offset += stored.length + pad.length;
  });
  const dir = join(directory);
  const file = join([
    Buffer.from("QUILLDOC"),
    le(1),
    le(128),
    Buffer.alloc(16),
    le(offset + dir.length, 8),
    le(offset, 8),
    le(dir.length, 8),
    id(1),
    id(revision),
    hash(dir),
    le(0, 8),
    ...body,
    dir,
  ]);
  const path = import.meta.dir + "/" + name + ".quilldoc";
  if (process.argv.includes("--write")) await Bun.write(path, file);
  else if (!file.equals(Buffer.from(await Bun.file(path).arrayBuffer())))
    throw Error("Golden fixture mismatch");
  console.log(name, hash(file).toString("hex"));
}

// This fixture subset only needs CBOR arguments below 256 and unsigned map keys.
type Value = number | string | null | Buffer | Value[] | Map<number, Value>;
function cbor(value: Value): Buffer {
  function head(major: number, n: number) {
    if (n < 0 || n >= 256) throw Error("fixture argument out of range");
    return Buffer.from(n < 24 ? [major * 32 + n] : [major * 32 + 24, n]);
  }
  if (value === null) return hex("f6");
  if (typeof value === "number") return head(0, value);
  if (value instanceof Map)
    return join([
      head(5, value.size),
      ...[...value].flatMap(([k, v]) => [cbor(k), cbor(v)]),
    ]);
  if (Array.isArray(value))
    return join([head(4, value.length), ...value.map(cbor)]);
  const bytes = Buffer.from(value);
  return join([head(typeof value === "string" ? 3 : 2, bytes.length), bytes]);
}
const fields = (...values: Value[]) =>
  new Map<number, Value>(values.map((v, i) => [i + 1, v]));
const str = (s: string) => join([le(Buffer.byteLength(s)), Buffer.from(s)]);
const list = (...items: Buffer[]) => join([le(items.length), ...items]);
const span = (n: number, start = 0, end = 0xffffffff) =>
  join([id(n), le(start), le(end)]);
type NodeSpec = [number, number, number[], string, ...[number, Value][]];

async function textbook(name: string, previous = false) {
  const asset = Buffer.from("synthetic inert asset");
  const digest = hash(asset);
  const nodes: NodeSpec[] = [
    [3, 1, [4, 5, 6, 9, 10, 11], ""],
    [4, 29, [], "", [16, "body"], [17, "7"], [18, 0]],
    [5, 19, [], "Explain."],
    [6, 17, [7, 8], "Show why", [3, "1"], [16, [id(5)]]],
    [7, 18, [], "A", [3, "a"]],
    [8, 18, [], "B", [3, "b"]],
    [9, 29, [], "", [16, "body"], [17, "7"], [18, 1]],
    [
      10,
      20,
      [],
      "",
      [16, digest],
      [17, "application/octet-stream"],
      [18, "Test"],
    ],
    [11, 23, [12, 14], "", [16, 2]],
    [12, 24, [13, 15], ""],
    [13, 25, [], "x", [16, 1], [17, name === "grid" ? 3 : 2]],
    [15, 25, [], "y", [16, 1], [17, 1]],
    [14, 24, [16], ""],
    [16, 25, [], "z", [16, 1], [17, 1]],
  ];
  if (previous) {
    nodes.splice(4, 2, [17, 18, [], "AB", [3, "ab"]]);
    nodes.find(([n]) => n === 6)![2] = [17];
    nodes[0]![2].push(18, 19, 20);
    nodes.push(
      [18, 8, [], "start"],
      [19, 8, [], "end"],
      [20, 8, [], "deleted"],
    );
  } else {
    nodes[0]![2].push(21);
    if (name === "row")
      nodes.push([21, 24, [22], ""], [22, 8, [], "bad child"]);
    else if (name === "scope") nodes.push([21, 1, [], ""]);
    else nodes.push([21, 8, [], "start end"]);
  }
  if (name === "exercise") {
    const rootChildren = nodes[0]![2];
    rootChildren.splice(rootChildren.indexOf(10), 1);
    nodes.find(([id]) => id === 6)![2].push(10);
    const figure = nodes.splice(
      nodes.findIndex(([id]) => id === 10),
      1,
    )[0]!;
    nodes.splice(
      nodes.findIndex(([id]) => id === 9),
      0,
      figure,
    );
  }
  const records: Buffer[] = [];
  const entries: [number, Buffer, Buffer][] = [];
  let offset = 0;
  // Place the data after all one-record pages.
  const pageCount = nodes.length * 3 - 1 + 5;
  const data = 10 + pageCount;
  nodes.forEach(([n, type, children, text, ...extra], ordinal) => {
    const payload = fields(children.map(id), text);
    for (const [k, v] of extra) payload.set(k, v);
    const bytes = cbor(payload);
    const record = join([
      le(24 + bytes.length),
      le(type, 2),
      le(1, 2),
      id(n),
      bytes,
    ]);
    entries.push([1, id(n), join([le(data), le(offset), le(record.length)])]);
    children.forEach((v, i) => entries.push([4, join([id(n), le(i)]), id(v)]));
    entries.push([8, le(ordinal, 8), id(n)]);
    records.push(record);
    offset += record.length;
  });
  entries.push(
    [
      2,
      join([str("body"), str("7"), le(0)]),
      list(span(4), span(6, 0, 4), span(9), span(6, 4, 8)),
    ],
    [3, join([id(name === "scope" ? 21 : 4), str("1"), le(0)]), list(id(6))],
    [6, join([digest, le(0)]), list(le(data + 1))],
    [6, join([digest, le(1)]), list(le(data + 2))],
    [
      7,
      join([id(6), le(0)]),
      list(join([le(name === "source" ? 2 : 1), le(0), le(0), le(0), le(2)])),
    ],
  );
  if (entries.length !== pageCount) throw Error("wrong page count");
  // Every integer component in these fixture keys fits the low byte.
  entries.sort(([a, k], [b, l]) => a - b || k.compare(l));
  const roots = Array.from({ length: 8 }, (_, i) => {
    const desc = entries.flatMap(([kind, key], j) =>
      kind === i + 1 ? [join([le(j + 10), le(key.length), key])] : [],
    );
    return join([indexHeader(i + 1, desc.length), ...desc]);
  });
  const revision = previous ? 22 : 23;
  const source = fields(
    1,
    "text/plain",
    hash(Buffer.from("synthetic original")),
    "fixture",
    null,
  );
  const meta = fields(
    id(1),
    id(revision),
    "Exercise",
    [],
    "",
    "en",
    root,
    fields(2, 3, 4, 5, 6, 7, 8, 9),
    [source],
    "Synthetic",
    previous ? null : id(22),
    previous ? [] : [data + 3],
    "",
    "",
  );
  const maps = [
    fields(id(17), [id(7), id(8)], 2),
    fields(id(18), [id(21)], 3),
    fields(id(19), [id(21)], 3),
    fields(id(20), [], 4),
  ];
  const tail: Buffer[] = [
    asset.subarray(0, 8),
    name === "asset" ? Buffer.from("wrong") : asset.subarray(8),
  ];
  if (!previous) tail.push(cbor(maps));
  await fixture(
    name,
    [
      cbor(meta),
      ...roots,
      ...entries.map(([kind, k, v]) => page(kind, k, v)),
      join(records),
      ...tail,
    ],
    previous ? [5, 5] : [5, 5, 6],
    revision,
  );
}
await textbook("previous", true);
for (const name of [
  "textbook",
  "compressed",
  "exercise",
  "asset",
  "source",
  "grid",
  "row",
  "scope",
])
  await textbook(name);
