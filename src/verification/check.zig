const std = @import("std");
const c = @cImport({
    @cInclude("unistd.h");
    @cInclude("symengine/cwrapper.h");
});
const Basic = @TypeOf(c.basic_new_heap() orelse unreachable);
const Pair = [2]u8;
const Fraction = [2]i32;
const Node = union(enum) {
    integer: i32,
    rational: Fraction,
    variable: enum { x },
    add: Pair,
    sub: Pair,
    mul: Pair,
};
const Request = struct {
    domain: enum { real },
    check: enum { equivalent, candidate_root, antiderivative },
    nodes: []const Node,
    left: u8,
    right: u8,
    candidate: ?Fraction = null,
};

const Cost = struct {
    size: u16 = 1,
    depth: u8 = 1,
    degree: u8 = 0,
    terms: u32 = 1,
};

fn validate(req: Request) !void {
    var costs: [128]Cost = undefined;
    if (req.nodes.len > costs.len or req.left >= req.nodes.len or req.right >= req.nodes.len) return error.InvalidReference;
    if ((req.check == .candidate_root) != (req.candidate != null)) return error.InvalidCandidate;
    if (req.candidate) |point| if (point[1] <= 0) return error.InvalidFraction;
    // Count repeated subtrees every time they contribute to the expanded result.
    for (req.nodes, 0..) |node, i| {
        costs[i] = switch (node) {
            .integer => .{},
            .variable => .{ .degree = 1 },
            .rational => |r| if (r[1] > 0) .{} else return error.InvalidFraction,
            .add, .sub, .mul => |args| blk: {
                if (args[0] >= i or args[1] >= i) return error.InvalidReference;
                const a = costs[args[0]];
                const b = costs[args[1]];
                break :blk .{
                    .size = 1 + a.size + b.size,
                    .depth = 1 + @max(a.depth, b.depth),
                    .degree = if (node == .mul) a.degree + b.degree else @max(a.degree, b.degree),
                    .terms = if (node == .mul) a.terms * b.terms else a.terms + b.terms,
                };
            },
        };
        const cost = costs[i];
        if (cost.size > 512 or cost.depth > 32 or cost.degree > 32 or cost.terms > 4096) return error.TooComplex;
    }
}

fn basic() !Basic {
    return c.basic_new_heap() orelse error.OutOfMemory;
}
fn checked(status: c.symengine_exceptions_t) !void {
    if (status != c.SYMENGINE_NO_EXCEPTION) return error.SymbolicOperation;
}

fn evaluate(req: Request) !bool {
    try validate(req);
    var values: [128]Basic = undefined;
    var count: usize = 0;
    defer for (values[0..count]) |v| c.basic_free_heap(v);
    for (req.nodes) |node| {
        const out = try basic();
        values[count] = out;
        count += 1;
        try checked(switch (node) {
            .integer => |n| c.integer_set_si(out, n),
            .variable => c.symbol_set(out, "x"),
            .rational => |r| c.rational_set_si(out, r[0], r[1]),
            .add => |p| c.basic_add(out, values[p[0]], values[p[1]]),
            .sub => |p| c.basic_sub(out, values[p[0]], values[p[1]]),
            .mul => |p| c.basic_mul(out, values[p[0]], values[p[1]]),
        });
    }
    const x = try basic();
    defer c.basic_free_heap(x);
    try checked(c.symbol_set(x, "x"));
    const lhs = try basic();
    defer c.basic_free_heap(lhs);
    const rhs = try basic();
    defer c.basic_free_heap(rhs);
    const tmp = try basic();
    defer c.basic_free_heap(tmp);
    const left = values[req.left];
    const right = values[req.right];
    switch (req.check) {
        .candidate_root => {
            const r = req.candidate.?;
            try checked(c.rational_set_si(tmp, r[0], r[1]));
            try checked(c.basic_subs2(lhs, left, x, tmp));
            try checked(c.basic_subs2(rhs, right, x, tmp));
        },
        .equivalent, .antiderivative => {
            try checked(c.basic_expand(lhs, left));
            if (req.check == .antiderivative) try checked(c.basic_diff(tmp, right, x));
            try checked(c.basic_expand(rhs, if (req.check == .antiderivative) tmp else right));
        },
    }
    return c.basic_eq(lhs, rhs) == 1;
}

fn limit(resource: std.posix.rlimit_resource, ceiling: u64) !void {
    const bound = @min(ceiling, (try std.posix.getrlimit(resource)).cur);
    try std.posix.setrlimit(resource, .{ .cur = bound, .max = bound });
}

fn run() !void {
    try limit(.CORE, 0);
    try limit(.CPU, 2);
    try limit(.AS, 256 * 1024 * 1024);
    var input: [16385]u8 = undefined;
    const n = try std.fs.File.stdin().readAll(&input);
    if (n == input.len) return error.TooLarge;
    var memory: [256 * 1024]u8 = undefined;
    var arena = std.heap.FixedBufferAllocator.init(&memory);
    const req = try std.json.parseFromSliceLeaky(Request, arena.allocator(), input[0..n], .{});
    const passed = try supervise(req, evaluate, 3000);
    var digest: [32]u8 = undefined;
    std.crypto.hash.Blake3.hash(input[0..n], &digest, .{});
    var buf: [512]u8 = undefined;
    const result = try std.fmt.bufPrint(&buf, "{{\"verifier\":\"quill-poly-1/symengine-0.14.0\",\"domain\":\"real\",\"scope\":\"{s}\",\"outcome\":\"{s}\",\"input_blake3\":\"{x}\"}}\n", .{ @tagName(req.check), if (passed) "passed" else "failed", &digest });
    try std.fs.File.stdout().writeAll(result);
}
pub fn main() !void {
    run() catch try std.fs.File.stdout().writeAll("{\"outcome\":\"inconclusive\"}\n");
}
// This executable is single threaded. Keep all C++ allocations in the child
// and accept only our two explicit exit codes as mathematical results.
fn supervise(req: Request, comptime operation: fn (Request) anyerror!bool, timeout_ms: u64) !bool {
    const posix = std.posix;
    var timer = try std.time.Timer.start();
    const pid = try posix.fork();
    if (pid == 0) {
        const ok = operation(req) catch c._exit(1);
        c._exit(if (ok) 42 else 43);
    }
    while (true) {
        const result = posix.waitpid(pid, posix.W.NOHANG);
        if (result.pid == pid) {
            if (!posix.W.IFEXITED(result.status)) return error.Interrupted;
            return switch (posix.W.EXITSTATUS(result.status)) {
                42 => true,
                43 => false,
                else => error.Inconclusive,
            };
        }
        if (timer.read() / std.time.ns_per_ms >= timeout_ms) {
            defer _ = posix.waitpid(pid, 0);
            try posix.kill(pid, posix.SIG.KILL);
            return error.Timeout;
        }
        std.Thread.sleep(std.time.ns_per_ms);
    }
}

test "supervisor terminates and reaps a stalled operation" {
    const stalled = struct {
        fn run(_: Request) !bool {
            std.Thread.sleep(5 * std.time.ns_per_s);
            return true;
        }
    };
    const req = Request{ .domain = .real, .check = .equivalent, .nodes = &.{}, .left = 0, .right = 0 };
    try std.testing.expectError(error.Timeout, supervise(req, stalled.run, 10));
}
