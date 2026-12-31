const std = @import("std");
const q = @import("root.zig");
const ix = q.index;
const w = q.wire;
const s = q.schema;
const bad = error.InvalidFormat;
const limit = error.ResourceLimit;
const missing = error.UnresolvedReference;

pub const Exercise = struct {
    statement: s.Record,
    instructions: []const s.Record,
    descendants: []const s.Record,
    assets: []const q.Hash,
};

pub const Span = struct {
    record: s.Record,
    start: u32,
    end: u32,

    pub fn text(self: Span) []const u8 {
        return if (self.end == 0xffffffff) self.record.text else self.record.text[self.start..self.end];
    }
};

/// One bounded lookup session. All record and span views borrow arena. Reclaim
/// the entire arena at once after dropping the session and its results. Scratch
/// is reused for each range request and must be separate from arena and cache.
pub const Query = struct {
    reader: *q.reader.Reader,
    fixed: std.heap.FixedBufferAllocator,
    scratch: []u8,
    remaining: usize,
    scan_budget: u64,
    depth: usize,
    nodes: usize,
    manifest: s.Manifest = undefined,
    chunks: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    roots: [8]?ix.Root = @splat(null),
    run_ends: []u32 = &.{},

    pub fn init(reader: *q.reader.Reader, arena: []u8, scratch: []u8, limits: q.validate.Limits) !Query {
        var self = Query{ .reader = reader, .fixed = std.heap.FixedBufferAllocator.init(arena), .scratch = scratch, .remaining = limits.references, .scan_budget = limits.semantic_scan_bytes, .nodes = limits.nodes, .depth = limits.tree_depth };
        const raw = try self.chunk(1, .manifest);
        const ids = self.fixed.allocator().alloc(u32, raw.len / 32) catch return limit;
        self.manifest = try s.Manifest.parse(raw, reader.header, ids);
        self.fixed.allocator().free(ids);
        self.run_ends = self.fixed.allocator().alloc(u32, limits.run_depth) catch return limit;
        return self;
    }

    fn chunk(self: *Query, id: u32, kind: q.writer.Kind) ![]const u8 {
        if (self.remaining == 0) return limit;
        self.remaining -= 1;
        const entry = try self.reader.entry(id);
        if (entry.kind != @intFromEnum(kind)) return missing;
        if (self.chunks.get(id)) |bytes| return bytes;
        const alloc = self.fixed.allocator();
        const buf = alloc.alloc(u8, @intCast(entry.decoded)) catch return limit;
        const bytes = try self.reader.read(id, kind, buf, self.scratch);
        self.chunks.put(alloc, id, bytes) catch return limit;
        return bytes;
    }

    fn root(self: *Query, kind: ix.Kind) !ix.Root {
        const i = @intFromEnum(kind) - 1;
        if (self.roots[i]) |r| return r;
        const data = try self.chunk(self.manifest.indexes[i], .index_root);
        if (data.len < 8) return bad;
        const count = w.read(u32, data[4..]);
        if (count > (data.len - 8) / 8 or count > self.reader.directory.len / 64) return bad;
        const desc = self.fixed.allocator().alloc(ix.Descriptor, count) catch return limit;
        const r = try ix.Root.parse(kind, data, desc);
        self.roots[i] = r;
        return r;
    }

    fn absent(kind: ix.Kind, target: ix.Key, next: ix.Key) !?[]const u8 {
        // If a later segment exists, the missing segment is a malformed gap.
        if (kind != .node and std.mem.eql(u8, target.first, next.first) and std.mem.eql(u8, target.second, next.second)) return bad;
        return null;
    }

    fn lookup(self: *Query, kind: ix.Kind, key: ix.Key) !?[]const u8 {
        const r = try self.root(kind);
        if (r.descriptors.len == 0) return null;
        const i = try r.selectIndex(key) orelse return absent(kind, key, try ix.Key.parse(kind, r.descriptors[0].fence));
        const d = r.descriptors[i];
        const page_data = try self.chunk(d.chunk, .index_page);
        if (page_data.len > self.scan_budget) return limit;
        self.scan_budget -= page_data.len;
        const index_page = try ix.Page.parse(kind, page_data, d.fence);
        if (i + 1 < r.descriptors.len) {
            const last = try ix.Key.parse(kind, index_page.at(index_page.count - 1).?.key);
            const next = try ix.Key.parse(kind, r.descriptors[i + 1].fence);
            if (last.order(next) != .lt) return bad;
        }
        if (try index_page.lowerBound(key)) |pair| {
            const found = try ix.Key.parse(kind, pair.key);
            if (found.order(key) == .eq) return pair.value;
            return absent(kind, key, found);
        }
        if (i + 1 == r.descriptors.len) return null;
        return absent(kind, key, try ix.Key.parse(kind, r.descriptors[i + 1].fence));
    }

    pub fn node(self: *Query, id: q.Id) !s.Record {
        if (!q.validId(id)) return bad;
        const v = try self.lookup(.node, .{ .first = &id }) orelse return missing;
        const data = try self.chunk(w.read(u32, v), .semantic);
        const offset = w.read(u32, v[4..]);
        const len = w.read(u32, v[8..]);
        if (offset > data.len or len > data.len - offset) return bad;
        if (offset + len > self.scan_budget) return limit;
        self.scan_budget -= offset + len;
        return recordAt(data, offset, len, id, self.run_ends);
    }

    /// Only the immediate predecessor's IDs are meaningful in these maps.
    /// Return null for no explicit mapping. Deleted nodes have an empty list.
    pub fn mapping(self: *Query, prior: q.Id, old: q.Id) !?s.Revision {
        if (!q.validId(old) or !std.mem.eql(u8, &prior, &(self.manifest.previous orelse return error.RevisionMismatch))) return error.RevisionMismatch;
        var result: ?s.Revision = null;
        var maps = self.manifest.maps.children();
        while (maps.rest.len > 0) {
            const id: u32 = @intCast((try maps.next()).n);
            const bytes = try self.chunk(id, .revision);
            if (bytes.len > self.scan_budget) return limit;
            self.scan_budget -= bytes.len;
            const array = try q.cbor.parse(bytes);
            try array.expect(.array);
            var it = array.children();
            while (it.rest.len > 0) {
                if (self.remaining == 0) return limit;
                self.remaining -= 1;
                const change = try s.Revision.parse(try it.next());
                if (!std.mem.eql(u8, &old, &change.old)) continue;
                if (result != null) return bad;
                result = change;
            }
        }
        return result;
    }

    pub fn page(self: *Query, namespace: []const u8, label: []const u8) ![]const Span {
        try ix.checkLabel(namespace);
        try ix.checkLabel(label);
        return self.spans(.page, .{ .first = namespace, .second = label });
    }

    pub fn passage(self: *Query, path: []const u8) ![]const Span {
        try ix.checkLabel(path);
        try ix.checkPath(path);
        return self.spans(.passage, .{ .first = path });
    }

    fn spans(self: *Query, kind: ix.Kind, target: ix.Key) ![]const Span {
        var result: std.ArrayList(Span) = .empty;
        var key = target;
        while (try self.lookup(kind, key)) |v| : (key.number += 1) {
            var it = std.mem.window(u8, v[4..], 24, 24);
            while (it.next()) |bytes| {
                const record = try self.node(bytes[0..16].*);
                const start = w.read(u32, bytes[16..]);
                const end = w.read(u32, bytes[20..]);
                if (end != 0xffffffff and (!s.boundary(record.text, start) or !s.boundary(record.text, end))) return bad;
                if (kind == .page) {
                    if (result.items.len == 0 and record.kind != .page_boundary) return bad;
                    if (record.kind == .page_boundary) {
                        const fields = try s.Fields.parse(try q.cbor.parse(record.payload), 0x7fffe);
                        if (end != 0xffffffff or !std.mem.eql(u8, key.first, try fields.text(16)) or !std.mem.eql(u8, key.second, try fields.text(17))) return bad;
                    }
                }
                result.append(self.fixed.allocator(), .{ .record = record, .start = start, .end = end }) catch return limit;
            }
        }
        return result.items;
    }

    /// Only a single physical page from the authorized PDF can be paired
    /// with a whole node. Never infer this from a printed page label.
    pub fn sourceOrdinal(self: *Query, id: q.Id, digest: q.Hash) !?u32 {
        _ = try self.node(id);
        var target = ix.Key{ .first = &id };
        var ordinal: ?u32 = null;
        var source_id: ?u32 = null;
        while (try self.lookup(.provenance, target)) |value| : (target.number = std.math.add(u64, target.number, 1) catch return limit) {
            var it = std.mem.window(u8, value[4..], 20, 20);
            while (it.next()) |anchor| {
                if (w.read(u32, anchor[16..]) != 2) return null;
                const source = w.read(u32, anchor);
                const page_number = w.read(u32, anchor[4..]);
                if (page_number == 0xffffffff) return null;
                if (source_id != null and (source_id != source or ordinal != page_number)) return null;
                source_id = source;
                ordinal = page_number;
            }
        }
        if (source_id == null) return null;
        if (self.manifest.sources.body.len > self.scan_budget) return limit;
        self.scan_budget -= self.manifest.sources.body.len;
        var sources = self.manifest.sources.children();
        for (0..self.manifest.sources.n) |_| {
            const source = try s.Source.parse(try sources.next());
            if (source.id != source_id) continue;
            if (!std.mem.eql(u8, source.media_type, "application/pdf") or !std.mem.eql(u8, &source.digest, &digest)) return null;
            return ordinal;
        }
        return missing;
    }

    pub fn problems(self: *Query, scope: q.Id, label: []const u8) ![]const s.Record {
        try ix.checkLabel(label);
        switch ((try self.node(scope)).kind) {
            .document => if (!std.mem.eql(u8, &scope, &self.manifest.root)) return bad,
            .section, .exercise_set, .page_boundary => {},
            else => return bad,
        }
        var result: std.ArrayList(s.Record) = .empty;
        var key = ix.Key{ .first = &scope, .second = label };
        while (try self.lookup(.problem, key)) |v| : (key.number += 1) {
            var it = std.mem.window(u8, v[4..], 16, 16);
            while (it.next()) |bytes| {
                const record = try self.node(bytes[0..16].*);
                if (record.kind != .problem and record.kind != .subproblem) return bad;
                const f = try s.Fields.parse(try q.cbor.parse(record.payload), 0x7fffe);
                if (!std.mem.eql(u8, label, try f.text(3))) return bad;
                result.append(self.fixed.allocator(), record) catch return limit;
            }
        }
        return result.items;
    }

    /// Resolve a selected statement and its explicit dependencies. Return asset
    /// IDs in encounter order so large media can be fetched individually.
    pub fn exercise(self: *Query, id: q.Id) !Exercise {
        const statement = try self.node(id);
        if (statement.kind != .problem and statement.kind != .subproblem) return bad;
        const alloc = self.fixed.allocator();
        var instructions: std.ArrayList(s.Record) = .empty;
        var descendants: std.ArrayList(s.Record) = .empty;
        var assets: std.ArrayList(q.Hash) = .empty;
        const fields = try s.Fields.parse(try q.cbor.parse(statement.payload), 0x7fffe);
        if (fields.slots[16]) |ids| {
            var it = ids.children();
            while (it.rest.len != 0) {
                const record = try self.node((try it.next()).body[0..16].*);
                if (record.kind != .shared_instructions) return missing;
                instructions.append(alloc, record) catch return limit;
                try self.assetsOf(record, &assets);
            }
        }
        try self.assetsOf(statement, &assets);

        const Frame = struct { parent: q.Id, children: q.cbor.Cursor, ordinal: u32 = 0 };
        var stack: std.ArrayList(Frame) = .empty;
        var seen: std.AutoHashMapUnmanaged(q.Id, void) = .empty;
        if (self.depth == 0 or self.nodes == 0) return limit;
        seen.put(alloc, id, {}) catch return limit;
        stack.append(alloc, .{ .parent = id, .children = statement.children.children() }) catch return limit;
        while (stack.items.len != 0) {
            const frame = &stack.items[stack.items.len - 1];
            if (frame.children.rest.len == 0) {
                _ = stack.pop();
                continue;
            }
            if (stack.items.len >= self.depth or seen.count() >= self.nodes) return limit;
            const child = (try frame.children.next()).body[0..16].*;
            if ((seen.getOrPut(alloc, child) catch return limit).found_existing) return bad;
            const indexed = try self.lookup(.structure, .{ .first = &frame.parent, .number = frame.ordinal }) orelse return missing;
            if (!std.mem.eql(u8, &child, indexed)) return bad;
            frame.ordinal += 1;
            const record = try self.node(child);
            try self.assetsOf(record, &assets);
            descendants.append(alloc, record) catch return limit;
            stack.append(alloc, .{ .parent = child, .children = record.children.children() }) catch return limit;
        }
        return .{ .statement = statement, .instructions = instructions.items, .descendants = descendants.items, .assets = assets.items };
    }

    fn assetsOf(self: *Query, record: s.Record, assets: *std.ArrayList(q.Hash)) !void {
        const fields = try s.Fields.parse(try q.cbor.parse(record.payload), 0x7fffe);
        if (fields.slots[6]) |refs| {
            var it = refs.children();
            while (it.rest.len != 0) try self.addAsset((try it.next()).body[0..32].*, assets);
        }
        switch (record.kind) {
            .figure, .image, .diagram => try self.addAsset(fields.slots[16].?.body[0..32].*, assets),
            else => {},
        }
    }

    fn addAsset(self: *Query, digest: q.Hash, assets: *std.ArrayList(q.Hash)) !void {
        _ = try self.lookup(.asset, .{ .first = &digest }) orelse return missing;
        assets.append(self.fixed.allocator(), digest) catch return limit;
    }

    /// Returns inert bytes only after verifying the concatenated asset digest.
    pub fn asset(self: *Query, digest: q.Hash, out: []u8) ![]const u8 {
        var key = ix.Key{ .first = &digest };
        var used: usize = 0;
        while (try self.lookup(.asset, key)) |v| : (key.number += 1) {
            var it = std.mem.window(u8, v[4..], 4, 4);
            while (it.next()) |bytes| {
                const part = try self.chunk(w.read(u32, bytes), .asset);
                if (part.len > out.len - used) return limit;
                @memcpy(out[used..][0..part.len], part);
                used += part.len;
            }
        }
        if (used == 0) return missing;
        if (!std.mem.eql(u8, &digest, &q.hash(out[0..used]))) return error.Integrity;
        return out[0..used];
    }
};

pub fn recordAt(data: []const u8, offset: usize, len: usize, id: q.Id, run_ends: []u32) !s.Record {
    if (offset > data.len or len > data.len - offset) return bad;
    // Never allow an index to point inside another record's payload.
    var pos: usize = 0;
    while (pos < offset) {
        if (offset - pos < 25) return bad;
        const size = w.read(u32, data[pos..]);
        if (size < 25 or size > offset - pos) return bad;
        pos += size;
    }
    const record = try s.Record.parse(data[offset..][0..len], run_ends);
    if (!std.mem.eql(u8, &id, &record.id)) return bad;
    return record;
}
