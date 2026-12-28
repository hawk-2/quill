const std = @import("std");
const mem = std.mem;

pub const Major = enum(u3) { uint, negative, bytes, text, array, map, tag, simple };
const Head = struct { kind: Major, n: u64 };
const Error = error{ InvalidFormat, ResourceLimit };

/// A borrowed item validated by parse. Child cursors never outlive the input.
pub const Item = struct {
    kind: Major,
    n: u64,
    body: []const u8,

    pub fn expect(self: Item, kind: Major) !void {
        if (self.kind != kind) return error.InvalidFormat;
    }
    pub fn children(self: Item) Cursor {
        return .{ .rest = self.body };
    }
};

pub const Cursor = struct {
    rest: []const u8,
    fn take(self: *Cursor, n: u64) Error![]const u8 {
        if (n > self.rest.len) return error.InvalidFormat;
        const bytes = self.rest[0..@intCast(n)];
        self.rest = self.rest[bytes.len..];
        return bytes;
    }
    fn head(self: *Cursor) Error!Head {
        const b = (try self.take(1))[0];
        const ai = b & 31;
        const n: u64 = switch (ai) {
            0...23 => ai,
            inline 24...27 => |i| blk: {
                const size = 1 << (i - 24);
                const value = mem.readInt(std.meta.Int(.unsigned, size * 8), (try self.take(size))[0..size], .big);
                if (value < minValue(size)) return error.InvalidFormat;
                break :blk value;
            },
            else => return error.InvalidFormat,
        };
        return .{ .kind = @enumFromInt(b >> 5), .n = n };
    }

    pub fn next(self: *Cursor) Error!Item {
        return self.scan(0);
    }
    fn scan(self: *Cursor, depth: u8) Error!Item {
        const h = try self.head();
        const body = self.rest;
        switch (h.kind) {
            .uint, .negative => {},
            .bytes, .text => {
                const data = try self.take(h.n);
                if (h.kind == .text and !std.unicode.utf8ValidateSlice(data)) return error.InvalidFormat;
            },
            .simple => if (h.n < 20 or h.n > 22) return error.InvalidFormat,
            .tag => return error.InvalidFormat,
            .array, .map => {
                if (depth >= 32) return error.ResourceLimit;
                if (h.n > self.rest.len) return error.InvalidFormat;
                var prev: []const u8 = &.{};
                for (0..@as(usize, @intCast(h.n))) |_| {
                    if (h.kind == .map) {
                        const start = self.rest;
                        _ = try self.scan(depth + 1);
                        const key = start[0 .. start.len - self.rest.len];
                        if (mem.order(u8, prev, key) != .lt) return error.InvalidFormat;
                        prev = key;
                    }
                    _ = try self.scan(depth + 1);
                }
            },
        }
        return .{ .kind = h.kind, .n = h.n, .body = body[0 .. body.len - self.rest.len] };
    }
};

fn minValue(comptime size: usize) u64 {
    return if (size == 1) 24 else 1 << (size * 4);
}

pub fn parse(bytes: []const u8) !Item {
    var cursor = Cursor{ .rest = bytes };
    const item = try cursor.next();
    if (cursor.rest.len != 0) return error.InvalidFormat;
    return item;
}

pub const Encoder = struct {
    dst: []u8,
    used: usize = 0,

    pub fn head(self: *Encoder, kind: Major, n: u64) !void {
        if (kind == .tag or (kind == .simple and (n < 20 or n > 22))) return error.InvalidFormat;
        const prefix = @as(u8, @intFromEnum(kind)) << 5;
        const dst = self.dst[self.used..];
        if (dst.len == 0) return error.ResourceLimit;
        if (n < 24) {
            dst[0] = prefix | @as(u8, @intCast(n));
            self.used += 1;
            return;
        }
        inline for (.{ 1, 2, 4, 8 }, 24..) |size, ai| {
            const T = std.meta.Int(.unsigned, size * 8);
            if (n <= std.math.maxInt(T)) {
                if (dst.len <= size) return error.ResourceLimit;
                dst[0] = prefix | @as(u8, @intCast(ai));
                mem.writeInt(T, dst[1..][0..size], @intCast(n), .big);
                self.used += 1 + size;
                return;
            }
        }
        unreachable;
    }

    pub fn string(self: *Encoder, kind: Major, bytes: []const u8) !void {
        if (kind != .bytes and kind != .text) return error.InvalidFormat;
        if (kind == .text and !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidFormat;
        try self.head(kind, bytes.len);
        if (bytes.len > self.dst.len - self.used) return error.ResourceLimit;
        @memcpy(self.dst[self.used..][0..bytes.len], bytes);
        self.used += bytes.len;
    }

    pub fn finish(self: Encoder) ![]const u8 {
        const encoded = self.dst[0..self.used];
        _ = try parse(encoded);
        return encoded;
    }
};

test "canonical lengths and big-endian integers" {
    var buf: [64]u8 = undefined;
    var enc = Encoder{ .dst = &buf };
    try enc.head(.array, 5);
    for ([_]u64{ 23, 24, 256, 65536, 1 << 32 }) |n| try enc.head(.uint, n);
    try std.testing.expectEqualSlices(u8, &.{ 0x85, 23, 24, 24, 25, 1, 0, 26, 0, 1, 0, 0, 27, 0, 0, 0, 1, 0, 0, 0, 0 }, try enc.finish());
}

test "reject nonpreferred, indefinite, invalid text, unsupported and unordered items" {
    for ([_][]const u8{ &.{ 24, 0 }, &.{ 25, 0, 24 }, &.{ 0x9f, 0xff }, &.{ 0x61, 0xff }, &.{ 0xc1, 1 }, &.{ 0xf9, 0, 0 }, &.{ 0xa2, 1, 0, 1, 1 }, &.{ 0xa2, 2, 1, 1, 0 }, &.{ 0, 0 }, &.{ 0x5b, 255, 255, 255, 255, 255, 255, 255, 255 } }) |b| try std.testing.expectError(error.InvalidFormat, parse(b));
    const deep = [_]u8{0x81} ** 33 ++ [_]u8{0xf6};
    try std.testing.expectError(error.ResourceLimit, parse(&deep));
    _ = try parse(deep[1..]);
}
