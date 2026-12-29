const std = @import("std");
const q = @import("root.zig");
const c = q.cbor;
const w = q.wire;
const bad = error.InvalidFormat;

pub const NodeType = enum(u16) {
    document = 1,
    part,
    chapter,
    section,
    act,
    scene,
    heading,
    paragraph,
    quotation,
    verse,
    dialogue,
    inline_equation,
    display_equation,
    theorem,
    proof,
    exercise_set,
    problem,
    subproblem,
    shared_instructions,
    figure,
    diagram,
    image,
    table,
    table_row,
    table_cell,
    footnote,
    citation,
    cross_reference,
    page_boundary,
};

pub const Fields = struct {
    slots: [19]?c.Item = @splat(null),
    pub fn parse(item: c.Item, allowed: u32) !Fields {
        try item.expect(.map);
        var f = Fields{};
        var it = item.children();
        while (it.rest.len != 0) {
            const key = try it.next();
            try key.expect(.uint);
            const value = try it.next();
            if (key.n >= 128) continue;
            if (key.n >= f.slots.len or allowed & (@as(u32, 1) << @intCast(key.n)) == 0) return bad;
            f.slots[@intCast(key.n)] = value;
        }
        return f;
    }
    pub fn get(f: *const Fields, i: usize, kind: c.Major) !c.Item {
        const val = f.slots[i] orelse return bad;
        try val.expect(kind);
        return val;
    }
    pub fn number(f: *const Fields, i: usize) !u64 {
        return (try f.get(i, .uint)).n;
    }
    pub fn text(f: *const Fields, i: usize) ![]const u8 {
        return (try f.get(i, .text)).body;
    }
    pub fn id(f: *const Fields, i: usize) !q.Id {
        const value = try f.get(i, .bytes);
        try checkBytes(value, 16);
        return value.body[0..16].*;
    }
};

fn checkBytes(item: c.Item, size: usize) !void {
    try item.expect(.bytes);
    if (item.n != size or (size == 16 and !q.validId(item.body[0..16].*))) return bad;
}

fn byteList(item: c.Item, size: usize) !void {
    try item.expect(.array);
    var it = item.children();
    while (it.rest.len > 0) try checkBytes(try it.next(), size);
}

pub fn boundary(text: []const u8, pos: u64) bool {
    return pos == text.len or (pos < text.len and text[@intCast(pos)] & 0xc0 != 0x80);
}

fn validateRuns(runs: c.Item, text: []const u8, ends: []u32) !void {
    try runs.expect(.array);
    var it = runs.children();
    var n: usize = 0;
    var last: u64 = 0;
    while (it.rest.len > 0) {
        const f = try Fields.parse(try it.next(), 0x1e);
        const start = try f.number(1);
        const end = try f.number(2);
        const kind = try f.number(3);
        if (start < last or end <= start or !boundary(text, start) or !boundary(text, end)) return bad;
        if (kind < 1 or kind > 6) return bad;
        if (kind == 6) _ = try f.id(4) else if (f.slots[4] != null) return bad;
        while (n > 0 and ends[n - 1] <= start) n -= 1;
        if (n > 0 and ends[n - 1] < end) return bad;
        if (n == ends.len) return error.ResourceLimit;
        ends[n] = @intCast(end);
        n += 1;
        last = start;
    }
}

