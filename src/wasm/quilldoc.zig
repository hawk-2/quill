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

// TypeScript supplies a verified decoded chunk and a fixed 64-byte lookup
// prefix. Re-parse all schema data in Zig, including record boundaries.
export fn project(kind: u32, length: usize) u32 {
    if (ready == 0 or length > output.len) return 1;
    projectChunk(kind, input[64..][0..length]) catch |err| return switch (err) {
        error.WriteFailed => 4,
        else => status(err),
    };
    return 0;
}

fn projectChunk(kind: u32, bytes: []const u8) !void {
    var fixed = std.heap.FixedBufferAllocator.init(&work);
    const a = fixed.allocator();
    const id = input[0..16].*;
    if (kind != 1 and !q.validId(id)) return error.InvalidFormat;
    const key = q.index.Key{ .first = &id };
    switch (kind) {
        1 => {
            const manifest = try q.schema.Manifest.parse(bytes, header orelse return error.InvalidFormat, try a.alloc(u32, bytes.len / 32));
            @memcpy(output[0..16], &manifest.root);
            w.put(u32, output[16..], manifest.indexes[0]);
        },
        2 => {
            if (bytes.len < 8) return error.InvalidFormat;
            const count = w.read(u32, bytes[4..]);
            if (count > ready / 64) return error.InvalidFormat;
            const root = try q.index.Root.parse(.node, bytes, try a.alloc(q.index.Descriptor, count));
            const index = try root.selectIndex(key) orelse return error.UnresolvedReference;
            const desc = root.descriptors[index];
            w.put(u32, &output, desc.chunk);
            @memcpy(output[4..20], desc.fence);
            @memset(output[20..36], 0);
            if (index + 1 < root.descriptors.len) @memcpy(output[20..36], root.descriptors[index + 1].fence);
        },
        3 => {
            const page = try q.index.Page.parse(.node, bytes, input[16..32]);
            if (!std.mem.allEqual(u8, input[32..48], 0)) {
                const last = page.at(page.count - 1) orelse return error.InvalidFormat;
                if (std.mem.order(u8, last.key, input[32..48]) != .lt) return error.InvalidFormat;
            }
            const locator = try page.find(key) orelse return error.UnresolvedReference;
            @memcpy(output[0..12], locator[0..12]);
        },
        4 => {
            const record = try q.query.recordAt(bytes, w.read(u32, input[16..]), w.read(u32, input[20..]), id, try a.alloc(u32, 4096));
            const fields = try q.schema.Fields.parse(try q.cbor.parse(record.payload), 0x7fffe);
            if (record.children.n > 16384) return error.ResourceLimit;
            const children = try a.alloc([32]u8, @intCast(record.children.n));
            var it = record.children.children();
            for (children) |*child| child.* = std.fmt.bytesToHex((try it.next()).body[0..16].*, .lower);
            const names = try a.alloc([]const u8, children.len);
            for (names, children) |*name, *child| name.* = child;
            const label = if (record.kind == .page_boundary) try fields.text(17) else if (fields.slots[3] != null) try fields.text(3) else null;
            const math = if (record.kind == .inline_equation or record.kind == .display_equation) try fields.text(16) else null;
            const alt = if (record.kind == .figure or record.kind == .image or record.kind == .diagram) try fields.text(18) else null;
            var json = std.Io.Writer.fixed(output[4..]);
            try std.json.Stringify.value(.{ .kind = @tagName(record.kind), .text = record.text, .children = names, .label = label, .math = math, .alt = alt }, .{}, &json);
            w.put(u32, &output, @intCast(json.buffered().len));
        },
        else => return error.Unsupported,
    }
}
