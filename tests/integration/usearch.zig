const std = @import("std");
const c = @cImport({
    @cInclude("usearch.h");
});

fn check(err: c.usearch_error_t) !void {
    if (err != null) return error.USearchFailure;
}

test "C index retrieves the exact vector and releases storage" {
    var err: c.usearch_error_t = null;
    var options = std.mem.zeroes(c.usearch_init_options_t);
    options.dimensions = 2;
    options.metric_kind = c.usearch_metric_l2sq_k;
    options.quantization = c.usearch_scalar_f32_k;
    options.connectivity = 8;
    options.expansion_add = 16;
    options.expansion_search = 16;
    const index = c.usearch_init(&options, &err) orelse return error.InitFailed;
    var owned = true;
    errdefer if (owned) c.usearch_free(index, &err);
    try check(err);
    c.usearch_reserve(index, 2, &err);
    try check(err);
    const vectors = [_][2]f32{ .{ 1, 0 }, .{ 0, 1 } };
    for (&vectors, 1..) |*v, id| {
        c.usearch_add(index, id, v, c.usearch_scalar_f32_k, &err);
        try check(err);
    }
    var key: c.usearch_key_t = 0;
    var distance: c.usearch_distance_t = undefined;
    const count = c.usearch_search(index, &vectors[1], c.usearch_scalar_f32_k, 1, &key, &distance, &err);
    try check(err);
    try std.testing.expectEqual(1, count);
    try std.testing.expectEqual(2, key);
    try std.testing.expectEqual(0, distance);
    c.usearch_free(index, &err);
    owned = false;
    try check(err);
}

test "cosine candidates survive immutable snapshots in all configured precisions" {
    const v = @import("vector");
    const a = std.testing.allocator;
    inline for (.{ .float32, .float16, .int8 }) |precision| {
        const config = v.Config{ .dimensions = 3, .connectivity = 8, .expansion_add = 16, .expansion_search = 16, .capacity = 4, .precision = precision };
        var index = try v.Index.init(config);
        defer index.deinit();
        try std.testing.expectError(error.DimensionMismatch, index.add(&.{ 1, 2 }));
        try std.testing.expectError(error.InvalidEmbedding, index.add(&.{ 0, 0, 0 }));
        try std.testing.expectError(error.InvalidEmbedding, index.add(&.{ std.math.nan(f32), 0, 1 }));
        const vectors = [_][3]f32{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ -1, 0, 0 } };
        for (&vectors, 1..) |*vec, i| try std.testing.expectEqual(i, try index.add(vec));
        try std.testing.expectError(error.SnapshotLimit, index.snapshot(a, 2));
        const bytes = try index.snapshot(a, 65536);
        defer a.free(bytes);
        try std.testing.expectError(error.ImmutableIndex, index.add(&vectors[0]));
        var digest: [32]u8 = undefined;
        std.crypto.hash.Blake3.hash(bytes, &digest, .{});
        try std.testing.expectError(error.Integrity, v.Index.load(config, bytes[1..], digest, 4));
        var loaded = try v.Index.load(config, bytes, digest, 4);
        defer loaded.deinit();
        var keys: [3]u64 = undefined;
        var distance: [3]f32 = undefined;
        try std.testing.expectEqual(3, try loaded.search(&.{ 0.9, 0.5, 0.1 }, &keys, &distance));
        try std.testing.expectEqual([_]u64{ 1, 2, 3 }, keys);
        try std.testing.expect(distance[0] < distance[1] and distance[1] < distance[2]);
    }
}
