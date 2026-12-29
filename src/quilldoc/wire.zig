const std = @import("std");
const q = @import("root.zig");
const mem = std.mem;
pub const Limits = struct {
    file_bytes: u64 = 1 << 34,
    entries: u32 = 1 << 18,
    decoded_bytes: u64 = 1 << 34,
    scratch_bytes: usize = 16 << 20,
};

pub fn read(comptime T: type, b: []const u8) T {
    return mem.readInt(T, b[0..@sizeOf(T)], .little);
}
pub fn put(comptime T: type, b: []u8, n: T) void {
    mem.writeInt(T, b[0..@sizeOf(T)], n, .little);
}

pub const Header = struct {
    minor: u16 = 0,
    length: u32 = 128,
    document: q.Id,
    revision: q.Id,
    directory_hash: q.Hash,
    directory_offset: u64,
    size: u64,

    pub fn parse(b: []const u8, actual: u64, limits: Limits) !Header {
        if (b.len < 128 or !mem.eql(u8, b[0..8], "QUILLDOC")) return error.InvalidFormat;
        if (read(u16, b[8..]) != 1 or read(u64, b[16..]) != 0) return error.Unsupported;
        const minor = read(u16, b[10..]);
        const length = read(u32, b[12..]);
        if (length < 128 or (minor == 0 and (length != 128 or read(u64, b[24..]) != 0)) or read(u64, b[120..]) != 0) return error.InvalidFormat;
        const off = read(u64, b[40..]);
        const len = read(u64, b[48..]);
        if (read(u64, b[32..]) != actual or off < length or off % 8 != 0 or off > actual or len != actual - off or len == 0 or len % 64 != 0) return error.InvalidFormat;
        if (actual > limits.file_bytes or len / 64 > limits.entries) return error.ResourceLimit;
        if (!q.validId(b[56..72].*) or !q.validId(b[72..88].*)) return error.InvalidFormat;
        return .{ .minor = minor, .length = length, .document = b[56..72].*, .revision = b[72..88].*, .directory_hash = b[88..120].*, .directory_offset = off, .size = actual };
    }

    pub fn write(h: Header, b: *[128]u8) !void {
        if (h.minor != 0 or h.length != 128) return error.Unsupported;
        if (h.directory_offset > h.size) return error.InvalidFormat;
        @memset(b, 0);
        @memcpy(b[0..8], "QUILLDOC");
        put(u16, b[8..], 1);
        put(u32, b[12..], 128);
        put(u64, b[32..], h.size);
        put(u64, b[40..], h.directory_offset);
        put(u64, b[48..], h.size - h.directory_offset);
        @memcpy(b[56..72], &h.document);
        @memcpy(b[72..88], &h.revision);
        @memcpy(b[88..120], &h.directory_hash);
        _ = try parse(b, h.size, .{ .file_bytes = std.math.maxInt(u64), .entries = std.math.maxInt(u32) });
    }
};

pub const Entry = struct {
    id: u32,
    kind: u16,
    codec: u8,
    optional: bool = false,
    offset: u64,
    stored: u64,
    decoded: u64,
    digest: q.Hash,

    pub fn parse(b: *const [64]u8) !Entry {
        if (b[7] > 1) return error.InvalidFormat;
        const e = Entry{ .id = read(u32, b), .kind = read(u16, b[4..]), .codec = b[6], .optional = b[7] == 1, .offset = read(u64, b[8..]), .stored = read(u64, b[16..]), .decoded = read(u64, b[24..]), .digest = b[32..64].* };
        try e.check();
        return e;
    }

    pub fn check(e: Entry) !void {
        if (e.id == 0 or e.offset % 8 != 0 or e.offset < 128 or e.stored == 0 or e.decoded == 0) return error.InvalidFormat;
        if (e.codec == 0 and e.stored != e.decoded) return error.InvalidFormat;
        if (e.codec > 1 and !e.optional) return error.Unsupported;
        if (e.kind >= 1 and e.kind <= 3 and e.codec != 0) return error.InvalidFormat;
        const max: u64 = switch (e.kind) {
            1, 2 => 16 << 20,
            3 => 64 << 10,
            4, 6 => 1 << 20,
            5 => 4 << 20,
            else => if (e.optional) return else return error.Unsupported,
        };
        if (e.decoded > max or e.stored > max + (64 << 10)) return error.InvalidFormat;
    }

    pub fn write(e: Entry, b: *[64]u8) !void {
        try e.check();
        put(u32, b, e.id);
        put(u16, b[4..], e.kind);
        b[6] = e.codec;
        b[7] = @intFromBool(e.optional);
        put(u64, b[8..], e.offset);
        put(u64, b[16..], e.stored);
        put(u64, b[24..], e.decoded);
        @memcpy(b[32..64], &e.digest);
    }

    pub fn decode(e: Entry, alloc: mem.Allocator, src: []const u8, out: []u8) !void {
        try e.check();
        if (e.kind < 1 or e.kind > 6 or e.codec > 1) return error.Unsupported;
        if (src.len != e.stored or out.len != e.decoded) return error.InvalidFormat;
        if (!mem.eql(u8, &e.digest, &q.hash(src))) return error.Integrity;
        if (e.codec == 0) @memcpy(out, src) else try q.frame.decode(alloc, src, out);
    }
};