pub const Record = struct {
    kind: NodeType,
    id: q.Id,
    payload: []const u8,
    children: c.Item,
    text: []const u8,

    /// Validates one exact record. run_ends bounds live inline nesting.
    pub fn parse(b: []const u8, run_ends: []u32) !Record {
        if (b.len < 25 or b.len > 1 << 20 or w.read(u32, b) != b.len or !q.validId(b[8..24].*)) return bad;
        if (w.read(u16, b[6..]) != 1) return error.Unsupported;
        const kind = std.enums.fromInt(NodeType, w.read(u16, b[4..])) orelse return error.Unsupported;
        const extra: u32 = switch (kind) {
            .dialogue, .inline_equation, .display_equation, .problem, .table, .cross_reference => 0x10000,
            .table_cell => 0x30000,
            .figure, .diagram, .image, .page_boundary => 0x70000,
            else => 0,
        };
        const f = try Fields.parse(try c.parse(b[24..]), 0xfe | extra);
        const children = try f.get(1, .array);
        try byteList(children, 16);
        const text = try f.text(2);
        if (kind == .problem or kind == .subproblem) {
            try q.index.checkLabel(try f.text(3));
        } else if (f.slots[3] != null) _ = try f.text(3);
        if (f.slots[4] != null) _ = try f.text(4);
        if (f.slots[5]) |refs| try byteList(refs, 16);
        if (f.slots[6]) |refs| try byteList(refs, 32);
        if (f.slots[7]) |runs| try validateRuns(runs, text, run_ends);
        switch (kind) {
            .dialogue, .inline_equation, .display_equation => _ = try f.text(16),
            .problem => try byteList(try f.get(16, .array), 16),
            .figure, .diagram, .image => {
                try checkBytes(try f.get(16, .bytes), 32);
                _ = try f.text(17);
                _ = try f.text(18);
            },
            .table => _ = try f.number(16),
            .table_cell => if (try f.number(16) == 0 or try f.number(17) == 0) return bad,
            .cross_reference => _ = try f.id(16),
            .page_boundary => {
                if (text.len != 0 or children.n != 0) return bad;
                try q.index.checkLabel(try f.text(16));
                try q.index.checkLabel(try f.text(17));
                _ = try f.number(18);
            },
            else => {},
        }
        return .{ .kind = kind, .id = b[8..24].*, .payload = b[24..], .children = children, .text = text };
    }

    pub fn contentHash(r: Record) q.Hash {
        var prefix = [_]u8{ 0, 0, 1, 0 };
        w.put(u16, &prefix, @intFromEnum(r.kind));
        var digest = std.crypto.hash.Blake3.init(.{});
        digest.update(&prefix);
        digest.update(r.payload);
        var out: q.Hash = undefined;
        digest.final(&out);
        return out;
    }
};

pub fn writeRecord(dst: []u8, id: q.Id, kind: NodeType, payload: []const u8, run_ends: []u32) ![]const u8 {
    if (payload.len > (1 << 20) - 24) return bad;
    const len = payload.len + 24;
    if (dst.len < len) return error.ResourceLimit;
    w.put(u32, dst, @intCast(len));
    w.put(u16, dst[4..], @intFromEnum(kind));
    w.put(u16, dst[6..], 1);
    @memcpy(dst[8..24], &id);
    @memcpy(dst[24..len], payload);
    _ = try Record.parse(dst[0..len], run_ends);
    return dst[0..len];
}

pub const Revision = struct {
    old: q.Id,
    replacements: c.Item,
    kind: Kind,
    pub const Kind = enum(u8) { replaced = 1, split, merged, deleted };

    pub fn parse(item: c.Item) !Revision {
        const f = try Fields.parse(item, 0xe);
        const ids = try f.get(2, .array);
        try byteList(ids, 16);
        const kind = try f.number(3);
        switch (kind) {
            1, 3 => if (ids.n != 1) return bad,
            2 => if (ids.n < 2) return bad,
            4 => if (ids.n != 0) return bad,
            else => return bad,
        }
        return .{ .old = try f.id(1), .replacements = ids, .kind = @enumFromInt(kind) };
    }
};

test "payload registry rejects unknown required fields, broken inline nesting and missing problem labels" {
    const id = q.Id{ 0, 0, 0, 0, 0, 0, 112, 0, 128, 0, 0, 0, 0, 0, 0, 1 };
    var buf: [256]u8 = undefined;
    var ends: [4]u32 = undefined;
    const base = "\xa2\x01\x80\x02\x60";
    const doc = try Record.parse(try writeRecord(&buf, id, .document, base, &ends), &ends);
    try std.testing.expectEqual(q.hash("\x01\x00\x01\x00" ++ base), doc.contentHash());
    try std.testing.expectError(bad, writeRecord(&buf, id, .problem, base, &ends));
    try std.testing.expectError(bad, writeRecord(&buf, id, .document, "\xa3\x01\x80\x02\x60\x08\x00", &ends));
    _ = try writeRecord(&buf, id, .document, "\xa3\x01\x80\x02\x60\x18\x80\xf6", &ends);
    const runs = "\xa3\x01\x80\x02\x63abc\x07\x82\xa3\x01\x00\x02\x02\x03\x01\xa3\x01\x01\x02\x03\x03\x02";
    try std.testing.expectError(bad, writeRecord(&buf, id, .paragraph, runs, &ends));
    const deleted = "\xa3\x01\x50" ++ id ++ "\x02\x80\x03\x04";
    _ = try Revision.parse(try c.parse(deleted));
    try std.testing.expectError(bad, Revision.parse(try c.parse(deleted[0 .. deleted.len - 1] ++ "\x02")));
}

fn nonzero32(item: c.Item) !u32 {
    try item.expect(.uint);
    if (item.n == 0 or item.n > std.math.maxInt(u32)) return bad;
    return @intCast(item.n);
}

