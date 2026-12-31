//! Immutable revisions. Input records are in preorder, with persistent
//! IDs already assigned. All temporary storage uses the caller's allocator.
const std = @import("std");
const q = @import("quilldoc");
const ix = q.index;
const put = q.wire.put;
const Allocator = std.mem.Allocator;
pub const source = @import("source.zig");

pub const Anchor = union(enum) {
    page: struct { source: u32, ordinal: u32 },
    bytes: struct { source: u32, start: u32, end: u32 },
};

pub const PageSpan = struct { namespace: []const u8, label: []const u8, start: u32 = 0, end: u32 = 0xffffffff };
pub const Input = struct {
    record: []const u8,
    assets: []const []const u8 = &.{},
    anchors: []const Anchor = &.{},
    passage: ?[]const u8 = null,
    pages: []const PageSpan = &.{},
    scopes: []const q.Id = &.{},
};

const Entry = struct {
    sort: ix.Key,
    pair: ix.Pair,
    fn less(_: void, l: Entry, r: Entry) bool {
        return l.sort.order(r.sort) == .lt;
    }
};
const Index = struct {
    entries: std.ArrayList(Entry) = .empty,
    pages: std.ArrayList(ix.Descriptor) = .empty,

    fn partition(self: *Index, a: Allocator, next: *u32) !void {
        std.mem.sort(Entry, self.entries.items, {}, Entry.less);
        var remaining: usize = 0;
        for (self.entries.items) |entry| {
            const pair = entry.pair;
            const size = 16 +| pair.key.len +| pair.value.len;
            if (size > 65536 - 8) return error.ResourceLimit;
            if (size > remaining) {
                try self.pages.append(a, .{ .chunk = next.*, .fence = pair.key });
                next.* = try std.math.add(u32, next.*, 1);
                remaining = 65536 - 8;
            }
            remaining -= size;
        }
    }

    fn write(self: Index, w: *q.writer.Writer, kind: ix.Kind, buf: []u8, pairs: []ix.Pair) !void {
        var cursor: usize = 0;
        for (self.pages.items, 0..) |page, i| {
            var count: usize = 0;
            while (cursor < self.entries.items.len) {
                const entry = self.entries.items[cursor];
                if (i + 1 < self.pages.items.len and entry.pair.key.ptr == self.pages.items[i + 1].fence.ptr) break;
                if (count == pairs.len) return error.ResourceLimit;
                pairs[count] = entry.pair;
                count += 1;
                cursor += 1;
            }
            try w.append(page.chunk, .index_page, .raw, try ix.writePage(buf, kind, pairs[0..count]));
        }
    }
};

