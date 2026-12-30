//! An edition is selected and authorized before opening the query. A structural
//! miss stays a miss, including when a printed label has several boundaries.
const std = @import("std");
const q = @import("quilldoc");
const equal = std.ascii.eqlIgnoreCase;
const whitespace = " \r\n\t";

pub const Assignment = union(enum) {
    page: []const u8,
    problems: struct { page: ?[]const u8, labels: []const u8 },
    passage: []const u8,
    scene: struct { act: []const u8, scene: []const u8 },
    text: []const u8,
};

fn keyword(word: []const u8) bool {
    return equal(word, "problem") or equal(word, "problems") or equal(word, "exercises");
}

/// Returned tokens borrow the original string.
pub fn parse(input: []const u8) !Assignment {
    if (input.len > 4096) return error.QueryLimit;
    if (!std.unicode.utf8ValidateSlice(input) or std.mem.indexOfScalar(u8, input, 0) != null) return error.InvalidQuery;
    const trimmed = std.mem.trim(u8, input, whitespace);
    var words = std.mem.tokenizeAny(u8, trimmed, whitespace);
    const first = words.next() orelse return error.InvalidQuery;
    if (equal(first, "passage")) {
        const path = std.mem.trim(u8, words.rest(), whitespace);
        try q.index.checkLabel(path);
        try q.index.checkPath(path);
        return .{ .passage = path };
    }
    if (equal(first, "act")) {
        const act = words.next() orelse return .{ .text = trimmed };
        if (!equal(words.next() orelse return .{ .text = trimmed }, "scene")) return .{ .text = trimmed };
        const scene = words.next() orelse return error.InvalidQuery;
        if (words.next() != null) return error.InvalidQuery;
        return .{ .scene = .{ .act = act, .scene = scene } };
    }
    var page: ?[]const u8 = null;
    var word = first;
    if (equal(first, "page") or equal(first, "p.")) {
        page = words.next() orelse return error.InvalidQuery;
        try q.index.checkLabel(page.?);
        word = words.next() orelse return .{ .page = page.? };
    }
    if (!keyword(word) and word[0] != '#') return .{ .text = trimmed };
    const labels = if (word[0] == '#') std.mem.trim(u8, trimmed[words.index - word.len + 1 ..], whitespace) else std.mem.trim(u8, words.rest(), whitespace);
    var it = Labels{ .remaining = labels };
    while (try it.next() != null) {}
    return .{ .problems = .{ .page = page, .labels = labels } };
}

fn decimal(s: []const u8) !u32 {
    if (s.len == 0 or (s.len > 1 and s[0] == '0')) return error.InvalidQuery;
    for (s) |c| if (!std.ascii.isDigit(c)) return error.InvalidQuery;
    return std.fmt.parseInt(u32, s, 10) catch return error.InvalidQuery;
}

pub const Labels = struct {
    remaining: ?[]const u8,
    cursor: u64 = 1,
    last: u32 = 0,
    count: usize = 0,
    buf: [10]u8 = undefined,

    /// Range expansion is bounded. Numeric slices expire on the next call.
    pub fn next(self: *Labels) !?[]const u8 {
        if (self.cursor > self.last and self.remaining == null) return null;
        if (self.count >= 128) return error.QueryLimit;
        self.count += 1;
        if (self.cursor > self.last) {
            const rest = self.remaining.?;
            const end = std.mem.indexOfScalar(u8, rest, ',') orelse rest.len;
            self.remaining = if (end < rest.len) rest[end + 1 ..] else null;
            const part = std.mem.trim(u8, rest[0..end], whitespace);
            if (part.len == 0) return error.InvalidQuery;
            const dash = std.mem.indexOf(u8, part, "–");
            const split = dash orelse std.mem.indexOfScalar(u8, part, '-');
            if (split) |at| {
                const left = std.mem.trim(u8, part[0..at], whitespace);
                const right = std.mem.trim(u8, part[at + (if (dash != null) @as(usize, 3) else 1) ..], whitespace);
                if (left.len == 0 or right.len == 0) return error.InvalidQuery;
                if (std.ascii.isDigit(left[0])) {
                    self.cursor = try decimal(left);
                    self.last = try decimal(right);
                    if (self.last < self.cursor) return error.InvalidQuery;
                }
            }
            if (self.cursor > self.last) {
                if (std.mem.indexOfAny(u8, part, whitespace) != null) return error.InvalidQuery;
                try q.index.checkLabel(part);
                return part;
            }
        }
        defer self.cursor += 1;
        return try std.fmt.bufPrint(&self.buf, "{d}", .{self.cursor});
    }
};

pub const Scene = struct { act: []const u8, scene: []const u8, path: []const u8 };
pub const Edition = struct {
    document: q.Id,
    revision: q.Id,
    namespace: []const u8,
    scope: ?q.Id = null,
    scenes: []const Scene = &.{},
};
pub const Hit = struct {
    document: q.Id,
    revision: q.Id,
    node: q.Id,
    start: u32,
    end: u32,
    scope: ?q.Id = null,
};

pub fn resolve(query: *q.query.Query, edition: Edition, assignment: Assignment, out: []Hit) ![]const Hit {
    const header = query.reader.header;
    if (!std.mem.eql(u8, &header.document, &edition.document) or !std.mem.eql(u8, &header.revision, &edition.revision)) return error.RevisionMismatch;
    var results: std.ArrayList(Hit) = .initBuffer(out);
    switch (assignment) {
        .text => return error.NotStructural,
        .problems => |p| {
            var labels = Labels{ .remaining = p.labels };
            const pages = if (p.page) |label| try query.page(edition.namespace, label) else &.{};
            while (try labels.next()) |label| {
                if (p.page == null) {
                    try problems(query, edition, edition.scope orelse query.manifest.root, label, &results);
                } else for (pages) |span| {
                    if (span.record.kind == .page_boundary) try problems(query, edition, span.record.id, label, &results);
                }
            }
        },
        else => {
            const spans = switch (assignment) {
                .page => |label| try query.page(edition.namespace, label),
                .passage => |path| try query.passage(path),
                .scene => |ref| blk: {
                    for (edition.scenes) |scene| {
                        if (equal(ref.act, scene.act) and equal(ref.scene, scene.scene)) break :blk try query.passage(scene.path);
                    }
                    return out[0..0];
                },
                else => unreachable,
            };
            for (spans) |span| try results.appendBounded(.{ .document = edition.document, .revision = edition.revision, .node = span.record.id, .start = span.start, .end = span.end });
        },
    }
    return results.items;
}

fn problems(query: *q.query.Query, edition: Edition, scope: q.Id, label: []const u8, results: *std.ArrayList(Hit)) !void {
    for (try query.problems(scope, label)) |item| try results.appendBounded(.{ .document = edition.document, .revision = edition.revision, .node = item.id, .scope = scope, .start = 0, .end = 0xffffffff });
}
