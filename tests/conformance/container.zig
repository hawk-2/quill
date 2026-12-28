const std = @import("std");
const q = @import("quilldoc");

test "BLAKE3 empty input reference vector" {
    try std.testing.expectEqualStrings("af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262", &std.fmt.bytesToHex(q.hash(""), .lower));
}

const w = q.wire;
const golden = @embedFile("minimal.quilldoc");
const t = std.testing;

test "independent root-only layout and exact field encoding" {
    try t.expectEqualStrings("67878fc3e11b12ac306a011875b40f42a73f2d48403cfaf3b9c73cf10e86231c", &std.fmt.bytesToHex(q.hash(golden), .lower));
    const h = try w.verifyLayout(t.allocator, golden, .{});
    var hdr: [128]u8 = undefined;
    try h.write(&hdr);
    try t.expectEqualSlices(u8, golden[0..128], &hdr);
    var buf: [128]u8 = undefined;
    for (0..12) |i| {
        const bytes = golden[@as(usize, @intCast(h.directory_offset)) + i * 64 ..][0..64];
        const e = try w.Entry.parse(bytes);
        var encoded: [64]u8 = undefined;
        try e.write(&encoded);
        try t.expectEqualSlices(u8, bytes, &encoded);
        const start: usize = @intCast(e.offset);
        const end = start + @as(usize, @intCast(e.stored));
        try e.decode(golden[start..end], buf[0..@intCast(e.decoded)]);
    }
}

test "all truncations and low-bit mutations outside IDs fail framing or integrity" {
    var file = golden[0..golden.len].*;
    for (0..file.len) |i| {
        try t.expectError(error.InvalidFormat, w.verifyLayout(t.allocator, file[0..i], .{}));
        // UUIDs are checked against the manifest in the schema layer.
        if (i >= 56 and i < 88) continue;
        file[i] ^= 1;
        if (w.verifyLayout(t.allocator, &file, .{})) |_| return error.AcceptedMutation else |err| switch (err) {
            error.InvalidFormat, error.Integrity, error.Unsupported => {},
            else => return err,
        }
        file[i] ^= 1;
    }
}

test "rehashed directory cannot authorize overlap, duplicate IDs or wrapping offsets" {
    for ([_]u8{ 0, 1, 2 }) |mutation| {
        var file = golden[0..golden.len].*;
        const dir = file[file.len - 768 ..];
        switch (mutation) {
            0 => w.put(u32, dir[64..], 1),
            1 => w.put(u64, dir[72..], 128),
            else => w.put(u64, dir[72..], std.math.maxInt(u64) - 7),
        }
        @memcpy(file[88..120], &q.hash(dir));
        try t.expectError(error.InvalidFormat, w.verifyLayout(t.allocator, &file, .{}));
    }
    for ([_]w.Limits{ .{ .entries = 11 }, .{ .file_bytes = 100 }, .{ .decoded_bytes = 20 }, .{ .scratch_bytes = 1 } }) |limits|
        try t.expectError(error.ResourceLimit, w.verifyLayout(t.allocator, golden, limits));
}