const Builder = struct {
    a: Allocator,
    indexes: [8]Index = .{Index{}} ** 8,
    pages: Groups = .empty,
    problems: Groups = .empty,
    const Groups = std.StringArrayHashMapUnmanaged(std.ArrayList(u8));
    fn assets(b: *Builder, inputs: []const Input, next: *u32) ![]const []const u8 {
        var seen: std.AutoHashMapUnmanaged(q.Hash, void) = .empty;
        var chunks: std.ArrayList([]const u8) = .empty;
        for (inputs) |input| {
            for (input.assets) |bytes| {
                if (bytes.len == 0) return error.InvalidFormat;
                const digest = q.hash(bytes);
                if ((try seen.getOrPut(b.a, digest)).found_existing) continue;
                var key: [36]u8 = undefined;
                @memcpy(key[0..32], &digest);
                var remaining = bytes;
                var segment: u32 = 0;
                while (remaining.len > 0) : (segment += 1) {
                    put(u32, key[32..], segment);
                    const count = @min(16000, std.math.divCeil(usize, remaining.len, 4 << 20) catch unreachable);
                    const list = try b.a.alloc(u8, 4 + count * 4);
                    put(u32, list, @intCast(count));
                    for (0..count) |j| {
                        put(u32, list[4 + j * 4 ..], next.*);
                        next.* = try std.math.add(u32, next.*, 1);
                        const n = @min(4 << 20, remaining.len);
                        try chunks.append(b.a, remaining[0..n]);
                        remaining = remaining[n..];
                    }
                    try b.add(.asset, &key, list);
                }
            }
        }
        return chunks.items;
    }

    fn group(b: *Builder, groups: *Groups, prefix: []const u8, label: []const u8, part: []const u8) !void {
        try ix.checkLabel(label);
        const key = try b.a.alloc(u8, prefix.len + 4 + label.len);
        @memcpy(key[0..prefix.len], prefix);
        put(u32, key[prefix.len..], @intCast(label.len));
        @memcpy(key[prefix.len + 4 ..], label);
        const entry = try groups.getOrPut(b.a, key);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.appendSlice(b.a, part);
    }

    fn flush(b: *Builder, kind: ix.Kind, groups: Groups, width: usize) !void {
        for (groups.keys(), groups.values()) |prefix, values| {
            const key = try b.a.alloc(u8, prefix.len + 4);
            @memcpy(key[0..prefix.len], prefix);
            var it = std.mem.window(u8, values.items, width * 2000, width * 2000);
            var segment: u32 = 0;
            while (it.next()) |part| : (segment += 1) {
                put(u32, key[prefix.len..], segment);
                const list = try b.a.alloc(u8, 4 + part.len);
                put(u32, list, @intCast(part.len / width));
                @memcpy(list[4..], part);
                try b.add(kind, key, list);
            }
        }
    }

    fn span(b: *Builder, id: q.Id, page: PageSpan) !void {
        try ix.checkLabel(page.namespace);
        var prefix: [4100]u8 = undefined;
        put(u32, &prefix, @intCast(page.namespace.len));
        @memcpy(prefix[4..][0..page.namespace.len], page.namespace);
        var value: [24]u8 = undefined;
        @memcpy(value[0..16], &id);
        put(u32, value[16..], page.start);
        put(u32, value[20..], page.end);
        try b.group(&b.pages, prefix[0 .. page.namespace.len + 4], page.label, &value);
    }

    fn add(b: *Builder, kind: ix.Kind, key: []const u8, value: []const u8) !void {
        const stable = try b.a.dupe(u8, key);
        try b.indexes[@intFromEnum(kind) - 1].entries.append(b.a, .{
            .sort = try ix.Key.parse(kind, stable),
            .pair = .{ .key = stable, .value = try b.a.dupe(u8, value) },
        });
    }

    fn provenance(b: *Builder, id: q.Id, anchors: []const Anchor) !void {
        var pos: usize = 0;
        var segment: u32 = 0;
        while (pos < anchors.len) : (segment += 1) {
            const count = @min(3000, anchors.len - pos);
            var key: [20]u8 = undefined;
            @memcpy(key[0..16], &id);
            put(u32, key[16..], segment);
            const bytes = try b.a.alloc(u8, 4 + 20 * count);
            @memset(bytes, 0);
            put(u32, bytes, @intCast(count));
            for (anchors[pos..][0..count], 0..) |anchor, i| {
                const dst = bytes[4 + 20 * i ..];
                switch (anchor) {
                    .page => |p| {
                        put(u32, dst, p.source);
                        put(u32, dst[4..], p.ordinal);
                        dst[16] = 2;
                    },
                    .bytes => |s| {
                        put(u32, dst, s.source);
                        put(u32, dst[4..], 0xffffffff);
                        put(u32, dst[8..], s.start);
                        put(u32, dst[12..], s.end);
                        dst[16] = 1;
                    },
                }
            }
            try b.add(.provenance, &key, bytes);
            pos += count;
        }
    }

    fn node(b: *Builder, input: Input, ordinal: usize, chunk: u32, offset: usize, ends: []u32) !void {
        const rec = try q.schema.Record.parse(input.record, ends);
        var loc: [12]u8 = undefined;
        put(u32, &loc, chunk);
        put(u32, loc[4..], @intCast(offset));
        put(u32, loc[8..], @intCast(input.record.len));
        try b.add(.node, &rec.id, &loc);
        var order: [8]u8 = undefined;
        put(u64, &order, ordinal);
        try b.add(.reading, &order, &rec.id);
        var children = rec.children.children();
        for (0..rec.children.n) |i| {
            var key: [20]u8 = undefined;
            @memcpy(key[0..16], &rec.id);
            put(u32, key[16..], @intCast(i));
            try b.add(.structure, &key, (try children.next()).body);
        }
        try b.provenance(rec.id, input.anchors);
        if (rec.kind == .page_boundary) {
            const f = try q.schema.Fields.parse(try q.cbor.parse(rec.payload), 0x700fe);
            try b.span(rec.id, .{ .namespace = try f.text(16), .label = try f.text(17) });
        }
        for (input.pages) |page| try b.span(rec.id, page);
        if (input.scopes.len != 0) {
            const f = try q.schema.Fields.parse(try q.cbor.parse(rec.payload), 0x100fe);
            for (input.scopes) |scope| try b.group(&b.problems, &scope, try f.text(3), &rec.id);
        }
        if (input.passage) |path| {
            try ix.checkPath(path);
            if (path.len > 4096) return error.ResourceLimit;
            const key = try b.a.alloc(u8, path.len + 8);
            put(u32, key, @intCast(path.len));
            @memcpy(key[4..][0..path.len], path);
            put(u32, key[4 + path.len ..], 0);
            var value = [_]u8{0} ** 28;
            put(u32, &value, 1);
            @memcpy(value[4..20], &rec.id);
            put(u32, value[24..], 0xffffffff);
            try b.add(.passage, key, &value);
        }
    }
};

