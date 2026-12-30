const std = @import("std");
const q = @import("quilldoc");
const file = @embedFile("minimal.quilldoc");

pub fn main() !void {
    var args = std.process.args();
    _ = args.skip();
    if (args.next()) |mode| {
        if (!std.mem.eql(u8, mode, "exercise") or args.next() != null) return error.InvalidBenchmark;
        return exercise();
    }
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

const Trace = @import("trace.zig").Trace;
const Sample = struct { ns: u64, requests: usize, bytes: usize, arena_used: usize };

fn exercise() !void {
    const bytes = @embedFile("exercise.quilldoc");
    var trace = Trace{ .data = bytes };
    var arena: [65536]u8 = undefined;
    var scratch: [262144]u8 = undefined;
    var cache: [16384]u8 = undefined;
    var samples: [1001]Sample = undefined;
    var timer = try std.time.Timer.start();
    var reader = try q.reader.Reader.open(std.heap.page_allocator, trace.source(), .{}, &cache);
    defer reader.deinit();
    const open_time = timer.lap();
    const open_reads = trace.requests;
    const open_bytes = trace.transferred;
    for (&samples) |*sample| {
        trace.requests = 0;
        trace.transferred = 0;
        timer.reset();
        var query = try q.query.Query.init(&reader, &arena, &scratch, .{});
        const pages = try query.page("body", "7");
        if (pages.len != 4) return error.IncorrectPages;
        const problems = try query.problems(pages[0].record.id, "1");
        if (problems.len != 1) return error.IncorrectProblems;
        const result = try query.exercise(problems[0].id);
        if (result.instructions.len != 1 or result.descendants.len != 3 or result.assets.len != 1 or
            !std.mem.eql(u8, result.statement.text, "Show why")) return error.IncorrectExercise;
        sample.* = .{ .ns = timer.read(), .requests = trace.requests, .bytes = trace.transferred, .arena_used = query.fixed.end_index };
    }
    var buf: [8192]u8 = undefined;
    var writer = std.fs.File.stdout().writerStreaming(&buf);
    const out = &writer.interface;
    try out.writeAll("phase,ns,requests,bytes,arena_used\n");
    try out.print("open,{d},{d},{d},0\n", .{ open_time, open_reads, open_bytes });
    var warm: [1000]u64 = undefined;
    for (samples, 0..) |sample, i| {
        if (i != 0) warm[i - 1] = sample.ns;
        try out.print("{s},{d},{d},{d},{d}\n", .{ if (i == 0) "first" else "repeat", sample.ns, sample.requests, sample.bytes, sample.arena_used });
    }
    try out.flush();
    std.mem.sortUnstable(u64, &warm, {}, std.sort.asc(u64));
    std.debug.print("{d} bytes, open {d} ns, first {d} ns, repeat p50/p95/p99 {d}/{d}/{d} ns\n", .{ bytes.len, open_time, samples[0].ns, warm[499], warm[949], warm[989] });
}
