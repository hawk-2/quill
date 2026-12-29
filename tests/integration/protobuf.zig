const std = @import("std");
const Artifact = @import("quill_proto").DocumentArtifact;

test "Zig reads and reproduces protoc wire bytes without losing u64 precision" {
    const bytes = @embedFile("artifact.pb");
    var reader = std.Io.Reader.fixed(bytes);
    var artifact = try Artifact.decode(&reader, std.testing.allocator);
    defer artifact.deinit(std.testing.allocator);
    try std.testing.expectEqual(9007199254740993, artifact.generation);
    try std.testing.expectEqualStrings("book.quilldoc", artifact.object_name);
    var out: [64]u8 = undefined;
    var writer = std.Io.Writer.fixed(&out);
    try artifact.encode(&writer, std.testing.allocator);
    try std.testing.expectEqualSlices(u8, bytes, writer.buffered());
}
