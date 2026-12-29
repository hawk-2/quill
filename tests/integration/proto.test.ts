import { expect, test } from "bun:test";
import { $ } from "bun";

test("worker artifact fields survive protobuf wire encoding", async () => {
  const artifact =
    'generation: 9007199254740993\nobject_name: "book.quilldoc"\n';
  const descriptor = "zig-out/proto/quill.pb";
  const bytes =
    await $`echo ${artifact} | protoc --descriptor_set_in=${descriptor} --encode=quill.v1.DocumentArtifact`.arrayBuffer();
  const expected = await Bun.file(
    import.meta.dir + "/artifact.pb",
  ).arrayBuffer();
  expect(new Uint8Array(bytes)).toEqual(new Uint8Array(expected));
  const result =
    await $`protoc --descriptor_set_in=${descriptor} --decode=quill.v1.DocumentArtifact < ${new Uint8Array(bytes)}`.text();
  expect(result).toBe(
    'object_name: "book.quilldoc"\ngeneration: 9007199254740993\n',
  );
});
