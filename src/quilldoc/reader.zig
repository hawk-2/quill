const std = @import("std");
const q = @import("root.zig");
const w = q.wire;
const bad = error.InvalidFormat;
const limit = error.ResourceLimit;
const Allocator = std.mem.Allocator;

/// A source represents one immutable object. Remote adapters must pin a strong
/// validator or generation and reject mismatched responses before returning.
pub const Source = struct {
    size: u64,
    context: *const anyopaque,
    readFn: *const fn (*const anyopaque, u64, []u8) Error!usize,

    pub const Error = error{ Io, RevisionChanged };

    pub fn read(self: Source, offset: u64, dst: []u8) Error!void {
        if (offset > self.size or dst.len > self.size - offset) return error.Io;
        if (dst.len != 0 and try self.readFn(self.context, offset, dst) != dst.len) return error.Io;
    }

    pub fn bytes(data: []const u8) Source {
        return .{ .size = data.len, .context = data.ptr, .readFn = copy };
    }

    fn copy(ctx: *const anyopaque, offset: u64, dst: []u8) Error!usize {
        const data: [*]const u8 = @ptrCast(ctx);
        @memcpy(dst, data[@intCast(offset)..][0..dst.len]);
        return dst.len;
    }

    /// The caller retains the file and keeps its handle alive.
    pub fn file(handle: *const std.fs.File) Error!Source {
        return .{ .size = handle.getEndPos() catch return error.Io, .context = handle, .readFn = pread };
    }

    fn pread(ctx: *const anyopaque, offset: u64, dst: []u8) Error!usize {
        const handle: *const std.fs.File = @ptrCast(@alignCast(ctx));
        return handle.preadAll(dst, offset) catch return error.Io;
    }
};

/// Only map immutable local files protected against concurrent truncation.
pub const Mapping = struct {
    data: []align(std.heap.page_size_min) const u8,

    pub fn init(handle: std.fs.File, max_bytes: usize) !Mapping {
        const size = handle.getEndPos() catch return error.Io;
        if (size < 128) return bad;
        if (size > max_bytes) return limit;
        const data = std.posix.mmap(null, @intCast(size), std.posix.PROT.READ, .{ .TYPE = .PRIVATE }, handle.handle, 0) catch return error.Io;
        return .{ .data = data };
    }

    pub fn deinit(self: *Mapping) void {
        std.posix.munmap(self.data);
        self.* = undefined;
    }
};

/// A reader owns the directory and borrows one immutable source and exclusive
/// cache storage. Successful reads return caller-owned bytes. No whole-file
/// validation is implied. Use a separate reader for each concurrent consumer.
pub const Reader = struct {
    source: Source,
    header: w.Header,
    directory: []const u8,
    allocator: Allocator,
    cache: []u8,
    slots: [8]Slot = @splat(.{}),
    cursor: usize = 0,
    next: usize = 0,

    const Slot = struct { id: u32 = 0, start: usize = 0, end: usize = 0 };

    pub fn open(allocator: Allocator, source: Source, limits: w.Limits, cache: []u8) !Reader {
        if (source.size < 128) return bad;
        var prefix: [128]u8 = undefined;
        try source.read(0, &prefix);
        const h = try w.Header.parse(&prefix, source.size, limits);
        const size = std.math.cast(usize, h.size - h.directory_offset) orelse return limit;
        const dir = allocator.alloc(u8, size) catch return limit;
        errdefer allocator.free(dir);
        try source.read(h.directory_offset, dir);
        w.verifyDirectory(allocator, h, dir, limits) catch |err| switch (err) {
            error.OutOfMemory => return limit,
            else => return err,
        };
        var pad: [7]u8 = undefined;
        const gap = pad[0..w.padding(h.length)];
        try source.read(h.length, gap);
        if (!std.mem.allEqual(u8, gap, 0)) return bad;
        return .{ .source = source, .header = h, .directory = dir, .allocator = allocator, .cache = cache };
    }

    pub fn deinit(self: *Reader) void {
        self.allocator.free(self.directory);
        self.* = undefined;
    }

    pub fn entry(self: *const Reader, id: u32) !w.Entry {
        var lo: usize = 0;
        var hi = self.directory.len / 64;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const record = self.directory[mid * 64 ..][0..64];
            switch (std.math.order(w.read(u32, record), id)) {
                .lt => lo = mid + 1,
                .gt => hi = mid,
                .eq => return w.Entry.parse(record),
            }
        }
        return error.UnresolvedReference;
    }

    fn remember(self: *Reader, id: u32, data: []const u8) void {
        if (data.len > self.cache.len) return;
        if (data.len > self.cache.len - self.cursor) self.cursor = 0;
        const end = self.cursor + data.len;
        for (&self.slots) |*slot| {
            if (slot.start < end and self.cursor < slot.end) slot.id = 0;
        }
        @memcpy(self.cache[self.cursor..end], data);
        self.slots[self.next] = .{ .id = id, .start = self.cursor, .end = end };
        self.next = (self.next + 1) % self.slots.len;
        self.cursor = end;
    }

    /// Buffers must not overlap each other, the cache or the source. Scratch
    /// holds the stored range including alignment and any Zstandard workspace.
    pub fn read(self: *Reader, id: u32, kind: q.writer.Kind, output: []u8, scratch: []u8) ![]const u8 {
        const e = try self.entry(id);
        if (e.kind != @intFromEnum(kind)) return error.UnresolvedReference;
        if (e.codec > 1) return error.Unsupported;
        if (e.decoded > output.len) return limit;
        const dst = output[0..@intCast(e.decoded)];
        for (self.slots) |slot| {
            if (slot.id != id) continue;
            @memcpy(dst, self.cache[slot.start..slot.end]);
            return dst;
        }
        const len: usize = @intCast(e.stored);
        const required = len + w.padding(e.stored);
        if (required > scratch.len) return limit;
        try self.source.read(e.offset, scratch[0..required]);
        if (!std.mem.allEqual(u8, scratch[len..required], 0)) return bad;
        var fixed = std.heap.FixedBufferAllocator.init(scratch[required..]);
        try e.decode(fixed.allocator(), scratch[0..len], dst);
        self.remember(id, dst);
        return dst;
    }
};