pub const Source = struct {
    id: u32,
    media_type: []const u8,
    digest: q.Hash,
    label: []const u8,
    uri: ?[]const u8,

    pub fn parse(item: c.Item) !Source {
        const f = try Fields.parse(item, 0x3e);
        const digest = try f.get(3, .bytes);
        try checkBytes(digest, 32);
        const uri = f.slots[5] orelse return bad;
        return .{ .id = try nonzero32(try f.get(1, .uint)), .media_type = try f.text(2), .digest = digest.body[0..32].*, .label = try f.text(4), .uri = if (uri.kind == .simple and uri.n == 22) null else try f.text(5) };
    }
};

pub const Manifest = struct {
    title: []const u8,
    authors: c.Item,
    edition: []const u8,
    language: []const u8,
    root: q.Id,
    indexes: [8]u32,
    sources: c.Item,
    rights: []const u8,
    previous: ?q.Id,
    maps: c.Item,
    publisher: []const u8,
    isbn: []const u8,

    /// Views borrow the manifest. Scratch holds one u32 per source during validation.
    pub fn parse(b: []const u8, h: w.Header, scratch: []u32) !Manifest {
        return parseFor(b, h.document, h.revision, scratch);
    }

    pub fn parseFor(b: []const u8, document: q.Id, revision: q.Id, scratch: []u32) !Manifest {
        if (b.len > 16 << 20) return bad;
        const f = try Fields.parse(try c.parse(b), 0x7ffe);
        if (!std.mem.eql(u8, &try f.id(1), &document) or !std.mem.eql(u8, &try f.id(2), &revision)) return bad;
        const authors = try f.get(4, .array);
        var it = authors.children();
        while (it.rest.len > 0) try (try it.next()).expect(.text);
        const roots = try f.get(8, .map);
        if (roots.n != 8) return bad;
        it = roots.children();
        var indexes: [8]u32 = undefined;
        for (&indexes, 1..) |*id, k| {
            if (try nonzero32(try it.next()) != k) return bad;
            id.* = try nonzero32(try it.next());
        }
        const sources = try f.get(9, .array);
        if (sources.n > scratch.len) return error.ResourceLimit;
        const ids = scratch[0..@intCast(sources.n)];
        it = sources.children();
        for (ids) |*id| id.* = (try Source.parse(try it.next())).id;
        std.mem.sortUnstable(u32, ids, {}, std.sort.asc(u32));
        for (ids, 0..) |id, i| if (i > 0 and ids[i - 1] == id) return bad;
        const prev = f.slots[11] orelse return bad;
        const previous = if (prev.kind == .simple and prev.n == 22) null else try f.id(11);
        if (previous) |prior| if (std.mem.eql(u8, &prior, &revision)) return bad;
        const maps = try f.get(12, .array);
        if (previous == null and maps.n != 0) return bad;
        it = maps.children();
        while (it.rest.len > 0) _ = try nonzero32(try it.next());
        const lang = try f.text(6);
        try @import("language.zig").check(lang);
        return .{ .title = try f.text(3), .authors = authors, .edition = try f.text(5), .language = lang, .root = try f.id(7), .indexes = indexes, .sources = sources, .rights = try f.text(10), .previous = previous, .maps = maps, .publisher = try f.text(13), .isbn = try f.text(14) };
    }
};

test "lookup labels require NFC while projection preserves original UTF-8 bytes" {
    const t = std.testing;
    const id = q.Id{ 0, 0, 0, 0, 0, 0, 112, 0, 128, 0, 0, 0, 0, 0, 0, 1 };
    var buf: [128]u8 = undefined;
    const decomposed = "e\u{301}";
    const base = "\xa4\x01\x80\x02\x63" ++ decomposed ++ "\x03";
    const good = base ++ "\x62é\x10\x80";
    const record = try Record.parse(try writeRecord(&buf, id, .problem, good, &.{}), &.{});
    try t.expectEqualStrings(decomposed, record.text);
    try t.expectError(bad, writeRecord(&buf, id, .problem, base ++ "\x63" ++ decomposed ++ "\x10\x80", &.{}));
    const page = "\xa5\x01\x80\x02\x60\x10\x61a\x11";
    try t.expectError(bad, writeRecord(&buf, id, .page_boundary, page ++ "\x63" ++ decomposed ++ "\x12\x00", &.{}));
    _ = try writeRecord(&buf, id, .page_boundary, page ++ "\x62é\x12\x00", &.{});
    try q.index.checkLabel("a" ** 4096);
    try t.expectError(bad, q.index.checkLabel("a" ** 4097));
}