pub fn initial(w: *q.writer.Writer, metadata: q.writer.Metadata, inputs: []const Input, scratch: []u8, limits: q.validate.Limits) ![]const u8 {
    if (metadata.previous != null or metadata.maps.len != 0 or inputs.len == 0) return error.InvalidFormat;
    return build(w, metadata, inputs, &.{}, scratch, limits);
}

/// An approved correction preserves logical node IDs. Emit explicit identity
/// replacements for changed records so context-based reanchoring can run.
pub fn corrected(w: *q.writer.Writer, metadata: q.writer.Metadata, inputs: []const Input, previous: []const u8, changes: []const q.validate.Change, scratch: []u8, limits: q.validate.Limits) ![]const u8 {
    if (metadata.previous == null or metadata.maps.len != 0 or inputs.len == 0 or changes.len == 0 or changes.len > inputs.len) return error.InvalidFormat;
    const result = try build(w, metadata, inputs, changes, scratch, limits);
    try q.validate.sameNodes(previous, result, changes, scratch, limits);
    return result;
}

// Each canonical identity mapping occupies 41 bytes or less.
const map_capacity = 24000;

fn build(w: *q.writer.Writer, metadata: q.writer.Metadata, inputs: []const Input, changes: []const q.validate.Change, scratch: []u8, limits: q.validate.Limits) ![]const u8 {
    if (inputs.len > limits.nodes) return error.ResourceLimit;
    var arena = std.heap.ArenaAllocator.init(w.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = Builder{ .a = a };
    var m = metadata;
    const map_ids = try a.alloc(u32, try std.math.divCeil(usize, changes.len, map_capacity));
    for (map_ids, 10..) |*id, i| id.* = @intCast(i);
    m.maps = map_ids;
    const first_semantic: u32 = @intCast(10 + map_ids.len);
    m.indexes = .{ 2, 3, 4, 5, 6, 7, 8, 9 };
    try q.writer.manifest(w, m);
    const ends = try a.alloc(u32, limits.run_depth);
    var chunk: u32 = first_semantic;
    var used: usize = 0;
    var breaks: std.ArrayList(usize) = .empty;
    for (inputs, 0..) |input, i| {
        if (used != 0 and used +| input.record.len > 256 * 1024) {
            try breaks.append(a, i);
            chunk = try std.math.add(u32, chunk, 1);
            used = 0;
        }
        try b.node(input, i, chunk, used, ends);
        used += input.record.len;
    }
    try breaks.append(a, inputs.len);
    try b.flush(.page, b.pages, 24);
    try b.flush(.problem, b.problems, 16);
    var next = try std.math.add(u32, chunk, 1);
    const chunks = try b.assets(inputs, &next);
    var capacity: usize = 65536;
    for (&b.indexes) |*index| {
        try index.partition(a, &next);
        var size: usize = 8;
        for (index.pages.items) |d| size +|= 8 + d.fence.len;
        if (size > 16 << 20) return error.ResourceLimit;
        capacity = @max(capacity, size);
    }
    if (next - 1 > limits.layout.entries or next - 1 > w.directory.len / 64) return error.ResourceLimit;
    const buf = try a.alloc(u8, @max(capacity, 1 << 20));
    for (&b.indexes, 1..) |*index, k| try w.append(@intCast(k + 1), .index_root, .raw, try ix.writeRoot(buf, @enumFromInt(k), index.pages.items));
    if (changes.len > 0) {
        const mappings = try a.alloc(q.writer.Mapping, @min(changes.len, map_capacity));
        for (map_ids, 0..) |id, i| {
            const remaining = changes[i * map_capacity ..];
            const batch = remaining[0..@min(remaining.len, map_capacity)];
            for (batch, mappings[0..batch.len]) |*change, *mapping| mapping.* = .{ .old = change.node, .replacements = @as(*const [1]q.Id, @ptrCast(&change.node)), .kind = .replaced };
            try w.append(id, .revision, .raw, try q.writer.revisionMap(buf, mappings[0..batch.len]));
        }
    }
    var start: usize = 0;
    for (breaks.items, first_semantic..) |end, id| {
        used = 0;
        for (inputs[start..end]) |input| {
            @memcpy(buf[used..][0..input.record.len], input.record);
            used += input.record.len;
        }
        try w.append(@intCast(id), .semantic, .zstd, buf[0..used]);
        start = end;
    }
    for (chunks, 0..) |bytes, i| try w.append(chunk + 1 + @as(u32, @intCast(i)), .asset, .raw, bytes);
    const pairs = try a.alloc(ix.Pair, 4096);
    for (&b.indexes, 1..) |*index, k| try index.write(w, @enumFromInt(k), buf, pairs);
    _ = arena.reset(.free_all);
    return if (changes.len == 0) w.finish(scratch, limits) else w.finishLayout();
}

test "persisted identities produce byte-identical indexed revisions" {
    const a = std.testing.allocator;
    const ids = comptime [_]q.Id{ fixtureId(4), fixtureId(3), fixtureId(2), fixtureId(1) };
    const m = q.writer.Metadata{ .root = ids[2], .title = "Study", .authors = &.{}, .edition = "", .language = "en", .rights = "Synthetic fixture", .indexes = undefined, .sources = &.{.{ .id = 1, .label = "chapter.xhtml", .digest = q.hash("Quill"), .media_type = "application/xhtml+xml", .uri = null }} };
    var root: [64]u8 = undefined;
    var leaf: [64]u8 = undefined;
    const inputs = [_]Input{
        .{ .record = try q.schema.writeRecord(&root, ids[2], .document, "\xa2\x01\x81\x50" ++ ids[3] ++ "\x02\x60", &.{}) },
        .{ .record = try q.schema.writeRecord(&leaf, ids[3], .paragraph, "\xa2\x01\x80\x02\x65Quill", &.{}), .passage = "chapter/p", .assets = &.{ "abc", "abc" }, .anchors = &.{.{ .bytes = .{ .source = 1, .start = 0, .end = 5 } }} },
    };
    var dir: [4096]u8 = undefined;
    var first: [8192]u8 = undefined;
    var second: [8192]u8 = undefined;
    const scratch = try a.alloc(u8, 4 << 20);
    defer a.free(scratch);
    var w = q.writer.Writer{ .output = &first, .allocator = a, .directory = &dir, .document = ids[0], .revision = ids[1] };
    const file = try initial(&w, m, &inputs, scratch, .{});
    w = .{ .output = &second, .allocator = a, .directory = &dir, .document = ids[0], .revision = ids[1] };
    try std.testing.expectEqualSlices(u8, file, try initial(&w, m, &inputs, scratch, .{}));
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(file), .{}, &.{});
    defer reader.deinit();
    const memory = try a.alloc(u8, 1 << 20);
    defer a.free(memory);
    var query = try q.query.Query.init(&reader, memory, scratch, .{});
    const spans = try query.passage("chapter/p");
    try std.testing.expectEqual(1, spans.len);
    try std.testing.expectEqualStrings("Quill", spans[0].text());
    var asset: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try query.asset(q.hash("abc"), &asset));
}

