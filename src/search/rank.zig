//! Fuse only results from one previously authorized, revision-scoped snapshot.
//! Structural order is authoritative. Duplicate rows in one engine count once.
const std = @import("std");
const q = @import("quilldoc");

pub const Scope = struct {
    document: q.Id,
    revision: q.Id,
    generation: q.Hash,
    audience: q.Hash,
    pub fn check(self: Scope, active: Scope) !void {
        if (!std.mem.eql(u8, &self.audience, &active.audience)) return error.AccessScopeMismatch;
        if (!std.mem.eql(u8, &self.document, &active.document) or !std.mem.eql(u8, &self.revision, &active.revision) or !std.mem.eql(u8, &self.generation, &active.generation)) return error.GenerationMismatch;
    }
};
pub const Ranking = struct { scope: Scope, nodes: []const q.Id };
pub const Result = struct {
    node: q.Id,
    exact: ?u32 = null,
    lexical: ?u32 = null,
    vector: ?u32 = null,

    fn before(k: u32, a: Result, b: Result) bool {
        if (a.exact != null or b.exact != null) {
            if (a.exact == null) return false;
            if (b.exact == null) return true;
            return a.exact.? < b.exact.?;
        }
        // Compare rational scores directly so ties are reproducible.
        const x = score(k, a);
        const y = score(k, b);
        const left = x.num * y.den;
        const right = y.num * x.den;
        if (left != right) return left > right;
        return std.mem.order(u8, &a.node, &b.node) == .lt;
    }
    const Fraction = struct { num: u128, den: u128 };
    fn score(k: u32, r: Result) Fraction {
        const l = if (r.lexical) |rank| @as(u128, k) + rank else 0;
        const v = if (r.vector) |rank| @as(u128, k) + rank else 0;
        if (l == 0 or v == 0) return .{ .num = 1, .den = l + v };
        return .{ .num = l + v, .den = l * v };
    }
};

pub fn fuse(a: std.mem.Allocator, active: Scope, exact: Ranking, lexical: Ranking, vector: Ranking, k: u32, max_candidates: u32, out: []Result) ![]Result {
    const rankings = [_]Ranking{ exact, lexical, vector };
    var remaining: usize = max_candidates;
    for (rankings) |ranking| {
        try ranking.scope.check(active);
        if (ranking.nodes.len > remaining) return error.CandidateLimit;
        remaining -= ranking.nodes.len;
    }
    var results: std.AutoArrayHashMapUnmanaged(q.Id, Result) = .empty;
    defer results.deinit(a);
    inline for (rankings, .{ "exact", "lexical", "vector" }) |ranking, field| {
        for (ranking.nodes, 1..) |node, i| {
            if (!q.validId(node)) return error.InvalidIdentity;
            const entry = try results.getOrPut(a, node);
            if (!entry.found_existing) entry.value_ptr.* = .{ .node = node };
            const slot = &@field(entry.value_ptr.*, field);
            if (slot.* == null) slot.* = @intCast(i);
        }
    }
    // No map operations after reordering the value storage.
    const values = results.values();
    std.mem.sort(Result, values, k, Result.before);
    const n = @min(values.len, out.len);
    @memcpy(out[0..n], values[0..n]);
    return out[0..n];
}

test "exact precedence, rank fusion, duplicate suppression and deterministic ties" {
    const a = std.testing.allocator;
    var ids: [5]q.Id = undefined;
    for (&ids, 1..) |*id, i| id.* = .{ 1, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, @intCast(i) };
    const active = Scope{ .document = ids[0], .revision = ids[1], .generation = q.hash("one"), .audience = q.hash("class") };
    const exact = Ranking{ .scope = active, .nodes = &.{ids[4]} };
    const lexical = Ranking{ .scope = active, .nodes = &.{ ids[2], ids[3], ids[1], ids[2] } };
    var vector = Ranking{ .scope = active, .nodes = &.{ ids[1], ids[3], ids[2] } };
    var out: [4]Result = undefined;
    const matches = try fuse(a, active, exact, lexical, vector, 60, 8, &out);
    try std.testing.expectEqual(4, matches.len);
    for (matches, [_]usize{ 4, 1, 2, 3 }) |r, i| try std.testing.expectEqual(ids[i], r.node);
    try std.testing.expectEqual(1, matches[2].lexical.?);
    try std.testing.expectError(error.CandidateLimit, fuse(a, active, exact, lexical, vector, 60, 7, &out));
    vector.scope.revision = ids[4];
    try std.testing.expectError(error.GenerationMismatch, fuse(a, active, exact, lexical, vector, 60, 8, &out));
    vector.scope.audience = q.hash("private");
    try std.testing.expectError(error.AccessScopeMismatch, fuse(a, active, exact, lexical, vector, 60, 8, &out));
}
