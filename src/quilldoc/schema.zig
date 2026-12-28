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

const Fields = struct {
    slots: [19]?c.Item = @splat(null),
    fn parse(item: c.Item, allowed: u32) !Fields {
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
    fn get(f: *const Fields, i: usize, kind: c.Major) !c.Item {
        const val = f.slots[i] orelse return bad;
        try val.expect(kind);
        return val;
    }
    fn number(f: *const Fields, i: usize) !u64 {
        return (try f.get(i, .uint)).n;
    }
    fn text(f: *const Fields, i: usize) ![]const u8 {
        return (try f.get(i, .text)).body;
    }
    fn id(f: *const Fields, i: usize) !q.Id {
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
        if (f.slots[3] != null or kind == .problem or kind == .subproblem) _ = try f.text(3);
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
                _ = try f.text(16);
                _ = try f.text(17);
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
    kind: enum(u8) { replaced = 1, split, merged, deleted },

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