fn fixtureId(i: u32) q.Id {
    var id = q.Id{ 1, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 0 };
    put(u32, id[12..], i);
    return id;
}

test "structural page, scoped exercise and page provenance survive packing" {
    const a = std.testing.allocator;
    const boundary = comptime fixtureId(4);
    const problem = comptime fixtureId(5);
    var root: [128]u8 = undefined;
    var page: [128]u8 = undefined;
    var exercise: [128]u8 = undefined;
    const anchors = [_]Anchor{.{ .page = .{ .source = 1, .ordinal = 3 } }};
    const inputs = [_]Input{
        .{ .record = try q.schema.writeRecord(&root, fixtureId(3), .document, &([_]u8{ 0xa2, 1, 0x82, 0x50 } ++ boundary ++ [_]u8{0x50} ++ problem ++ [_]u8{ 2, 0x60 }), &.{}) },
        .{ .record = try q.schema.writeRecord(&page, boundary, .page_boundary, "\xa5\x01\x80\x02\x60\x10\x64body\x11\x62" ++ "12" ++ "\x12\x03", &.{}), .anchors = &anchors },
        .{ .record = try q.schema.writeRecord(&exercise, problem, .problem, "\xa4\x01\x80\x02\x63Add\x03\x61" ++ "7" ++ "\x10\x80", &.{}), .anchors = &anchors, .scopes = &.{boundary}, .pages = &.{.{ .namespace = "body", .label = "12" }} },
    };
    const metadata = q.writer.Metadata{ .title = "Math", .authors = &.{}, .root = fixtureId(3), .edition = "", .language = "en", .rights = "Synthetic", .indexes = undefined, .sources = &.{.{ .id = 1, .digest = q.hash("source"), .media_type = "application/pdf", .label = "Math", .uri = null }} };
    var dir: [4096]u8 = undefined;
    var output: [8192]u8 = undefined;
    const scratch = try a.alloc(u8, 4 << 20);
    defer a.free(scratch);
    var w = q.writer.Writer{ .output = &output, .allocator = a, .directory = &dir, .document = fixtureId(1), .revision = fixtureId(2) };
    const file = try initial(&w, metadata, &inputs, scratch, .{});
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(file), .{}, &.{});
    defer reader.deinit();
    const memory = try a.alloc(u8, 1 << 20);
    defer a.free(memory);
    var query = try q.query.Query.init(&reader, memory, scratch, .{});
    const spans = try query.page("body", "12");
    try std.testing.expectEqual(@as(?u32, 3), try query.sourceOrdinal(problem, q.hash("source")));
    try std.testing.expectEqual(@as(?u32, null), try query.sourceOrdinal(problem, q.hash("other")));
    try std.testing.expectEqual(@as(?u32, null), try query.sourceOrdinal(metadata.root, q.hash("source")));
    try std.testing.expectEqual(2, spans.len);
    try std.testing.expectEqualStrings("Add", spans[1].text());
    const result = try query.problems(boundary, "7");
    try std.testing.expectEqual(1, result.len);
    try std.testing.expectEqual(problem, result[0].id);
}

