const std = @import("std");
const q = @import("root.zig");
const w = q.wire;
const c = q.cbor;
const s = q.schema;
const ix = q.index;
const bad = error.InvalidFormat;
const missing = error.UnresolvedReference;
const Allocator = std.mem.Allocator;

pub const Limits = struct {
    layout: w.Limits = .{},
    nodes: usize = 100000,
    run_depth: usize = 256,
    /// Shared work budget for lookups, prior IDs and table grid positions.
    references: usize = 1000000,
    tree_depth: usize = 4096,
    semantic_scan_bytes: u64 = 1 << 30,
};

const Node = struct {
    record: s.Record,
    chunk: u32,
    offset: usize,
    is_root: bool = false,
    indexed: bool = false,
    visited: bool = false,
    boundary: bool = false,
    last_split: u32 = 0,
    merge_count: u2 = 0,
};

const Chunk = struct {
    entry: w.Entry,
    payload: []const u8,
    owned: bool = false,
};

const Document = struct {
    header: w.Header,
    alloc: Allocator,
    chunks: std.AutoHashMapUnmanaged(u32, Chunk) = .empty,
    nodes: std.AutoHashMapUnmanaged(q.Id, Node) = .empty,
    sources: std.AutoHashMapUnmanaged(u32, void) = .empty,
    assets: std.AutoHashMapUnmanaged(q.Hash, void) = .empty,
    reading: std.ArrayList(q.Id) = .empty,
    edges: std.AutoHashMapUnmanaged(Edge, q.Id) = .empty,
    remaining: usize,
    asset_budget: u64,
    scan_budget: u64,
    stable_indexes: ?*std.crypto.hash.Blake3 = null,
    const Edge = struct { parent: q.Id, ordinal: u32 };

    fn chargeReference(self: *Document) !void {
        if (self.remaining == 0) return error.ResourceLimit;
        self.remaining -= 1;
    }

    fn resolve(self: *Document, id: q.Id) !*Node {
        try self.chargeReference();
        return self.nodes.getPtr(id) orelse missing;
    }

    fn chunk(self: *Document, id: u32, kind: u16, exclusive: bool) ![]const u8 {
        try self.chargeReference();
        const part = self.chunks.getPtr(id) orelse return missing;
        if (part.entry.kind != kind) return missing;
        if (part.entry.codec > 1) return error.Unsupported;
        if (exclusive and part.owned) return bad;
        part.owned = true;
        return part.payload;
    }

    fn load(self: *Document, file: []const u8, h: w.Header, limits: Limits) !void {
        const dir = file[@intCast(h.directory_offset)..];
        const ends = try self.alloc.alloc(u32, limits.run_depth);
        for (0..dir.len / 64) |i| {
            const e = try w.Entry.parse(dir[i * 64 ..][0..64]);
            if (e.kind < 1 or e.kind > 6 or e.codec > 1) continue;
            const stored = file[@intCast(e.offset)..][0..@intCast(e.stored)];
            // verifyLayout already checked stored bytes against the directory digest.
            const b = if (e.codec == 0) stored else try q.frame.decodeAlloc(self.alloc, stored, @intCast(e.decoded));
            try self.chunks.put(self.alloc, e.id, .{ .entry = e, .payload = b });
            if (e.kind != 4) continue;
            var off: usize = 0;
            while (off < b.len) {
                if (self.nodes.count() >= limits.nodes) return error.ResourceLimit;
                if (b.len - off < 4) return bad;
                const len = w.read(u32, b[off..]);
                if (len > b.len - off) return bad;
                const record = try s.Record.parse(b[off..][0..len], ends);
                const result = try self.nodes.getOrPut(self.alloc, record.id);
                if (result.found_existing) return bad;
                result.value_ptr.* = .{ .record = record, .chunk = e.id, .offset = off };
                off += len;
            }
        }
    }

    fn list(self: *Document, kind: ix.Kind, key: ix.Key, value: []const u8, hasher: *std.crypto.hash.Blake3) !void {
        const size: usize = switch (kind) {
            .page, .passage => 24,
            .provenance => 20,
            .problem => 16,
            .asset => 4,
            else => unreachable,
        };
        if (kind == .provenance or kind == .problem) {
            const scope = try self.resolve(key.first[0..16].*);
            if (kind == .problem) switch (scope.record.kind) {
                .document => if (!scope.is_root) return bad,
                .section, .exercise_set, .page_boundary => {},
                else => return bad,
            };
        }
        var entries = std.mem.window(u8, value[4..], size, size);
        var first = key.number == 0;
        while (entries.next()) |b| {
            switch (kind) {
                .asset => {
                    const bytes = try self.chunk(w.read(u32, b), 5, false);
                    if (bytes.len > self.asset_budget) return error.ResourceLimit;
                    self.asset_budget -= bytes.len;
                    hasher.update(bytes);
                },
                .provenance => {
                    try self.chargeReference();
                    if (!self.sources.contains(w.read(u32, b))) return missing;
                },
                .problem => {
                    const node = try self.resolve(b[0..16].*);
                    if (node.record.kind != .problem and node.record.kind != .subproblem) return bad;
                    const fields = try self.fieldsOf(node.record);
                    if (!std.mem.eql(u8, key.second, try fields.text(3))) return bad;
                },
                .page, .passage => {
                    const node = try self.resolve(b[0..16].*);
                    const start = w.read(u32, b[16..]);
                    const end = w.read(u32, b[20..]);
                    const whole = start == 0 and end == 0xffffffff;
                    if (!whole and (!s.boundary(node.record.text, start) or !s.boundary(node.record.text, end))) return bad;
                    if (kind == .page) {
                        if (first and (!whole or node.record.kind != .page_boundary)) return bad;
                        if (node.record.kind == .page_boundary) {
                            const fields = try self.fieldsOf(node.record);
                            if (!whole or !std.mem.eql(u8, key.first, try fields.text(16)) or !std.mem.eql(u8, key.second, try fields.text(17))) return bad;
                            node.boundary = true;
                        }
                    }
                },
                else => unreachable,
            }
            first = false;
        }
    }

    fn sealAsset(self: *Document, key: ix.Key, hasher: *std.crypto.hash.Blake3) !void {
        var digest: q.Hash = undefined;
        hasher.final(&digest);
        if (!std.mem.eql(u8, key.first, &digest)) return error.Integrity;
        try self.assets.put(self.alloc, digest, {});
        hasher.* = std.crypto.hash.Blake3.init(.{});
    }

    fn index(self: *Document, kind: ix.Kind, id: u32) !void {
        const b = try self.chunk(id, 2, true);
        if (b.len < 8) return bad;
        const count = w.read(u32, b[4..]);
        if (count > self.chunks.count() or count > (b.len - 8) / 8) return bad;
        const desc = try self.alloc.alloc(ix.Descriptor, count);
        const root = try ix.Root.parse(kind, b, desc);
        var prev: ?ix.Key = null;
        var hasher = std.crypto.hash.Blake3.init(.{});
        for (root.descriptors) |d| {
            const page = try ix.Page.parse(kind, try self.chunk(d.chunk, 3, true), d.fence);
            for (0..page.count) |i| {
                const pair = page.at(i).?;
                const key = try ix.Key.parse(kind, pair.key);
                const v = pair.value;
                // Preserve logical spans and source anchors even if physical
                // page boundaries or chunk IDs change during repacking.
                if (self.stable_indexes) |stable| switch (kind) {
                    .page, .passage, .provenance => {
                        var prefix: [10]u8 = undefined;
                        w.put(u16, &prefix, @intFromEnum(kind));
                        w.put(u32, prefix[2..], @intCast(pair.key.len));
                        w.put(u32, prefix[6..], @intCast(v.len));
                        stable.update(&prefix);
                        stable.update(pair.key);
                        stable.update(v);
                    },
                    else => {},
                };
                if (prev) |p| if (p.order(key) != .lt) return bad;
                switch (kind) {
                    .node => {
                        const node = try self.resolve(key.first[0..16].*);
                        if (node.indexed or node.chunk != w.read(u32, v) or node.offset != w.read(u32, v[4..]) or node.record.payload.len + 24 != w.read(u32, v[8..])) return bad;
                        node.indexed = true;
                    },
                    .reading => {
                        if (key.number != self.reading.items.len or key.number >= self.nodes.count()) return bad;
                        try self.reading.append(self.alloc, v[0..16].*);
                    },
                    .structure => {
                        if (self.edges.count() >= self.nodes.count()) return bad;
                        try self.edges.put(self.alloc, .{ .parent = key.first[0..16].*, .ordinal = @intCast(key.number) }, v[0..16].*);
                    },
                    else => {
                        const same = if (prev) |p| std.mem.eql(u8, p.first, key.first) and std.mem.eql(u8, p.second, key.second) else false;
                        if (key.number != (if (same) prev.?.number + 1 else 0)) return bad;
                        if (kind == .asset and !same and prev != null) try self.sealAsset(prev.?, &hasher);
                        try self.list(kind, key, v, &hasher);
                    },
                }
                prev = key;
            }
        }
        if (kind == .asset and prev != null) try self.sealAsset(prev.?, &hasher);
    }

    fn fieldsOf(self: *Document, r: s.Record) !s.Fields {
        if (r.payload.len > self.scan_budget) return error.ResourceLimit;
        self.scan_budget -= r.payload.len;
        return s.Fields.parse(try c.parse(r.payload), 0x7fffe);
    }

    fn requireAsset(self: *Document, digest: q.Hash) !void {
        try self.chargeReference();
        if (!self.assets.contains(digest)) return missing;
    }

    fn references(self: *Document, r: s.Record) !void {
        const f = try self.fieldsOf(r);
        if (f.slots[5]) |refs| {
            var it = refs.children();
            while (it.rest.len > 0) _ = try self.resolve((try it.next()).body[0..16].*);
        }
        if (f.slots[6]) |refs| {
            var it = refs.children();
            while (it.rest.len > 0) try self.requireAsset((try it.next()).body[0..32].*);
        }
        if (f.slots[7]) |runs| {
            var it = runs.children();
            while (it.rest.len > 0) {
                const run = try s.Fields.parse(try it.next(), 0x1e);
                if (try run.number(3) == 6) _ = try self.resolve(try run.id(4));
            }
        }
        switch (r.kind) {
            .problem => {
                var it = f.slots[16].?.children();
                while (it.rest.len > 0) if ((try self.resolve((try it.next()).body[0..16].*)).record.kind != .shared_instructions) return missing;
            },
            .cross_reference => _ = try self.resolve(try f.id(16)),
            .figure, .diagram, .image => try self.requireAsset(f.slots[16].?.body[0..32].*),
            else => {},
        }
    }

    fn table(self: *Document, r: s.Record) !void {
        const f = try self.fieldsOf(r);
        const cols = try f.number(16);
        const height = r.children.n;
        if (cols > self.remaining or (cols != 0 and height > self.remaining / cols)) return error.ResourceLimit;
        self.remaining -= @intCast(cols * height);
        // Each column holds the first row not occupied by a preceding cell.
        const until = try self.alloc.alloc(u32, @intCast(cols));
        defer self.alloc.free(until);
        @memset(until, 0);
        var rows = r.children.children();
        for (0..@as(usize, @intCast(height))) |y| {
            const row = (try self.resolve((try rows.next()).body[0..16].*)).record;
            if (row.kind != .table_row) return bad;
            var cells = row.children.children();
            var x: usize = 0;
            while (cells.rest.len != 0) {
                const cell = (try self.resolve((try cells.next()).body[0..16].*)).record;
                if (cell.kind != .table_cell) return bad;
                const spans = try self.fieldsOf(cell);
                const width = try spans.number(16);
                const span = try spans.number(17);
                while (x < cols and until[x] > y) x += 1;
                if (width > cols - x or span > height - y) return bad;
                const end = x + @as(usize, @intCast(width));
                for (until[x..end]) |*col| {
                    if (col.* > y) return bad;
                    col.* = @intCast(y + span);
                }
                x = end;
            }
            for (until[x..]) |end| if (end <= y) return bad;
        }
    }

    fn tree(self: *Document, root: q.Id, depth: usize) !void {
        if (self.reading.items.len != self.nodes.count() or self.nodes.count() == 0 or self.edges.count() != self.nodes.count() - 1) return bad;
        const Frame = struct { node: *Node, children: c.Cursor, ordinal: u32 = 0 };
        const stack = try self.alloc.alloc(Frame, @min(self.nodes.count(), depth));
        var n: usize = 0;
        var next = root;
        for (self.reading.items) |id| {
            if (!std.mem.eql(u8, &next, &id)) return bad;
            const node = try self.resolve(id);
            if (!node.indexed or node.visited) return bad;
            if (n == 0 and node.record.kind != .document) return bad;
            if (n > 0 and stack[n - 1].node.record.kind == .table_row and node.record.kind != .table_cell) return bad;
            if (node.record.kind == .page_boundary and !node.boundary) return bad;
            try self.references(node.record);
            if (node.record.kind == .table) try self.table(node.record);
            node.visited = true;
            if (n == stack.len) return error.ResourceLimit;
            stack[n] = .{ .node = node, .children = node.record.children.children() };
            n += 1;
            while (n > 0 and stack[n - 1].children.rest.len == 0) n -= 1;
            if (n == 0) break;
            const frame = &stack[n - 1];
            next = (try frame.children.next()).body[0..16].*;
            try self.chargeReference();
            const edge = self.edges.get(.{ .parent = frame.node.record.id, .ordinal = frame.ordinal }) orelse return missing;
            if (!std.mem.eql(u8, &edge, &next)) return bad;
            frame.ordinal += 1;
        }
        if (n != 0) return bad;
        var nodes = self.nodes.valueIterator();
        while (nodes.next()) |node| if (!node.visited) return bad;
    }

    fn revisions(self: *Document, m: s.Manifest, previous: ?*const Document) !void {
        var old: std.AutoHashMapUnmanaged(q.Id, void) = .empty;
        var maps = m.maps.children();
        while (maps.rest.len > 0) {
            const id: u32 = @intCast((try maps.next()).n);
            const array = try c.parse(try self.chunk(id, 6, true));
            try array.expect(.array);
            var it = array.children();
            while (it.rest.len > 0) {
                const revision = try s.Revision.parse(try it.next());
                try self.chargeReference();
                if (previous) |prior| if (!prior.nodes.contains(revision.old)) return missing;
                if ((try old.getOrPut(self.alloc, revision.old)).found_existing) return bad;
                var ids = revision.replacements.children();
                while (ids.rest.len > 0) {
                    const target = (try ids.next()).body[0..16].*;
                    const node = try self.resolve(target);
                    switch (revision.kind) {
                        .merged => node.merge_count +|= 1,
                        .split => {
                            if (node.last_split == old.count()) return bad;
                            node.last_split = old.count();
                        },
                        else => {},
                    }
                }
            }
        }
        var nodes = self.nodes.valueIterator();
        while (nodes.next()) |node| if (node.merge_count == 1) return bad;
    }
};

