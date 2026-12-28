const std = @import("std");
const c = @cImport({
    @cDefine("ZSTD_STATIC_LINKING_ONLY", "1");
    @cInclude("zstd.h");
});

/// Call after verifying the stored hash. Both buffers are caller-owned.
pub fn decode(src: []const u8, dst: []u8) !void {
    var header: c.ZSTD_frameHeader = undefined;
    if (c.ZSTD_getFrameHeader(&header, src.ptr, src.len) != 0 or header.frameType != c.ZSTD_frame or
        header.dictID != 0 or header.windowSize > 4 * 1024 * 1024) return error.InvalidFormat;
    if (c.ZSTD_findFrameCompressedSize(src.ptr, src.len) != src.len) return error.InvalidFormat;
    if (header.frameContentSize != std.math.maxInt(u64) and header.frameContentSize != dst.len) return error.InvalidFormat;
    const size = c.ZSTD_decompress(dst.ptr, dst.len, src.ptr, src.len);
    if (c.ZSTD_isError(size) != 0 or size != dst.len) return error.InvalidFormat;
}

pub fn encode(src: []const u8, dst: []u8) ![]const u8 {
    if (dst.len < c.ZSTD_compressBound(src.len)) return error.ResourceLimit;
    const size = c.ZSTD_compress(dst.ptr, dst.len, src.ptr, src.len, 6);
    if (c.ZSTD_isError(size) != 0) return error.CompressionFailed;
    return dst[0..size];
}

test "one standard frame only" {
    var buf: [256]u8 = undefined;
    var out: [5]u8 = undefined;
    const stored = try encode("quill", &buf);
    try decode(stored, &out);
    try std.testing.expectEqualStrings("quill", &out);
    try std.testing.expectError(error.InvalidFormat, decode(stored, out[0..4]));
    @memcpy(buf[stored.len..][0..stored.len], stored);
    try std.testing.expectError(error.InvalidFormat, decode(buf[0 .. stored.len * 2], &out));
    try std.testing.expectError(error.InvalidFormat, decode(buf[0 .. stored.len + 1], &out));
    try std.testing.expectError(error.InvalidFormat, decode(&.{ 0x50, 0x2a, 0x4d, 0x18, 0, 0, 0, 0 }, &out));
    try std.testing.expectError(error.InvalidFormat, decode(&.{ 0x28, 0xb5, 0x2f, 0xfd, 0, 104, 1, 0, 0 }, &out));
}
