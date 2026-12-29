const std = @import("std");
const q = @import("root.zig");
const w = q.wire;
pub const Kind = enum(u16) { manifest = 1, index_root, index_page, semantic, asset, revision };
pub const Codec = enum(u8) { raw, zstd };

/// Caller owns output and directory scratch. Input chunks must not alias either.
/// Only finish returns a framed file. Graph validation is a separate operation.
pub const Writer = struct {
    output: []u8,
    allocator: std.mem.Allocator,
    directory: []u8,
    document: q.Id,
    revision: q.Id,
    used: usize = 128,
    count: usize = 0,
    last: u32 = 0,

    pub fn append(self: *Writer, id: u32, kind: Kind, codec: Codec, bytes: []const u8) !void {
        if (id <= self.last or (self.count == 0 and (id != 1 or kind != .manifest))) return error.InvalidFormat;
        if (self.count >= self.directory.len / 64 or self.used > self.output.len) return error.ResourceLimit;
        var entry = w.Entry{ .id = id, .kind = @intFromEnum(kind), .codec = @intFromEnum(codec), .offset = self.used, .stored = bytes.len, .decoded = bytes.len, .digest = undefined };
        try entry.check();
        const dst = self.output[self.used..];
        if (dst.len < bytes.len and codec == .raw) return error.ResourceLimit;
        const stored = switch (codec) {
            .raw => blk: {
                @memcpy(dst[0..bytes.len], bytes);
                break :blk dst[0..bytes.len];
            },
            .zstd => try q.frame.encode(self.allocator, bytes, dst),
        };
        const padding = (8 - stored.len % 8) % 8;
        if (padding > dst.len - stored.len) return error.ResourceLimit;
        @memset(dst[stored.len..][0..padding], 0);
        entry.stored = stored.len;
        entry.digest = q.hash(stored);
        try entry.write(self.directory[self.count * 64 ..][0..64]);
        self.used += stored.len + padding;
        self.last = id;
        self.count += 1;
    }

    pub fn finish(self: *Writer) ![]const u8 {
        if (self.count == 0) return error.InvalidFormat;
        const dir = self.directory[0 .. self.count * 64];
        if (dir.len > self.output.len - self.used) return error.ResourceLimit;
        const h = w.Header{ .document = self.document, .revision = self.revision, .size = self.used + dir.len, .directory_offset = self.used, .directory_hash = q.hash(dir) };
        try h.write(self.output[0..128]);
        @memcpy(self.output[self.used..][0..dir.len], dir);
        return self.output[0 .. self.used + dir.len];
    }
};
