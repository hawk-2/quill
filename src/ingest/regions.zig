//! Deterministic preprocessing. Region ranges index the caller's ordered lines.
//! Only target lines own output. Neighbouring context is read-only evidence.
const std = @import("std");
const pdf = @import("pdf.zig");
const Allocator = std.mem.Allocator;
const Hash = [32]u8;

pub const Line = struct {
    page: u32,
    first: usize,
    end: usize,
    bounds: ?pdf.Box,
    boundary: enum { ordinary, space, column, heading, exercise, scan } = .ordinary,
};

fn exercise(glyphs: []const pdf.Glyph) bool {
    var digits: usize = 0;
    for (glyphs) |g| {
        const v = g.scalar orelse return false;
        if (v == ' ' and digits == 0) continue;
        if (v >= '0' and v <= '9') {
            digits += 1;
            if (digits > 5) return false;
        } else return digits != 0 and (v == '.' or v == ')');
    }
    return false;
}

fn extend(box: pdf.Box, next: pdf.Box) pdf.Box {
    return .{ .left = @min(box.left, next.left), .right = @max(box.right, next.right), .bottom = @min(box.bottom, next.bottom), .top = @max(box.top, next.top) };
}

/// Preserve PDFium text order. Geometry identifies layout changes without
/// reordering columns on pages with ambiguous reading order.
pub fn lines(a: Allocator, page: u32, glyphs: []const pdf.Glyph, limit: usize) ![]Line {
    var result: std.ArrayList(Line) = .empty;
    errdefer result.deinit(a);
    var first: usize = 0;
    while (first < glyphs.len) {
        var end = first;
        var bounds: ?pdf.Box = null;
        var last: ?pdf.Box = null;
        var boundary: @FieldType(Line, "boundary") = .ordinary;
        while (end < glyphs.len) {
            const g = glyphs[end];
            if (g.scalar == '\n' or g.scalar == '\r') {
                end += 1;
                if (g.scalar == '\r' and end < glyphs.len and glyphs[end].scalar == '\n') end += 1;
                break;
            }
            if (g.bounds) |b| {
                if (b.top > b.bottom and b.right > b.left) {
                    if (last) |prev| {
                        const h = @max(prev.top - prev.bottom, b.top - b.bottom);
                        if (b.bottom >= prev.top or b.top <= prev.bottom or b.left - prev.right > 3 * h) break;
                    }
                    bounds = if (bounds) |old| extend(old, b) else b;
                    last = b;
                }
            }
            end += 1;
        }
        if (result.items.len >= limit) return error.LineLimit;
        if (bounds) |box| {
            if (result.items.len != 0) {
                if (result.items[result.items.len - 1].bounds) |prev| {
                    const h = prev.top - prev.bottom;
                    if (box.bottom > prev.top or box.left - prev.right > 3 * h) boundary = .column else if (box.top - box.bottom > 1.4 * h) boundary = .heading else if (prev.bottom - box.top > h) boundary = .space;
                }
            }
        }
        if (exercise(glyphs[first..end])) boundary = .exercise;
        try result.append(a, .{ .page = page, .first = first, .end = end, .bounds = bounds, .boundary = boundary });
        first = end;
    }
    if (result.items.len == 0) {
        if (limit == 0) return error.LineLimit;
        try result.append(a, .{ .page = page, .first = 0, .end = 0, .bounds = null, .boundary = .scan });
    }
    return result.toOwnedSlice(a);
}

pub const Range = struct { start: usize, end: usize };
pub const Region = struct {
    key: Hash,
    target: Range,
    context: Range,
    continuation: bool,
};
pub const Policy = struct {
    target_lines: usize,
    overlap: usize,
    max_regions: usize,
};

fn key(source: Hash, owned: []const Line) Hash {
    var h = std.crypto.hash.Blake3.init(.{});
    h.update("quill/region/v1");
    h.update(&source);
    for (owned) |line| {
        var record: [20]u8 = undefined;
        std.mem.writeInt(u32, record[0..4], line.page, .little);
        std.mem.writeInt(u64, record[4..12], line.first, .little);
        std.mem.writeInt(u64, record[12..20], line.end, .little);
        h.update(&record);
    }
    var digest: Hash = undefined;
    h.final(&digest);
    return digest;
}

pub fn plan(a: Allocator, source: Hash, ordered: []const Line, policy: Policy) ![]Region {
    if (policy.target_lines == 0 or policy.overlap > policy.target_lines) return error.InvalidPolicy;
    var regions: std.ArrayList(Region) = .empty;
    errdefer regions.deinit(a);
    var start: usize = 0;
    var continuation = false;
    while (start < ordered.len) {
        if (regions.items.len >= policy.max_regions) return error.RegionLimit;
        const cap = @min(ordered.len, start +| policy.target_lines);
        var end = start + 1;
        var cut: ?usize = null;
        if (ordered[start].boundary != .scan) {
            while (end < cap) : (end += 1) {
                switch (ordered[end].boundary) {
                    .scan, .heading, .exercise => break,
                    .column, .space => cut = end,
                    .ordinary => {},
                }
            }
            if (end == cap and cap < ordered.len and ordered[cap].boundary == .ordinary) end = cut orelse cap;
        }
        try regions.append(a, .{
            .target = .{ .start = start, .end = end },
            .context = .{ .start = start -| policy.overlap, .end = @min(ordered.len, end +| policy.overlap) },
            .key = key(source, ordered[start..end]),
            .continuation = continuation,
        });
        continuation = end < ordered.len and ordered[start].boundary != .scan and switch (ordered[end].boundary) {
            .scan, .heading, .exercise => false,
            else => true,
        };
        start = end;
    }
    return regions.toOwnedSlice(a);
}
