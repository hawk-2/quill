//! One immutable local shard per authorized edition revision and audience.
//! Paths belong to a private staging directory. A manifest is emitted last.
//! The catalog pins its digest before readers activate a generation.
const std = @import("std");
const q = @import("quilldoc");
const rank = @import("rank");
const lexical = @import("lexical");
const vector = @import("vector");
const Manifest = @import("quill_proto").SearchShard;
const Allocator = std.mem.Allocator;

pub const Scope = rank.Scope;
pub const Result = rank.Result;
pub const Passage = struct { node: q.Id, embedding: []const f32 };
pub const Limits = struct { rows: u32, manifest: usize, lexical: u64, vectors: usize, candidates: u16 };
pub const Paths = struct { postings: [:0]const u8, vectors: []const u8, manifest: []const u8 };

fn fileHash(path: []const u8, limit: u64) !q.Hash {
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();
    if (try file.getEndPos() > limit) return error.SnapshotLimit;
    var hasher = std.crypto.hash.Blake3.init(.{});
    var buf: [65536]u8 = undefined;
    var remaining = limit;
    while (true) {
        const n = try file.readAll(&buf);
        if (n == 0) break;
        if (n > remaining) return error.SnapshotLimit;
        remaining -= n;
        hasher.update(buf[0..n]);
    }
    var digest: q.Hash = undefined;
    hasher.final(&digest);
    return digest;
}

fn save(path: []const u8, bytes: []const u8) !void {
    const file = try std.fs.cwd().createFile(path, .{ .exclusive = true });
    defer file.close();
    try file.writeAll(bytes);
    try file.sync();
}

/// Query must point at a validated document pinned to document_digest.
/// The caller discards the entire staging directory on any failure.
pub fn build(a: Allocator, query: *q.query.Query, document_digest: q.Hash, audience: q.Hash, model: []const u8, config: vector.Config, passages: []const Passage, stage: [:0]const u8, paths: Paths, limits: Limits) !Scope {
    const input = try inputDigest(config, passages, limits);
    if (model.len == 0 or model.len > 1024 or !std.unicode.utf8ValidateSlice(model)) return error.InvalidModel;
    const header = query.reader.header;
    var postings = try lexical.Builder.init(stage);
    defer postings.deinit();
    var vectors = try vector.Index.init(config);
    defer vectors.deinit();
    const nodes = try a.alloc(u8, passages.len * 16);
    defer a.free(nodes);
    var seen: std.AutoHashMapUnmanaged(q.Id, void) = .empty;
    defer seen.deinit(a);
    for (passages, 0..) |passage, i| {
        if ((try seen.getOrPut(a, passage.node)).found_existing) return error.DuplicateNode;
        const node = try query.node(passage.node);
        const row = try postings.add(node.text);
        if (row != try vectors.add(passage.embedding)) return error.RowMismatch;
        @memcpy(nodes[16 * i ..][0..16], &node.id);
    }
    try postings.finish(paths.postings);
    const lexical_digest = try fileHash(paths.postings, limits.lexical);
    const data = try vectors.snapshot(a, limits.vectors);
    defer a.free(data);
    const vector_digest = q.hash(data);
    try save(paths.vectors, data);
    const m = Manifest{ .version = 1, .input_digest = &input, .document_id = &header.document, .revision_id = &header.revision, .audience_digest = &audience, .document_digest = &document_digest, .lexical_digest = &lexical_digest, .vector_digest = &vector_digest, .node_ids = nodes, .embedding_model = model, .dimensions = config.dimensions, .precision = @tagName(config.precision), .connectivity = config.connectivity, .expansion_add = config.expansion_add, .expansion_search = config.expansion_search };
    const buf = try a.alloc(u8, @min(limits.manifest, nodes.len + 2048));
    defer a.free(buf);
    var stream = std.Io.Writer.fixed(buf);
    try m.encode(&stream, a);
    const encoded = stream.buffered();
    try save(paths.manifest, encoded);
    return .{ .document = header.document, .revision = header.revision, .audience = audience, .generation = q.hash(encoded) };
}

