const std = @import("std");
const q = @import("quilldoc");
const file = @embedFile("minimal.quilldoc");

pub fn main() !void {
    var scratch: [32768]u8 = undefined;
    var ns: [1000]u64 = undefined;
    var timer = try std.time.Timer.start();
    try q.validate.structure(file, &scratch, .{});
    const first = timer.lap();
    for (&ns) |*sample| {
        try q.validate.structure(file, &scratch, .{});
        sample.* = timer.lap();
    }
    const writer = std.fs.File.stdout();
    var buf: [128]u8 = undefined;
    try writer.writeAll(try std.fmt.bufPrint(&buf, "first_ns,{d}\nwarm_ns\n", .{first}));
    for (ns) |sample| try writer.writeAll(try std.fmt.bufPrint(&buf, "{d}\n", .{sample}));
    std.mem.sortUnstable(u64, &ns, {}, std.sort.asc(u64));
    std.debug.print("{d} bytes, first {d} ns, warm p50/p95/p99 {d}/{d}/{d} ns\n", .{ file.len, first, ns[499], ns[949], ns[989] });
}