test "registration pins exact object generation and separates rights" {
    var info = source.Info{ .work = "Example", .edition = "I", .filename = "misleading.epub", .registered_ms = 1, .rights = .{ .evidence = "fixture", .ingest = true } };
    var snapshot = source.Snapshot{ .name = "fixture", .generation = 1, .bytes = "%PDF-1.4" };
    const operator = source.Operator{ .subject = "test", .can_ingest = true };
    try std.testing.expectError(error.PermissionDenied, source.Registration.register(info, .{ .subject = "test", .can_ingest = false }, snapshot, 64));
    const reg = try source.Registration.register(info, operator, snapshot, 64);
    try std.testing.expectEqual(.pdf, reg.format);
    try reg.verify(snapshot, 64);
    try std.testing.expectError(error.PermissionDenied, reg.rights.require(.inference));
    try std.testing.expectError(error.PermissionDenied, reg.rights.require(.distribute));
    try std.testing.expectError(error.PermissionDenied, reg.rights.require(.download));
    snapshot.generation = 2;
    try std.testing.expectError(error.SourceChanged, reg.verify(snapshot, 64));
    snapshot.generation = 1;
    snapshot.bytes = "%PDF-1.5";
    try std.testing.expectError(error.SourceChanged, reg.verify(snapshot, 64));
    info.rights.evidence = " ";
    try std.testing.expectError(error.PermissionDenied, source.Registration.register(info, operator, snapshot, 64));
}

