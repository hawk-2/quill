// Fixed synthetic data exercises candidate quality independently of a model.
const std = @import("std");
const vector = @import("vector");
const dims = 32;
const rows = 1024;
const k = 10;
const Values = [dims]f32;

fn generate(rng: std.Random) Values {
    var values: Values = undefined;
    for (&values) |*v| v.* = rng.float(f32) * 2 - 1;
    return values;
}

fn cosine(x: *const Values, y: *const Values) f64 {
    var dot: f64 = 0;
    var xx: f64 = 0;
    var yy: f64 = 0;
    for (x, y) |a, b| {
        dot += @as(f64, a) * b;
        xx += @as(f64, a) * a;
        yy += @as(f64, b) * b;
    }
    return dot / @sqrt(xx * yy);
}

fn exact(data: []const Values, query: *const Values) [k]u64 {
    var keys = [_]u64{0} ** k;
    var scores = [_]f64{-2} ** k;
    for (data, 1..) |*row, id| {
        const score = cosine(row, query);
        var pos: usize = k;
        while (pos > 0 and score > scores[pos - 1]) : (pos -= 1) {
            if (pos < k) {
                scores[pos] = scores[pos - 1];
                keys[pos] = keys[pos - 1];
            }
        }
        if (pos < k) {
            scores[pos] = score;
            keys[pos] = id;
        }
    }
    return keys;
}

pub fn main() !void {
    const a = std.heap.page_allocator;
    const data = try a.alloc(Values, rows);
    defer a.free(data);
    var random = std.Random.DefaultPrng.init(12345);
    for (data) |*row| row.* = generate(random.random());
    var queries: [101]Values = undefined;
    for (&queries) |*row| row.* = generate(random.random());
    var gold: [101][k]u64 = undefined;
    for (&queries, &gold) |*query, *keys| keys.* = exact(data, query);
    var buf: [8192]u8 = undefined;
    var stdout = std.fs.File.stdout().writerStreaming(&buf);
    const out = &stdout.interface;
    try out.writeAll("precision,iteration,build_ns,load_ns,bytes,query_ns,hits_at_10\n");
    inline for (.{ .float32, .float16, .int8 }) |precision| {
        const config = vector.Config{ .dimensions = dims, .capacity = rows, .precision = precision, .connectivity = 16, .expansion_add = 64, .expansion_search = 40 };
        var timer = try std.time.Timer.start();
        var index = try vector.Index.init(config);
        defer index.deinit();
        for (data) |*row| _ = try index.add(row);
        const bytes = try index.snapshot(a, 16 << 20);
        defer a.free(bytes);
        var hash: [32]u8 = undefined;
        std.crypto.hash.Blake3.hash(bytes, &hash, .{});
        const build = timer.lap();
        var loaded = try vector.Index.load(config, bytes, hash, rows);
        defer loaded.deinit();
        const load = timer.lap();
        for (&queries, &gold, 0..) |*query, *expected, i| {
            var keys: [k]u64 = undefined;
            var distances: [k]f32 = undefined;
            timer.reset();
            const n = try loaded.search(query, &keys, &distances);
            const elapsed = timer.read();
            var matches: usize = 0;
            for (keys[0..n], 0..) |key, j| {
                if (std.mem.indexOfScalar(u64, keys[0..j], key) != null) return error.DuplicateKey;
                if (std.mem.indexOfScalar(u64, expected, key) != null) matches += 1;
            }
            try out.print("{s},{d},{d},{d},{d},{d},{d}\n", .{ @tagName(precision), i, build, load, bytes.len, elapsed, matches });
        }
    }
    try out.flush();
}