pub const Shard = struct {
    scope: Scope,
    postings: lexical.Index,
    vectors: vector.Index,
    nodes: []q.Id,
    allocator: Allocator,
    limit: u16,

    pub fn open(a: Allocator, active: Scope, document_digest: q.Hash, model: []const u8, paths: Paths, limits: Limits) !Shard {
        const bytes = try std.fs.cwd().readFileAlloc(a, paths.manifest, limits.manifest);
        defer a.free(bytes);
        if (!std.mem.eql(u8, &q.hash(bytes), &active.generation)) return error.GenerationMismatch;
        var stream = std.Io.Reader.fixed(bytes);
        var m = try Manifest.decode(&stream, a);
        defer m.deinit(a);
        if (m.version != 1 or m.input_digest.len != 32 or m.vector_digest.len != 32 or m.node_ids.len == 0 or m.node_ids.len % 16 != 0 or m.node_ids.len / 16 > limits.rows) return error.InvalidSnapshot;
        if (!std.mem.eql(u8, m.audience_digest, &active.audience)) return error.AccessScopeMismatch;
        if (!std.mem.eql(u8, m.document_id, &active.document) or !std.mem.eql(u8, m.revision_id, &active.revision) or !std.mem.eql(u8, m.document_digest, &document_digest) or !std.mem.eql(u8, m.embedding_model, model)) return error.GenerationMismatch;
        if (!std.mem.eql(u8, m.lexical_digest, &try fileHash(paths.postings, limits.lexical))) return error.Integrity;
        const nodes = try a.alloc(q.Id, m.node_ids.len / 16);
        errdefer a.free(nodes);
        @memcpy(std.mem.sliceAsBytes(nodes), m.node_ids);
        for (nodes) |node| if (!q.validId(node)) return error.InvalidSnapshot;
        const count: u32 = @intCast(nodes.len);
        const config = vector.Config{
            .dimensions = std.math.cast(u16, m.dimensions) orelse return error.InvalidSnapshot,
            .connectivity = std.math.cast(u16, m.connectivity) orelse return error.InvalidSnapshot,
            .expansion_add = std.math.cast(u16, m.expansion_add) orelse return error.InvalidSnapshot,
            .expansion_search = std.math.cast(u16, m.expansion_search) orelse return error.InvalidSnapshot,
            .capacity = count,
            .precision = std.meta.stringToEnum(@FieldType(vector.Config, "precision"), m.precision) orelse return error.InvalidSnapshot,
        };
        var postings = try lexical.Index.open(paths.postings, count);
        errdefer postings.deinit();
        const data = try std.fs.cwd().readFileAlloc(a, paths.vectors, limits.vectors);
        defer a.free(data);
        const vectors = try vector.Index.load(config, data, m.vector_digest[0..32].*, count);
        return .{ .scope = active, .postings = postings, .vectors = vectors, .nodes = nodes, .allocator = a, .limit = limits.candidates };
    }

    pub fn deinit(self: *Shard) void {
        self.postings.deinit();
        self.vectors.deinit();
        self.allocator.free(self.nodes);
        self.* = undefined;
    }

    pub fn search(self: *Shard, a: Allocator, authorized: Scope, text: []const u8, embedding: ?[]const f32, depth: u16, offset: u32, out: []Result) ![]Result {
        try self.scope.check(authorized);
        if (depth == 0 or depth > self.limit) return error.CandidateLimit;
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const temp = arena.allocator();
        const keys = try self.postings.search(text, try temp.alloc(u32, depth));
        const words = try temp.alloc(q.Id, keys.len);
        for (words, keys) |*node, key| node.* = self.nodes[key - 1];
        const semantic = try temp.alloc(q.Id, if (embedding != null) depth else 0);
        var n: usize = 0;
        if (embedding) |values| {
            const rows = try temp.alloc(u64, depth);
            n = try self.vectors.search(values, rows, try temp.alloc(f32, depth));
            for (semantic[0..n], rows[0..n]) |*node, key| node.* = self.nodes[@intCast(key - 1)];
        }
        return rank.fuse(a, authorized, .{ .scope = self.scope, .nodes = &.{} }, .{ .scope = self.scope, .nodes = words }, .{ .scope = self.scope, .nodes = semantic[0..n] }, offset, 2 * @as(u32, depth), out);
    }
};

