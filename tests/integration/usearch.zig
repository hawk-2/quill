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