pub const Field = union(enum) { text: []const u8, number: u64, bytes: []const u8 };
pub const Run = struct { start: usize, end: usize, kind: enum(u8) { emphasis = 1, strong, code, superscript, subscript, reference }, target: ?q.Id = null };

/// Encode consecutive type-specific fields beginning at key 16. The returned
/// record owns its payload and does not borrow the reusable encoding buffer.
pub fn record(a: Allocator, buf: []u8, id: q.Id, kind: q.schema.NodeType, children: []const q.Id, text: []const u8, extra: []const Field) ![]u8 {
    return richRecord(a, buf, id, kind, children, text, extra, &.{}, &.{});
}
pub fn richRecord(a: Allocator, buf: []u8, id: q.Id, kind: q.schema.NodeType, children: []const q.Id, text: []const u8, extra: []const Field, runs: []const Run, ends: []u32) ![]u8 {
    if (extra.len > 3) return error.InvalidFormat;
    var enc = q.cbor.Encoder{ .dst = buf };
    try enc.head(.map, 2 + extra.len + @as(usize, @intFromBool(runs.len != 0)));
    try enc.head(.uint, 1);
    try enc.head(.array, children.len);
    for (children) |child| try enc.string(.bytes, &child);
    try enc.head(.uint, 2);
    try enc.string(.text, text);
    if (runs.len != 0) {
        try enc.head(.uint, 7);
        try enc.head(.array, runs.len);
        for (runs) |run| {
            try enc.head(.map, if (run.target == null) 3 else 4);
            try enc.head(.uint, 1);
            try enc.head(.uint, run.start);
            try enc.head(.uint, 2);
            try enc.head(.uint, run.end);
            try enc.head(.uint, 3);
            try enc.head(.uint, @intFromEnum(run.kind));
            if (run.target) |target| {
                try enc.head(.uint, 4);
                try enc.string(.bytes, &target);
            }
        }
    }
    for (extra, 16..) |field, key| {
        try enc.head(.uint, key);
        switch (field) {
            .text => |s| try enc.string(.text, s),
            .bytes => |s| try enc.string(.bytes, s),
            .number => |n| try enc.head(.uint, n),
        }
    }
    const payload = try enc.finish();
    if (payload.len > (1 << 20) - 24) return error.ResourceLimit;
    const out = try a.alloc(u8, payload.len + 24);
    errdefer a.free(out);
    _ = try q.schema.writeRecord(out, id, kind, payload, ends);
    return out;
}
