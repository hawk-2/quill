const std = @import("std");
const c = @cImport({
    @cDefine("ZSTD_STATIC_LINKING_ONLY", "1");
    @cInclude("zstd.h");
});

fn checkFrame(src: []const u8, decoded: usize) !void {
    var header: c.ZSTD_frameHeader = undefined;
    if (c.ZSTD_getFrameHeader(&header, src.ptr, src.len) != 0 or header.frameType != c.ZSTD_frame or
        header.dictID != 0 or header.windowSize > 4 * 1024 * 1024) return error.InvalidFormat;
    if (c.ZSTD_findFrameCompressedSize(src.ptr, src.len) != src.len) return error.InvalidFormat;
    if (header.frameContentSize != std.math.maxInt(u64) and header.frameContentSize != decoded) return error.InvalidFormat;
}

/// Caller verifies the stored hash and chunk size limit first and owns the output.
pub fn decodeAlloc(alloc: std.mem.Allocator, src: []const u8, decoded: usize) ![]u8 {
    try checkFrame(src, decoded);
    const dst = alloc.alloc(u8, decoded) catch return error.ResourceLimit;
    errdefer alloc.free(dst);
    try decompress(alloc, src, dst);
    return dst;
}

/// Call after verifying the stored hash. Both buffers are caller-owned.
pub fn decode(alloc: std.mem.Allocator, src: []const u8, dst: []u8) !void {
    try checkFrame(src, dst.len);
    try decompress(alloc, src, dst);
}

fn decompress(alloc: std.mem.Allocator, src: []const u8, dst: []u8) !void {
    const work = alloc.alignedAlloc(u8, .@"8", c.ZSTD_estimateDCtxSize()) catch return error.ResourceLimit;
    defer alloc.free(work);
    const ctx = c.ZSTD_initStaticDCtx(work.ptr, work.len) orelse return error.ResourceLimit;
    const size = c.ZSTD_decompressDCtx(ctx, dst.ptr, dst.len, src.ptr, src.len);
    if (c.ZSTD_isError(size) != 0 or size != dst.len) return error.InvalidFormat;
}

pub fn encode(alloc: std.mem.Allocator, src: []const u8, dst: []u8) ![]const u8 {
    if (dst.len < c.ZSTD_compressBound(src.len)) return error.ResourceLimit;
    const work = alloc.alignedAlloc(u8, .@"8", c.ZSTD_estimateCCtxSize(6)) catch return error.ResourceLimit;
    defer alloc.free(work);
    const ctx = c.ZSTD_initStaticCCtx(work.ptr, work.len) orelse return error.ResourceLimit;
    const size = c.ZSTD_compressCCtx(ctx, dst.ptr, dst.len, src.ptr, src.len, 6);
    if (c.ZSTD_isError(size) != 0) return error.CompressionFailed;
    return dst[0..size];
}

test "one standard frame only" {
    var buf: [256]u8 = undefined;
    var out: [5]u8 = undefined;
    const stored = try encode(std.testing.allocator, "quill", &buf);
    try decode(std.testing.allocator, stored, &out);
    try std.testing.expectEqualStrings("quill", &out);
    try std.testing.expectError(error.InvalidFormat, decode(std.testing.allocator, stored, out[0..4]));
    @memcpy(buf[stored.len..][0..stored.len], stored);
    try std.testing.expectError(error.InvalidFormat, decode(std.testing.allocator, buf[0 .. stored.len * 2], &out));
    try std.testing.expectError(error.InvalidFormat, decode(std.testing.allocator, buf[0 .. stored.len + 1], &out));
    try std.testing.expectError(error.InvalidFormat, decode(std.testing.allocator, &.{ 0x50, 0x2a, 0x4d, 0x18, 0, 0, 0, 0 }, &out));
    try std.testing.expectError(error.InvalidFormat, decode(std.testing.allocator, &.{ 0x28, 0xb5, 0x2f, 0xfd, 0, 104, 1, 0, 0 }, &out));
}

test "codec workspaces respect caller allocation limits" {
    var tiny: [8]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&tiny);
    var buf: [256]u8 = undefined;
    var out: [5]u8 = undefined;
    try std.testing.expectError(error.ResourceLimit, encode(fixed.allocator(), "quill", &buf));
    const stored = try encode(std.testing.allocator, "quill", &buf);
    try std.testing.expectError(error.ResourceLimit, decode(fixed.allocator(), stored, &out));
}

test "validate frame window and content size before reserving output" {
    const t = std.testing;
    // Single raw last block with one byte, no frame content size.
    var frame = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0, 96, 9, 0, 0, 'Q' };
    const exact = try decodeAlloc(t.allocator, &frame, 1);
    defer t.allocator.free(exact);
    try t.expectEqualStrings("Q", exact);
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    try t.expectError(error.ResourceLimit, decodeAlloc(fixed.allocator(), &frame, 1));
    try t.expectError(error.InvalidFormat, decodeAlloc(t.allocator, &frame, 2));
    frame[5] = 97; // First representable window above 4 MiB.
    try t.expectError(error.InvalidFormat, decodeAlloc(fixed.allocator(), &frame, 1));
    var buf: [128]u8 = undefined;
    const sized = try encode(t.allocator, "quill", &buf);
    try t.expectError(error.InvalidFormat, decodeAlloc(fixed.allocator(), sized, 4));
}