/// Full-buffer structural pass. All temporary Zig allocations are scoped to scratch.
pub fn structure(file: []const u8, scratch: []u8, limits: Limits) !void {
    var fixed = std.heap.FixedBufferAllocator.init(scratch);
    checkPair(fixed.allocator(), file, null, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.ResourceLimit,
        else => return err,
    };
}

fn readDocument(alloc: Allocator, file: []const u8, previous: ?*const Document, limits: Limits, binding: ?Binding) !Document {
    return readCompared(alloc, file, previous, limits, binding, null);
}

fn readCompared(alloc: Allocator, file: []const u8, previous: ?*const Document, limits: Limits, binding: ?Binding, stable: ?*std.crypto.hash.Blake3) !Document {
    const h = try w.verifyLayout(alloc, file, limits.layout);
    var doc = Document{ .header = h, .alloc = alloc, .remaining = limits.references, .asset_budget = limits.layout.decoded_bytes, .scan_budget = limits.semantic_scan_bytes };
    doc.stable_indexes = stable;
    try doc.load(file, h, limits);
    const raw = try doc.chunk(1, 1, true);
    const item = try c.parse(raw);
    const f = try s.Fields.parse(item, 0x7ffe);
    const sources = try f.get(9, .array);
    const ids = try alloc.alloc(u32, @intCast(sources.n));
    const m = try s.Manifest.parse(raw, h, ids);
    if (binding) |expected| {
        if (!std.mem.eql(u8, &h.document, &expected.document) or !std.mem.eql(u8, &h.revision, &expected.revision) or (m.previous != null) != (previous != null)) return error.SourceChanged;
        var records = m.sources.children();
        while (records.rest.len != 0) {
            const source = try s.Source.parse(try records.next());
            if (std.mem.eql(u8, &source.digest, &expected.source)) break;
        } else return error.SourceChanged;
    }
    (try doc.resolve(m.root)).is_root = true;
    for (ids) |id| try doc.sources.put(alloc, id, {});
    for (m.indexes, 1..) |id, k| try doc.index(@enumFromInt(k), id);
    try doc.tree(m.root, limits.tree_depth);
    if (previous) |prior| {
        const expected = m.previous orelse return bad;
        if (!std.mem.eql(u8, &expected, &prior.header.revision) or !std.mem.eql(u8, &h.document, &prior.header.document)) return bad;
    }
    try doc.revisions(m, previous);
    var parts = doc.chunks.valueIterator();
    while (parts.next()) |part| switch (part.entry.kind) {
        1, 2, 3, 6 => if (!part.owned) return bad,
        else => {},
    };
    return doc;
}

