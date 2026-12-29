const std = @import("std");
const q = @import("quilldoc");
const usage = "usage: quilldoc inspect FILE | validate FILE [--previous FILE]\n";
const Allocator = std.mem.Allocator;

pub fn main() void {
    run() catch |err| {
        if (err == error.Usage) std.debug.print("{s}", .{usage}) else std.debug.print("quilldoc: {s}\n", .{@errorName(err)});
        std.process.exit(if (err == error.Usage) 2 else 1);
    };
}

fn run() !void {
    const alloc = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(alloc);
    defer args.deinit();
    _ = args.skip();
    const mode = args.next() orelse return error.Usage;
    const path = args.next() orelse return error.Usage;
    const validate = std.mem.eql(u8, mode, "validate");
    if (!validate and !std.mem.eql(u8, mode, "inspect")) return error.Usage;
    var previous: ?[]const u8 = null;
    if (args.next()) |flag| {
        if (!validate or !std.mem.eql(u8, flag, "--previous")) return error.Usage;
        previous = args.next() orelse return error.Usage;
        if (args.next() != null) return error.Usage;
    }
    const file = try std.fs.cwd().openFile(path, .{ .lock = .shared });
    defer file.close();
    var buffer: [4096]u8 = undefined;
    var stdout = std.fs.File.stdout().writerStreaming(&buffer);
    const out = &stdout.interface;
    if (validate) {
        try validateFile(file, previous);
        try out.writeAll(if (previous == null) "valid structure\n" else "valid revision pair\n");
    } else {
        try inspect(alloc, file, out);
    }
    try out.flush();
}

fn validateFile(file: std.fs.File, previous: ?[]const u8) !void {
    const limits = q.validate.Limits{};
    // Reserve virtual space without eagerly touching the entire Debug budget.
    const scratch = std.posix.mmap(null, 128 << 20, std.posix.PROT.READ | std.posix.PROT.WRITE, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return error.ResourceLimit;
    defer std.posix.munmap(scratch);
    var current = try q.reader.Mapping.init(file, limits.layout.file_bytes);
    defer current.deinit();
    if (previous) |path| {
        const prior = try std.fs.cwd().openFile(path, .{ .lock = .shared });
        defer prior.close();
        var mapping = try q.reader.Mapping.init(prior, limits.layout.file_bytes);
        defer mapping.deinit();
        try q.validate.correction(mapping.data, current.data, scratch, limits);
    } else {
        try q.validate.structure(current.data, scratch, limits);
    }
}

fn inspect(alloc: Allocator, file: std.fs.File, out: *std.Io.Writer) !void {
    var reader = try q.reader.Reader.open(alloc, try q.reader.Source.file(&file), .{}, &.{});
    defer reader.deinit();
    const e = try reader.entry(1);
    const n: usize = @intCast(e.decoded);
    const buf = alloc.alloc(u8, n) catch return error.ResourceLimit;
    defer alloc.free(buf);
    const work = alloc.alloc(u8, n + q.wire.padding(n)) catch return error.ResourceLimit;
    defer alloc.free(work);
    const raw = try reader.read(1, .manifest, buf, work);
    // Each source map must carry at least a 32-byte digest.
    const ids = alloc.alloc(u32, n / 32) catch return error.ResourceLimit;
    defer alloc.free(ids);
    const h = reader.header;
    const m = try q.schema.Manifest.parse(raw, h, ids);
    const doc = std.fmt.bytesToHex(h.document, .lower);
    const rev = std.fmt.bytesToHex(h.revision, .lower);
    try std.json.Stringify.value(.{
        .checked = "header, directory and manifest only",
        .major = 1,
        .minor = h.minor,
        .document = @as([]const u8, &doc),
        .revision = @as([]const u8, &rev),
        .title = m.title,
        .language = m.language,
        .bytes = h.size,
        .chunks = reader.directory.len / 64,
        .sources = m.sources.n,
    }, .{}, out);
    try out.writeByte('\n');
}
