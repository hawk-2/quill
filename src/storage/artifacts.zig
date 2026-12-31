const std = @import("std");
const Artifact = @import("../catalog/publication.zig").Artifact;
pub const Store = struct {
    context: *anyopaque,
    read: *const fn (*anyopaque, Artifact, u64, []u8) anyerror!Receipt,

    pub const Receipt = struct { generation: u64, offset: u64, total: u64, count: usize };

    /// Re-read the pinned generation in bounded ranges before recording a checkpoint.
    pub fn verify(self: Store, artifact: Artifact, scratch: []u8, limit: u64) !void {
        try artifact.check();
        if (scratch.len == 0 or artifact.bytes > limit) return error.ArtifactLimit;
        var hash = std.crypto.hash.Blake3.init(.{});
        var offset: u64 = 0;
        while (offset < artifact.bytes) {
            const part = scratch[0..@min(scratch.len, artifact.bytes - offset)];
            try self.range(artifact, offset, part);
            hash.update(part);
            offset += part.len;
        }
        var digest: [32]u8 = undefined;
        hash.final(&digest);
        if (!std.mem.eql(u8, &digest, &artifact.digest)) return error.Integrity;
    }

    pub fn range(self: Store, artifact: Artifact, offset: u64, dst: []u8) !void {
        try artifact.check();
        if (dst.len == 0 or offset > artifact.bytes or dst.len > artifact.bytes - offset) return error.BadRange;
        const reply = try self.read(self.context, artifact, offset, dst);
        if (reply.generation != artifact.generation or reply.total != artifact.bytes or reply.offset != offset or reply.count != dst.len) return error.SourceChanged;
    }
};

pub const Range = struct {
    first: u64,
    last: u64,
    pub fn parse(header: ?[]const u8, total: u64, limit: usize) !Range {
        const value = header orelse return error.BadRange;
        if (!std.mem.startsWith(u8, value, "bytes=") or total == 0 or value.len > 48) return error.BadRange;
        const dash = std.mem.indexOfScalar(u8, value, '-') orelse return error.BadRange;
        const first = try number(value[6..dash]);
        const last = try number(value[dash + 1 ..]);
        if (first > last or last >= total or last - first >= limit) return error.BadRange;
        return .{ .first = first, .last = last };
    }
    fn number(s: []const u8) !u64 {
        if (s.len == 0) return error.BadRange;
        for (s) |b| if (!std.ascii.isDigit(b)) return error.BadRange;
        return std.fmt.parseInt(u64, s, 10) catch return error.BadRange;
    }
};