const Range = struct {
    start: u64,
    end: u64,
    fn before(_: void, a: Range, b: Range) bool {
        return a.start < b.start;
    }
};

/// Validate the complete directory for a parsed header. Stored bytes and padding
/// are checked separately when fetched, so large offsets stay 64-bit on WASM.
pub fn verifyDirectory(allocator: mem.Allocator, h: Header, dir: []const u8, limits: Limits) !void {
    if (h.directory_offset > h.size or dir.len != h.size - h.directory_offset or dir.len == 0 or dir.len % 64 != 0) return error.InvalidFormat;
    if (dir.len / 64 > limits.entries) return error.ResourceLimit;
    if (!mem.eql(u8, &h.directory_hash, &q.hash(dir))) return error.Integrity;
    if (dir.len / 64 > limits.scratch_bytes / @sizeOf(Range)) return error.ResourceLimit;
    const ranges = try allocator.alloc(Range, dir.len / 64);
    defer allocator.free(ranges);
    var last: u32 = 0;
    var budget = limits.decoded_bytes;
    for (ranges, 0..) |*r, i| {
        const e = try Entry.parse(dir[i * 64 ..][0..64]);
        if (e.id <= last or (i == 0 and (e.id != 1 or e.kind != 1))) return error.InvalidFormat;
        last = e.id;
        if (e.offset > h.directory_offset or e.stored > h.directory_offset - e.offset) return error.InvalidFormat;
        if (e.decoded > budget) return error.ResourceLimit;
        budget -= e.decoded;
        r.* = .{ .start = @intCast(e.offset), .end = @intCast(e.offset + e.stored) };
    }
    // Physical order is independent of chunk ID. Reject overlap before hashing ranges.
    mem.sortUnstable(Range, ranges, {}, Range.before);
    var end: u64 = h.length;
    for (ranges) |r| {
        if (r.start < end or r.start - end >= 8) return error.InvalidFormat;
        end = r.end;
    }
    if (h.directory_offset - end >= 8) return error.InvalidFormat;
}

pub fn padding(end: u64) usize {
    return @intCast((8 - end % 8) % 8);
}

fn checkPadding(file: []const u8, end: usize) !void {
    if (!mem.allEqual(u8, file[end..][0..padding(end)], 0)) return error.InvalidFormat;
}

/// Checks framing and stored hashes, not decoded semantics. Input remains borrowed.
pub fn verifyLayout(allocator: mem.Allocator, file: []const u8, limits: Limits) !Header {
    const h = try Header.parse(file, file.len, limits);
    const dir = file[@intCast(h.directory_offset)..];
    try verifyDirectory(allocator, h, dir, limits);
    try checkPadding(file, h.length);
    for (0..dir.len / 64) |i| {
        const e = try Entry.parse(dir[i * 64 ..][0..64]);
        const end: usize = @intCast(e.offset + e.stored);
        try checkPadding(file, end);
        if (!mem.eql(u8, &e.digest, &q.hash(file[@intCast(e.offset)..end]))) return error.Integrity;
    }
    return h;
}

/// Search only a verified directory.
pub fn findEntry(directory: []const u8, id: u32) !Entry {
    var lo: usize = 0;
    var hi = directory.len / 64;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const record = directory[mid * 64 ..][0..64];
        switch (std.math.order(read(u32, record), id)) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => return Entry.parse(record),
        }
    }
    return error.UnresolvedReference;
}
