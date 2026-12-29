const std = @import("std");
const q = @import("quilldoc");
const w = q.wire;
// Worker traps must not bring host logging or filesystem imports into the decoder.
pub const panic = std.debug.FullPanic(trap);
fn trap(_: []const u8, _: ?usize) noreturn {
    @trap();
}

// One isolated WebAssembly instance per worker. No host file or network access.
var input: [(16 << 20) + (64 << 10)]u8 = undefined;
var output: [16 << 20]u8 = undefined;
var directory: [16 << 20]u8 = undefined;
var work: [16 << 20]u8 = undefined;
var header: ?w.Header = null;
var ready: usize = 0;

export fn inputPtr() [*]u8 {
    return &input;
}
export fn inputCapacity() usize {
    return input.len;
}
export fn outputPtr() [*]const u8 {
    return &output;
}

fn status(err: anyerror) u32 {
    return switch (err) {
        error.InvalidFormat => 1,
        error.Unsupported => 2,
        error.Integrity => 3,
        error.ResourceLimit, error.OutOfMemory => 4,
        error.UnresolvedReference => 5,
        else => @panic("unexpected decoder error"),
    };
}

export fn validate(len: usize) u32 {
    if (len > input.len) return 4;
    q.validate.structure(input[0..len], &work, .{}) catch |err| return status(err);
    return 0;
}

export fn openHeader(size: u64) u32 {
    ready = 0;
    header = null;
    const h = w.Header.parse(input[0..128], size, .{}) catch |err| return status(err);
    if (h.size - h.directory_offset > directory.len) return 4;
    header = h;
    return 0;
}

export fn openDirectory(len: usize) u32 {
    ready = 0;
    const h = header orelse return 1;
    if (len > directory.len) return 4;
    var fixed = std.heap.FixedBufferAllocator.init(&work);
    w.verifyDirectory(fixed.allocator(), h, input[0..len], .{}) catch |err| return status(err);
    @memcpy(directory[0..len], input[0..len]);
    ready = len;
    return 0;
}

export fn findEntry(id: u32) u32 {
    if (ready == 0) return 1;
    const e = w.findEntry(directory[0..ready], id) catch |err| return status(err);
    e.write(output[0..64]) catch |err| return status(err);
    return 0;
}

export fn decode(id: u32, len: usize) u32 {
    if (ready == 0) return 1;
    const e = w.findEntry(directory[0..ready], id) catch |err| return status(err);
    if (e.kind < 1 or e.kind > 6 or e.codec > 1) return 2;
    if (len > input.len or e.decoded > output.len) return 4;
    if (len != e.stored + w.padding(e.stored)) return 1;
    const stored: usize = @intCast(e.stored);
    if (!std.mem.allEqual(u8, input[stored..len], 0)) return 1;
    var fixed = std.heap.FixedBufferAllocator.init(&work);
    e.decode(fixed.allocator(), input[0..stored], output[0..@intCast(e.decoded)]) catch |err| return status(err);
    return 0;
}
