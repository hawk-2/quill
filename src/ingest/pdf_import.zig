//! Deterministic text-layer path for simple PDF pages. A draft is unreviewed.
//! Pages with uncertain transcription or artwork go to region extraction.
const std = @import("std");
const q = @import("quilldoc");
const pack = @import("pack");
const pdf = @import("pdf");

pub const PageIdentity = struct {
    namespace: []const u8,
    correction: ?[]const u8 = null,
    boundary: q.Id,
    paragraph: q.Id,
};

pub const Draft = struct {
    bytes: []const u8,
    origins: []Origin,
    pub const Origin = enum { correction, metadata, margin };

    pub fn deinit(self: Draft, a: std.mem.Allocator) void {
        a.free(self.origins);
    }
};

pub fn convert(w: *q.writer.Writer, registration: pack.source.Registration, object: pack.source.Snapshot, metadata: q.writer.Metadata, ids: []const PageIdentity, limits: pdf.Limits, scratch: []u8, validation: q.validate.Limits) !Draft {
    try registration.verify(object, limits.bytes);
    if (registration.format != .pdf or !std.mem.eql(u8, registration.edition, metadata.edition)) return error.SourceMismatch;
    const doc = try pdf.Document.open(object.bytes, limits);
    defer doc.close();
    if (ids.len != doc.pages) return error.IdentityMismatch;
    const count = try std.math.mul(usize, ids.len, 2);
    if (count >= validation.nodes or count > (1 << 20) / 17) return error.ResourceLimit;
    const allocator = w.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = try a.alloc(pack.Input, count + 1);
    const children = try a.alloc(q.Id, count);
    const origins = try allocator.alloc(Draft.Origin, ids.len);
    errdefer allocator.free(origins);
    const payload = try a.alloc(u8, (1 << 20) - 24);
    const text = try a.alloc(u8, 1 << 20);
    for (ids, 0..) |identity, i| {
        const ordinal: u32 = @intCast(i);
        const page = try doc.load(ordinal);
        defer page.close();
        const objects = try page.objects(allocator);
        defer allocator.free(objects);
        for (objects) |item| if (item.kind != .text) return error.RegionExtractionRequired;
        const glyphs = try page.glyphs(allocator);
        defer allocator.free(glyphs);
        const label = try page.label(allocator);
        defer if (label) |s| allocator.free(s);
        const layout = try pdf.regions.lines(allocator, ordinal, glyphs, limits.glyphs);
        defer allocator.free(layout);
        var margin: [16]u8 = undefined;
        const printed = try pdf.printedPage(ordinal, identity.namespace, identity.correction, label, page.height, glyphs, layout, &margin) orelse return error.LabelReviewRequired;
        origins[i] = switch (printed.origin) {
            .margin => .margin,
            .correction => .correction,
            .metadata => .metadata,
        };
        const stable = try a.dupe(u8, printed.label);
        var used: usize = 0;
        for (glyphs) |glyph| {
            const scalar = glyph.scalar orelse return error.RegionExtractionRequired;
            if (scalar == 0xfffd) return error.RegionExtractionRequired;
            const n = try std.unicode.utf8CodepointSequenceLength(scalar);
            if (n > text.len - used) return error.ResourceLimit;
            used += try std.unicode.utf8Encode(scalar, text[used..]);
        }
        if (std.mem.trim(u8, text[0..used], " \t\r\n").len == 0) return error.RegionExtractionRequired;
        const anchors = try a.alloc(pack.Anchor, 1);
        anchors[0] = .{ .page = .{ .source = 1, .ordinal = ordinal } };
        const spans = try a.alloc(pack.PageSpan, 1);
        spans[0] = .{ .namespace = identity.namespace, .label = stable };
        children[2 * i] = identity.boundary;
        children[2 * i + 1] = identity.paragraph;
        records[2 * i + 1] = .{ .anchors = anchors, .record = try pack.record(a, payload, identity.boundary, .page_boundary, &.{}, "", &.{ .{ .text = identity.namespace }, .{ .text = stable }, .{ .number = ordinal } }) };
        records[2 * i + 2] = .{ .anchors = anchors, .pages = spans, .record = try pack.record(a, payload, identity.paragraph, .paragraph, &.{}, text[0..used], &.{}) };
    }
    records[0] = .{ .record = try pack.record(a, payload, metadata.root, .document, children, "", &.{}) };
    var m = metadata;
    m.sources = &.{.{ .id = 1, .label = registration.filename, .digest = registration.digest, .media_type = registration.format.mediaType(), .uri = null }};
    return .{ .bytes = try pack.initial(w, m, records, scratch, validation), .origins = origins };
}
