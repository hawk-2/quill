const std = @import("std");
const q = @import("root.zig");
const w = q.wire;
const utf = @cImport({
    @cInclude("utf8proc.h");
});
const bad = error.InvalidFormat;

pub const Kind = enum(u16) { node = 1, page, problem, structure, passage, asset, provenance, reading };
const Cursor = struct {
    b: []const u8,
    fn take(self: *Cursor, len: usize) ![]const u8 {
        if (len > self.b.len) return bad;
        const val = self.b[0..len];
        self.b = self.b[len..];
        return val;
    }
    fn number(self: *Cursor) !u32 {
        return w.read(u32, try self.take(4));
    }
    fn id(self: *Cursor) ![]const u8 {
        const val = try self.take(16);
        if (!q.validId(val[0..16].*)) return bad;
        return val;
    }
    fn label(self: *Cursor) ![]const u8 {
        const len = try self.number();
        const s = try self.take(len);
        try checkLabel(s);
        return s;
    }
};

pub fn checkLabel(s: []const u8) !void {
    if (s.len > 4096) return bad;
    for (s) |byte| if (byte >= 128) return checkNfc(s);
}

fn checkNfc(s: []const u8) !void {
    var scratch: [4096 * 4 + 1]i32 = undefined;
    const flags = utf.UTF8PROC_COMPOSE | utf.UTF8PROC_STABLE;
    const n = utf.utf8proc_decompose(s.ptr, @intCast(s.len), &scratch, scratch.len - 1, flags);
    if (n < 0 or n >= scratch.len) return bad;
    const size = utf.utf8proc_reencode(&scratch, n, flags);
    if (size != s.len or !std.mem.eql(u8, s, std.mem.asBytes(&scratch)[0..s.len])) return bad;
}

pub fn checkPath(path: []const u8) !void {
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return bad;
        for (part, 0..) |b, i| if (b == '%' and !std.mem.startsWith(u8, part[i..], "%2F") and !std.mem.startsWith(u8, part[i..], "%25")) return bad;
    }
}

pub const Key = struct {
    first: []const u8 = "",
    second: []const u8 = "",
    number: u64 = 0,

    pub fn parse(kind: Kind, bytes: []const u8) !Key {
        var c = Cursor{ .b = bytes };
        var key = Key{};
        switch (kind) {
            .node, .problem, .structure, .provenance => key.first = try c.id(),
            .page, .passage => key.first = try c.label(),
            .asset => key.first = try c.take(32),
            .reading => key.number = w.read(u64, try c.take(8)),
        }
        if (kind == .page or kind == .problem) key.second = try c.label();
        if (kind == .passage) try checkPath(key.first);
        if (kind != .node and kind != .reading) key.number = try c.number();
        if (c.b.len != 0) return bad;
        return key;
    }
    pub fn order(a: Key, b: Key) std.math.Order {
        const first = std.mem.order(u8, a.first, b.first);
        if (first != .eq) return first;
        const second = std.mem.order(u8, a.second, b.second);
        if (second != .eq) return second;
        return std.math.order(a.number, b.number);
    }
};

fn checkValue(kind: Kind, b: []const u8) !void {
    var c = Cursor{ .b = b };
    switch (kind) {
        .node => {
            if (try c.number() == 0) return bad;
            const offset = try c.number();
            const len = try c.number();
            if (len < 25 or offset > 1 << 20 or len > (1 << 20) - offset) return bad;
        },
        .structure, .reading => _ = try c.id(),
        else => {
            const count = try c.number();
            if (count == 0 or count > c.b.len / 4) return bad;
            for (0..count) |_| switch (kind) {
                .page, .passage => {
                    _ = try c.id();
                    const start = try c.number();
                    const end = try c.number();
                    if (start > end or (end == 0xffffffff and start != 0)) return bad;
                },
                .problem => _ = try c.id(),
                .asset => if (try c.number() == 0) return bad,
                .provenance => {
                    if (try c.number() == 0) return bad;
                    const page = try c.number();
                    const start = try c.number();
                    const end = try c.number();
                    switch (try c.number()) {
                        1 => if (page != 0xffffffff or start > end) return bad,
                        2 => if (start != 0 or end != 0) return bad,
                        else => return bad,
                    }
                },
                else => unreachable,
            };
        },
    }
    if (c.b.len != 0) return bad;
}

fn header(kind: Kind, b: []const u8) !u32 {
    if (b.len < 8 or w.read(u16, b) != @intFromEnum(kind)) return bad;
    if (w.read(u16, b[2..]) != 1) return error.Unsupported;
    return w.read(u32, b[4..]);
}

pub const Descriptor = struct { chunk: u32, fence: []const u8 };
pub const Root = struct {
    kind: Kind,
    descriptors: []Descriptor,

    /// Descriptor storage belongs to the caller. Fence slices borrow b.
    pub fn parse(kind: Kind, b: []const u8, storage: []Descriptor) !Root {
        if (b.len > 16 << 20) return bad;
        const count = try header(kind, b);
        if (count > (b.len - 8) / 8) return bad;
        if (count > storage.len) return error.ResourceLimit;
        var c = Cursor{ .b = b[8..] };
        var prev: ?Key = null;
        for (storage[0..count]) |*d| {
            const id = try c.number();
            if (id == 0) return bad;
            const len = try c.number();
            const fence = try c.take(len);
            const key = try Key.parse(kind, fence);
            if (prev) |p| if (p.order(key) != .lt) return bad;
            d.* = .{ .chunk = id, .fence = fence };
            prev = key;
        }
        if (c.b.len != 0) return bad;
        return .{ .kind = kind, .descriptors = storage[0..count] };
    }

    pub fn select(self: Root, target: Key) !?Descriptor {
        return self.descriptors[try self.selectIndex(target) orelse return null];
    }

    pub fn selectIndex(self: Root, target: Key) !?usize {
        var lo: usize = 0;
        var hi = self.descriptors.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const key = try Key.parse(self.kind, self.descriptors[mid].fence);
            if (key.order(target) == .gt) hi = mid else lo = mid + 1;
        }
        return if (lo == 0) null else lo - 1;
    }
};