fn checkPair(alloc: Allocator, file: []const u8, previous: ?[]const u8, limits: Limits) !void {
    const prior = if (previous) |bytes| try readDocument(alloc, bytes, null, limits, null) else null;
    _ = try readDocument(alloc, file, if (prior) |*doc| doc else null, limits, null);
}

/// Both revisions share a scratch budget. Per-document limits apply separately.
pub fn correction(previous: []const u8, file: []const u8, scratch: []u8, limits: Limits) !void {
    var fixed = std.heap.FixedBufferAllocator.init(scratch);
    checkPair(fixed.allocator(), file, previous, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.ResourceLimit,
        else => return err,
    };
}

pub const Binding = struct { document: q.Id, revision: q.Id, source: q.Hash };

/// Publication validation requires the declared predecessor, when present,
/// and a registered source matching the trusted ingestion run.
pub fn bound(file: []const u8, previous: ?[]const u8, expected: Binding, scratch: []u8, limits: Limits) !void {
    var fixed = std.heap.FixedBufferAllocator.init(scratch);
    const alloc = fixed.allocator();
    var prior = if (previous) |bytes| try readDocument(alloc, bytes, null, limits, null) else null;
    _ = try readDocument(alloc, file, if (prior) |*doc| doc else null, limits, expected);
}

