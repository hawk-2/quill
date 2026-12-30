const std = @import("std");

extern fn probe_xapian() c_int;

test "in-memory posting and missing document exception" {
    try std.testing.expectEqual(0, probe_xapian());
}

test "single-file BM25 snapshot preserves phrase positions and dense row keys" {
    const lexical = @import("lexical");
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    defer a.free(dir);
    const staging = try std.fs.path.joinZ(a, &.{ dir, "build" });
    defer a.free(staging);
    const snapshot = try std.fs.path.joinZ(a, &.{ dir, "lexical.glass" });
    defer a.free(snapshot);
    var builder = try lexical.Builder.init(staging);
    defer builder.deinit();
    try std.testing.expectEqual(1, try builder.add("The natural logarithm of a number"));
    try std.testing.expectEqual(2, try builder.add("A natural approach to a logarithm"));
    try std.testing.expectEqual(3, try builder.add("Geometry"));
    try builder.finish(snapshot);
    try std.testing.expectError(error.ImmutableIndex, builder.add("late"));
    try std.testing.expectError(error.InvalidSnapshot, lexical.Index.open(snapshot, 4));
    var index = try lexical.Index.open(snapshot, 3);
    defer index.deinit();
    var hits: [8]u32 = undefined;
    try std.testing.expectEqualSlices(u32, &.{1}, try index.search("\"natural logarithm\"", &hits));
    try std.testing.expectEqual(2, (try index.search("logarithm", &hits)).len);
    try std.testing.expectEqualSlices(u32, &.{3}, try index.search("geometry", &hits));
}
