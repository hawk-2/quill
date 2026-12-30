//! Single-owner USearch index. Keys are one-based ordinals into an immutable
//! node table shared with Xapian. Only load trusted publisher snapshots.
const std = @import("std");
const c = @cImport({
    @cInclude("usearch.h");
});

pub const Config = struct {
    dimensions: u16,
    connectivity: u16,
    expansion_add: u16,
    expansion_search: u16,
    capacity: u32,
    precision: enum { float32, float16, int8 },

    fn options(self: Config) !c.usearch_init_options_t {
        if (self.dimensions == 0 or self.capacity == 0 or self.connectivity < 2 or self.expansion_add < self.connectivity or self.expansion_search == 0) return error.InvalidConfig;
        var opts = std.mem.zeroes(c.usearch_init_options_t);
        opts.metric_kind = c.usearch_metric_cos_k;
        opts.quantization = switch (self.precision) {
            .float32 => c.usearch_scalar_f32_k,
            .float16 => c.usearch_scalar_f16_k,
            .int8 => c.usearch_scalar_i8_k,
        };
        opts.dimensions = self.dimensions;
        opts.connectivity = self.connectivity;
        opts.expansion_add = self.expansion_add;
        opts.expansion_search = self.expansion_search;
        return opts;
    }
};

fn check(err: c.usearch_error_t) !void {
    if (err != null) return error.VectorEngine;
}

pub const Index = struct {
    handle: c.usearch_index_t,
    config: Config,
    count: u32 = 0,
    sealed: bool = false,

    fn create(config: Config) !Index {
        var opts = try config.options();
        var err: c.usearch_error_t = null;
        const handle = c.usearch_init(&opts, &err) orelse return error.VectorEngine;
        errdefer c.usearch_free(handle, null);
        try check(err);
        return .{ .handle = handle, .config = config };
    }

    pub fn init(config: Config) !Index {
        var self = try create(config);
        errdefer self.deinit();
        var err: c.usearch_error_t = null;
        c.usearch_reserve(self.handle, config.capacity, &err);
        try check(err);
        return self;
    }

    pub fn deinit(self: *Index) void {
        // The pinned implementation deletes the handle and ignores its error argument.
        c.usearch_free(self.handle, null);
        self.* = undefined;
    }

    fn validate(self: Index, values: []const f32) !void {
        if (values.len != self.config.dimensions) return error.DimensionMismatch;
        var norm: f64 = 0;
        for (values) |v| {
            if (!std.math.isFinite(v)) return error.InvalidEmbedding;
            norm += @as(f64, v) * v;
        }
        if (norm < 1e-14 or norm > 1e14) return error.InvalidEmbedding;
    }

    pub fn add(self: *Index, values: []const f32) !u32 {
        if (self.sealed) return error.ImmutableIndex;
        if (self.count == self.config.capacity) return error.IndexFull;
        try self.validate(values);
        var err: c.usearch_error_t = null;
        c.usearch_add(self.handle, self.count + 1, values.ptr, c.usearch_scalar_f32_k, &err);
        try check(err);
        self.count += 1;
        return self.count;
    }

    pub fn snapshot(self: *Index, a: std.mem.Allocator, max_bytes: usize) ![]u8 {
        if (self.count == 0) return error.EmptyIndex;
        var err: c.usearch_error_t = null;
        const n = c.usearch_serialized_length(self.handle, &err);
        try check(err);
        if (n == 0 or n > max_bytes) return error.SnapshotLimit;
        const bytes = try a.alloc(u8, n);
        errdefer a.free(bytes);
        c.usearch_save_buffer(self.handle, bytes.ptr, n, &err);
        try check(err);
        self.sealed = true;
        return bytes;
    }

    pub fn load(config: Config, bytes: []const u8, expected: [32]u8, rows: u32) !Index {
        if (bytes.len == 0 or rows == 0 or rows > config.capacity) return error.InvalidSnapshot;
        var actual: [32]u8 = undefined;
        std.crypto.hash.Blake3.hash(bytes, &actual, .{});
        if (!std.mem.eql(u8, &expected, &actual)) return error.Integrity;
        const opts = try config.options();
        var meta = std.mem.zeroes(c.usearch_init_options_t);
        var err: c.usearch_error_t = null;
        c.usearch_metadata_buffer(bytes.ptr, bytes.len, &meta, &err);
        try check(err);
        if (meta.dimensions != opts.dimensions or meta.quantization != opts.quantization or meta.metric_kind != opts.metric_kind or meta.multi) return error.InvalidSnapshot;
        var self = try create(config);
        errdefer self.deinit();
        c.usearch_load_buffer(self.handle, bytes.ptr, bytes.len, &err);
        try check(err);
        const size = c.usearch_size(self.handle, &err);
        try check(err);
        if (size != rows) return error.InvalidSnapshot;
        const connectivity = c.usearch_connectivity(self.handle, &err);
        try check(err);
        if (connectivity != config.connectivity) return error.InvalidSnapshot;
        c.usearch_change_expansion_search(self.handle, config.expansion_search, &err);
        try check(err);
        self.count = rows;
        self.sealed = true;
        return self;
    }

    pub fn search(self: Index, values: []const f32, keys: []u64, distances: []f32) !usize {
        try self.validate(values);
        if (keys.len != distances.len or keys.len > self.config.expansion_search) return error.QueryLimit;
        const k = @min(self.count, keys.len);
        if (k == 0) return 0;
        var err: c.usearch_error_t = null;
        const n = c.usearch_search(self.handle, values.ptr, c.usearch_scalar_f32_k, k, keys.ptr, distances.ptr, &err);
        try check(err);
        if (n > k) return error.VectorEngine;
        for (keys[0..n], distances[0..n]) |key, distance| {
            if (key == 0 or key > self.count or !std.math.isFinite(distance)) return error.InvalidSnapshot;
        }
        return n;
    }
};