/// Resolve a new edition generation by reusing a matching local shard. Changes
/// rebuild only this revision and audience. Never mutate the previous files.
pub const Published = struct { scope: Scope, paths: Paths };
pub fn reconstruct(a: Allocator, query: *q.query.Query, document_digest: q.Hash, audience: q.Hash, model: []const u8, config: vector.Config, passages: []const Passage, previous: ?Published, stage: [:0]const u8, paths: Paths, limits: Limits) !Published {
    const header = query.reader.header;
    if (previous) |prior| {
        if (std.mem.eql(u8, &prior.scope.audience, &audience) and std.mem.eql(u8, &prior.scope.revision, &header.revision) and std.mem.eql(u8, &prior.scope.document, &header.document)) {
            const bytes = try std.fs.cwd().readFileAlloc(a, prior.paths.manifest, limits.manifest);
            defer a.free(bytes);
            if (!std.mem.eql(u8, &q.hash(bytes), &prior.scope.generation)) return error.GenerationMismatch;
            var stream = std.Io.Reader.fixed(bytes);
            var m = try Manifest.decode(&stream, a);
            defer m.deinit(a);
            if (m.version == 1 and std.mem.eql(u8, m.document_digest, &document_digest) and std.mem.eql(u8, m.embedding_model, model) and
                m.dimensions == config.dimensions and std.mem.eql(u8, m.precision, @tagName(config.precision)) and m.connectivity == config.connectivity and
                m.expansion_add == config.expansion_add and m.expansion_search == config.expansion_search and
                std.mem.eql(u8, m.input_digest, &try inputDigest(config, passages, limits)))
            {
                var checked = try Shard.open(a, prior.scope, document_digest, model, prior.paths, limits);
                checked.deinit();
                return prior;
            }
        }
    }
    return .{ .scope = try build(a, query, document_digest, audience, model, config, passages, stage, paths, limits), .paths = paths };
}

fn inputDigest(config: vector.Config, passages: []const Passage, limits: Limits) !q.Hash {
    if (passages.len == 0 or passages.len > limits.rows or passages.len != config.capacity or passages.len > limits.manifest / 16) return error.SnapshotLimit;
    var hash = std.crypto.hash.Blake3.init(.{});
    hash.update("quill-search-input-v1");
    var buf: [4]u8 = undefined;
    for (passages) |p| {
        if (p.embedding.len != config.dimensions) return error.DimensionMismatch;
        hash.update(&p.node);
        for (p.embedding) |value| {
            std.mem.writeInt(u32, &buf, @bitCast(value), .little);
            hash.update(&buf);
        }
    }
    var digest: q.Hash = undefined;
    hash.final(&digest);
    return digest;
}

/// One serving slot per document and authorized audience. Open and validate
/// a replacement before taking the lock. Lookups copy results into caller
/// storage, so no borrowed engine data survives a generation swap.
pub const Slot = struct {
    mutex: std.Thread.Mutex = .{},
    active: Shard,
    previous: ?Shard = null,

    pub fn deinit(self: *Slot) void {
        self.active.deinit();
        if (self.previous) |*old| old.deinit();
        self.* = undefined;
    }

    /// On success ownership transfers to the slot.
    pub fn activate(self: *Slot, expected: Scope, replacement: *Shard) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.active.scope.check(expected);
        if (!std.mem.eql(u8, &replacement.scope.document, &expected.document) or !std.mem.eql(u8, &replacement.scope.audience, &expected.audience)) return error.AccessScopeMismatch;
        if (std.mem.eql(u8, &replacement.scope.generation, &expected.generation)) return error.AlreadyActive;
        if (self.previous) |*old| old.deinit();
        self.previous = self.active;
        self.active = replacement.*;
        replacement.* = undefined;
    }
    pub fn rollback(self: *Slot, expected: Scope, permitted: Scope) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.active.scope.check(expected);
        if (self.previous) |*prior| {
            try prior.scope.check(permitted);
            std.mem.swap(Shard, &self.active, prior);
        } else return error.NoPreviousGeneration;
    }
    pub fn search(self: *Slot, a: Allocator, authorized: Scope, text: []const u8, embedding: ?[]const f32, depth: u16, offset: u32, out: []Result) ![]Result {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.active.search(a, authorized, text, embedding, depth, offset, out);
    }
};
