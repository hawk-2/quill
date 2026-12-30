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

test "hybrid candidates are bound to an authorized immutable revision" {
    const s = @import("shard");
    const q = @import("quilldoc");
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    defer a.free(dir);
    const staging = try std.fs.path.joinZ(a, &.{ dir, "build" });
    defer a.free(staging);
    const snapshot = try std.fs.path.joinZ(a, &.{ dir, "lexical.glass" });
    defer a.free(snapshot);
    const vectors = try std.fs.path.joinZ(a, &.{ dir, "vectors" });
    defer a.free(vectors);
    const manifest = try std.fs.path.joinZ(a, &.{ dir, "manifest.pb" });
    defer a.free(manifest);
    const paths = s.Paths{ .postings = snapshot, .vectors = vectors, .manifest = manifest };
    const bytes = @embedFile("book");
    const digest = q.hash(bytes);
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(bytes), .{}, &.{});
    defer reader.deinit();
    var arena: [65536]u8 = undefined;
    var scratch: [262144]u8 = undefined;
    var query = try q.query.Query.init(&reader, &arena, &scratch, .{});
    const exercise = q.Id{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 6 };
    var child = exercise;
    child[15] = 7;
    const limits = s.Limits{ .rows = 8, .manifest = 4096, .lexical = 1 << 20, .vectors = 65536, .candidates = 8 };
    const config = @import("vector").Config{ .dimensions = 2, .connectivity = 8, .expansion_add = 16, .expansion_search = 16, .capacity = 2, .precision = .float32 };
    const passages = [_]s.Passage{
        .{ .node = child, .embedding = &.{ 1, 0 } }, .{ .node = exercise, .embedding = &.{ 0, 1 } },
    };
    const active = try s.build(a, &query, digest, q.hash("class"), "test", config, &passages, staging, paths, limits);
    const prior = s.Published{ .scope = active, .paths = paths };
    const reused = try s.reconstruct(a, &query, digest, active.audience, "test", config, &passages, prior, staging, paths, limits);
    try std.testing.expectEqual(active.generation, reused.scope.generation);
    const new_stage = try std.fs.path.joinZ(a, &.{ dir, "new-stage" });
    defer a.free(new_stage);
    const new_db = try std.fs.path.joinZ(a, &.{ dir, "new-db" });
    defer a.free(new_db);
    const new_vectors = try std.fs.path.joinZ(a, &.{ dir, "new-vectors" });
    defer a.free(new_vectors);
    const new_manifest = try std.fs.path.joinZ(a, &.{ dir, "new-manifest" });
    defer a.free(new_manifest);
    var updated = passages;
    updated[1].embedding = &.{ 1, 1 };
    const rebuilt = try s.reconstruct(a, &query, digest, active.audience, "test", config, &updated, prior, new_stage, .{ .postings = new_db, .vectors = new_vectors, .manifest = new_manifest }, limits);
    try std.testing.expect(!std.mem.eql(u8, &active.generation, &rebuilt.scope.generation));
    try std.testing.expectError(error.GenerationMismatch, s.Shard.open(a, active, q.hash("previous"), "test", paths, limits));
    var shard = s.Slot{ .active = try s.Shard.open(a, active, digest, "test", paths, limits) };
    defer shard.deinit();
    var result: [4]s.Result = undefined;
    const matches = try shard.search(a, active, "why", &.{ 1, 0 }, 2, 60, &result);
    try std.testing.expectEqual(2, matches.len);
    try std.testing.expectEqual(exercise, matches[0].node);
    try std.testing.expectEqual(1, matches[0].lexical.?);
    try std.testing.expectEqual(2, matches[0].vector.?);
    try std.testing.expectEqual(1, (try shard.search(a, active, "why", null, 2, 60, &result)).len);
    var other = active;
    other.audience = q.hash("other");
    try std.testing.expectError(error.AccessScopeMismatch, shard.search(a, other, "why", null, 2, 60, &result));
    var fresh = try s.Shard.open(a, rebuilt.scope, digest, "test", rebuilt.paths, limits);
    try shard.activate(active, &fresh);
    try std.testing.expectError(error.GenerationMismatch, shard.search(a, active, "why", null, 2, 60, &result));
    try std.testing.expectError(error.AccessScopeMismatch, shard.rollback(rebuilt.scope, other));
    try shard.rollback(rebuilt.scope, active);
    try std.testing.expectEqual(1, (try shard.search(a, active, "why", null, 2, 60, &result)).len);
    try tmp.dir.writeFile(.{ .sub_path = "vectors", .data = "changed" });
    try std.testing.expectError(error.Integrity, s.Shard.open(a, active, digest, "test", paths, limits));
}