pub const Pair = struct { key: []const u8, value: []const u8 };
pub const Page = struct {
    kind: Kind,
    bytes: []const u8,
    count: u32,

    pub fn parse(kind: Kind, b: []const u8, fence: []const u8) !Page {
        if (b.len > 65536) return bad;
        const count = try header(kind, b);
        if (count == 0 or count > (b.len - 8) / 16) return bad;
        var arena = Cursor{ .b = b[8 + count * 16 ..] };
        var prev: ?Key = null;
        for (0..count) |i| {
            const slot = b[8 + 16 * i ..];
            if (w.read(u32, slot) != b.len - arena.b.len) return bad;
            const bytes = try arena.take(w.read(u32, slot[4..]));
            if (i == 0 and !std.mem.eql(u8, bytes, fence)) return bad;
            const key = try Key.parse(kind, bytes);
            if (prev) |p| if (p.order(key) != .lt) return bad;
            prev = key;
            if (w.read(u32, slot[8..]) != b.len - arena.b.len) return bad;
            try checkValue(kind, try arena.take(w.read(u32, slot[12..])));
        }
        if (arena.b.len != 0) return bad;
        return .{ .kind = kind, .bytes = b, .count = count };
    }

    pub fn at(self: Page, i: usize) ?Pair {
        if (i >= self.count) return null;
        const slot = self.bytes[8 + i * 16 ..];
        const start = w.read(u32, slot);
        const mid = w.read(u32, slot[8..]);
        return .{ .key = self.bytes[start..mid], .value = self.bytes[mid..][0..w.read(u32, slot[12..])] };
    }
    pub fn lowerBound(self: Page, target: Key) !?Pair {
        var lo: usize = 0;
        var hi: usize = self.count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const pair = self.at(mid).?;
            switch ((try Key.parse(self.kind, pair.key)).order(target)) {
                .lt => lo = mid + 1,
                .gt => hi = mid,
                .eq => return pair,
            }
        }
        return self.at(lo);
    }

    pub fn find(self: Page, target: Key) !?[]const u8 {
        const pair = try self.lowerBound(target) orelse return null;
        return if ((try Key.parse(self.kind, pair.key)).order(target) == .eq) pair.value else null;
    }
};

test "numeric order, NFC and escaped paths" {
    const a = try Key.parse(.reading, "\xff\x00\x00\x00\x00\x00\x00\x00");
    const b = try Key.parse(.reading, "\x00\x01\x00\x00\x00\x00\x00\x00");
    try std.testing.expectEqual(std.math.Order.lt, a.order(b));
    try checkNfc("café");
    try std.testing.expectError(bad, checkNfc("cafe\u{301}"));
    try checkPath("a%2Fb/c%25");
    try std.testing.expectError(bad, checkPath("a//b"));
}

fn begin(dst: []u8, kind: Kind, count: usize) !void {
    if (dst.len < 8 or count > std.math.maxInt(u32)) return error.ResourceLimit;
    w.put(u16, dst, @intFromEnum(kind));
    w.put(u16, dst[2..], 1);
    w.put(u32, dst[4..], @intCast(count));
}

pub fn writeRoot(dst: []u8, kind: Kind, descriptors: []const Descriptor) ![]const u8 {
    try begin(dst, kind, descriptors.len);
    const limit = @min(dst.len, 16 << 20);
    var off: usize = 8;
    var prev: ?Key = null;
    for (descriptors) |d| {
        if (d.chunk == 0) return bad;
        if (limit - off < 8 or d.fence.len > limit - off - 8) return error.ResourceLimit;
        const key = try Key.parse(kind, d.fence);
        if (prev) |p| if (p.order(key) != .lt) return bad;
        prev = key;
        w.put(u32, dst[off..], d.chunk);
        w.put(u32, dst[off + 4 ..], @intCast(d.fence.len));
        off += 8;
        @memcpy(dst[off..][0..d.fence.len], d.fence);
        off += d.fence.len;
    }
    return dst[0..off];
}

pub fn writePage(dst: []u8, kind: Kind, pairs: []const Pair) ![]const u8 {
    if (pairs.len == 0) return bad;
    try begin(dst, kind, pairs.len);
    const limit = @min(dst.len, 65536);
    if (pairs.len > (limit - 8) / 16) return error.ResourceLimit;
    var off = 8 + 16 * pairs.len;
    for (pairs, 0..) |pair, i| {
        const slot = dst[8 + 16 * i ..];
        inline for (.{ pair.key, pair.value }, 0..) |bytes, j| {
            if (bytes.len > limit - off) return error.ResourceLimit;
            w.put(u32, slot[8 * j ..], @intCast(off));
            w.put(u32, slot[8 * j + 4 ..], @intCast(bytes.len));
            @memcpy(dst[off..][0..bytes.len], bytes);
            off += bytes.len;
        }
    }
    _ = try Page.parse(kind, dst[0..off], pairs[0].key);
    return dst[0..off];
}