pub const Change = struct { node: q.Id, before: q.Hash, after: q.Hash };

/// For an approval-only rebuild, a valid QuillDoc pair alone is insufficient.
/// Bind every changed node to an approval and reject unrelated extraction drift.
pub fn sameNodes(previous: []const u8, file: []const u8, changes: []const Change, scratch: []u8, limits: Limits) !void {
    var fixed = std.heap.FixedBufferAllocator.init(scratch);
    checkChanges(fixed.allocator(), previous, file, changes, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.ResourceLimit,
        else => return err,
    };
}
fn checkChanges(alloc: Allocator, previous: []const u8, file: []const u8, changes: []const Change, limits: Limits) !void {
    var first = std.crypto.hash.Blake3.init(.{});
    var second = std.crypto.hash.Blake3.init(.{});
    const prior = try readCompared(alloc, previous, null, limits, null, &first);
    const next = try readCompared(alloc, file, &prior, limits, null, &second);
    var before_indexes: q.Hash = undefined;
    var after_indexes: q.Hash = undefined;
    first.final(&before_indexes);
    second.final(&after_indexes);
    if (!std.mem.eql(u8, &before_indexes, &after_indexes) or prior.assets.count() != next.assets.count()) return error.ReconciliationRequired;
    var assets = prior.assets.keyIterator();
    while (assets.next()) |digest| if (!next.assets.contains(digest.*)) return error.ReconciliationRequired;
    if (!std.mem.eql(q.Id, prior.reading.items, next.reading.items)) return error.StructuralEdit;
    const a = try s.Fields.parse(try c.parse(prior.chunks.get(1).?.payload), 0x7ffe);
    const b = try s.Fields.parse(try c.parse(next.chunks.get(1).?.payload), 0x7ffe);
    for ([_]usize{ 3, 4, 5, 6, 7, 9, 10, 13, 14 }) |key| {
        const left = a.slots[key].?;
        const right = b.slots[key].?;
        if (left.n != right.n or !std.mem.eql(u8, left.body, right.body)) return error.SourceChanged;
    }
    if (changes.len > limits.nodes) return error.ResourceLimit;
    var pending = std.AutoHashMap(q.Id, *const Change).init(alloc);
    for (changes) |*change| {
        const entry = try pending.getOrPut(change.node);
        if (entry.found_existing) return error.Conflict;
        entry.value_ptr.* = change;
    }
    for (prior.reading.items) |id| {
        const old = prior.nodes.get(id).?.record;
        const new = next.nodes.get(id).?.record;
        const before = old.contentHash();
        const after = new.contentHash();
        if (std.mem.eql(u8, &before, &after)) continue;
        const change = (pending.fetchRemove(id) orelse return error.ReconciliationRequired).value;
        if (!std.mem.eql(u8, &before, &change.before) or !std.mem.eql(u8, &after, &change.after)) return error.ReconciliationRequired;
        if (old.kind != new.kind or !std.mem.eql(u8, old.children.body, new.children.body)) return error.StructuralEdit;
    }
    if (pending.count() != 0) return error.ReconciliationRequired;
}
