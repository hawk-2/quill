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
  Buffer.from("0190000000007000800000000000000" + n, "hex");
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
const body: Buffer[] = [],
  directory: Buffer[] = [];
let offset = 128;
chunks.forEach((chunk, i) => {
  const kind = i === 0 ? 1 : i < 9 ? 2 : i < 11 ? 3 : 4;
  directory.push(
    join([
      le(i + 1),
      le(kind),
      le(offset, 8),
      le(chunk.length, 8),
      le(chunk.length, 8),
      hash(chunk),
    ]),
  );
  const pad = Buffer.alloc((8 - (chunk.length % 8)) % 8);
  body.push(chunk, pad);
  offset += chunk.length + pad.length;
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
  id(2),
  hash(dir),
  le(0, 8),
  ...body,
  dir,
]);
const path = import.meta.dir + "/minimal.quilldoc";
if (process.argv.includes("--write")) await Bun.write(path, file);
else if (!file.equals(Buffer.from(await Bun.file(path).arrayBuffer())))
  throw Error("Golden fixture mismatch");
console.log(hash(file).toString("hex"));
