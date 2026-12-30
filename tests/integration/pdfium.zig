const std = @import("std");
const pdf = @import("pdf");
const limits = pdf.Limits{ .bytes = 4096, .pages = 1, .glyphs = 5, .objects = 1, .pixels = 12000, .label_bytes = 32 };

export fn probePage(bytes: [*]const u8, len: usize) c_int {
    inspect(std.heap.page_allocator, bytes[0..len]) catch return -1;
    return 0;
}

fn inspect(a: std.mem.Allocator, bytes: []const u8) !void {
    pdf.init();
    defer pdf.deinit();
    const doc = try pdf.Document.open(bytes, limits);
    defer doc.close();
    try std.testing.expectEqual(1, doc.pages);
    try std.testing.expectError(error.NoSuchPage, doc.load(1));
    const page = try doc.load(0);
    defer page.close();
    const label = try page.label(a);
    defer if (label) |s| a.free(s);
    try std.testing.expect(label == null);
    const glyphs = try page.glyphs(a);
    defer a.free(glyphs);
    try std.testing.expectEqual(5, glyphs.len);
    for (glyphs, "Quill") |g, ch| {
        try std.testing.expectEqual(ch, g.scalar.?);
        const bounds = g.bounds.?;
        try std.testing.expect(bounds.right > bounds.left and bounds.top > bounds.bottom);
    }
    const objects = try page.objects(a);
    defer a.free(objects);
    try std.testing.expectEqual(1, objects.len);
    try std.testing.expectEqual(.text, objects[0].kind);
    const image = try page.render(a, 72);
    defer a.free(image.bgra);
    try std.testing.expectEqual(48000, image.bgra.len);
    try std.testing.expect(!std.mem.allEqual(u8, image.bgra, 255));
    try std.testing.expectEqual([2]f64{ 60, 50 }, try page.sourcePoint(image, 60, 50));
    try std.testing.expectError(error.InvalidGeometry, page.sourcePoint(image, -1, 50));
    try std.testing.expectError(error.InvalidDimensions, page.render(a, 0));
    try std.testing.expectError(error.PixelLimit, page.render(a, 73));
}

test "render synthetic text, extract geometry and reject truncation" {
    const bytes = @embedFile("quill.pdf");
    try inspect(std.testing.allocator, bytes);
    try std.testing.expectError(error.InvalidPdf, inspect(std.testing.allocator, bytes[0..9]));
    try std.testing.expectError(error.InvalidPdf, inspect(std.testing.allocator, "invalid"));
}

test "enforce source and per-page limits" {
    pdf.init();
    defer pdf.deinit();
    const bytes = @embedFile("quill.pdf");
    var cap = limits;
    cap.bytes = bytes.len - 1;
    try std.testing.expectError(error.SourceTooLarge, pdf.Document.open(bytes, cap));
    cap.bytes = bytes.len;
    cap.pages = 0;
    try std.testing.expectError(error.PageLimit, pdf.Document.open(bytes, cap));
    cap.pages = 1;
    cap.objects = 0;
    cap.glyphs = 4;
    const doc = try pdf.Document.open(bytes, cap);
    defer doc.close();
    const page = try doc.load(0);
    defer page.close();
    try std.testing.expectError(error.GlyphLimit, page.glyphs(std.testing.allocator));
    try std.testing.expectError(error.ObjectLimit, page.objects(std.testing.allocator));
}

test "preserve Roman label independently from physical ordinal" {
    pdf.init();
    defer pdf.deinit();
    const a = std.testing.allocator;
    const doc = try pdf.Document.open(@embedFile("roman.pdf"), limits);
    defer doc.close();
    var page = try doc.load(0);
    defer page.close();
    const label = (try page.label(a)) orelse return error.MissingLabel;
    defer a.free(label);
    try std.testing.expectEqualStrings("iv", label);
    try std.testing.expectEqual(0, page.ordinal);
    page.doc.limits.label_bytes = 5;
    try std.testing.expectError(error.LabelLimit, page.label(a));
}

test "regions own nonoverlapping lines across pages with stable bounded context" {
    const a = std.testing.allocator;
    const r = pdf.regions;
    var glyphs: [10]pdf.Glyph = undefined;
    for (&glyphs, "1.ab\r\nc2.d", 0..) |*g, ch, i| {
        const x: f64 = if (i < 6) @floatFromInt(i * 5) else if (i == 6) 0 else @floatFromInt(100 + i * 5);
        const y: f64 = if (i < 6) 100 else 80;
        g.* = .{ .scalar = ch, .bounds = .{ .left = x, .right = x + 5, .bottom = y, .top = y + 10 } };
    }
    const first = try r.lines(a, 0, &glyphs, 3);
    defer a.free(first);
    try std.testing.expectEqual(3, first.len);
    try std.testing.expectEqual(.exercise, first[0].boundary);
    try std.testing.expectEqual(6, first[0].end);
    try std.testing.expectEqual(.exercise, first[2].boundary);
    try std.testing.expectError(error.LineLimit, r.lines(a, 0, &glyphs, 2));
    const scan = try r.lines(a, 2, &.{}, 1);
    defer a.free(scan);
    try std.testing.expectEqual(.scan, scan[0].boundary);
    const ordered = [_]r.Line{ first[0], first[1], first[2], .{ .page = 1, .first = 0, .end = 10, .bounds = null }, .{ .page = 1, .first = 10, .end = 20, .bounds = null }, scan[0] };
    const source = [_]u8{1} ** 32;
    var policy = r.Policy{ .target_lines = 2, .overlap = 1, .max_regions = 4 };
    const result = try r.plan(a, source, &ordered, policy);
    defer a.free(result);
    try std.testing.expectEqual(4, result.len);
    try std.testing.expectEqual(r.Range{ .start = 2, .end = 4 }, result[1].target);
    try std.testing.expectEqual(r.Range{ .start = 1, .end = 5 }, result[1].context);
    try std.testing.expect(result[2].continuation and !result[3].continuation);
    policy.overlap = 0;
    const again = try r.plan(a, source, &ordered, policy);
    defer a.free(again);
    var next: usize = 0;
    for (result, again) |one, two| {
        try std.testing.expectEqual(next, one.target.start);
        next = one.target.end;
        try std.testing.expectEqual(one.key, two.key);
        try std.testing.expectEqual(two.target, two.context);
    }
    try std.testing.expectEqual(ordered.len, next);
    policy.max_regions = 3;
    try std.testing.expectError(error.RegionLimit, r.plan(a, source, &ordered, policy));
}

test "margin candidates defer to metadata and explicit corrections" {
    var buf: [16]u8 = undefined;
    const footer = pdf.Box{ .left = 40, .right = 45, .bottom = 2, .top = 8 };
    const header = pdf.Box{ .left = 40, .right = 45, .bottom = 92, .top = 98 };
    const glyphs = [_]pdf.Glyph{ .{ .scalar = 'i', .bounds = footer }, .{ .scalar = 'v', .bounds = footer }, .{ .scalar = '5', .bounds = header } };
    const layout = [_]pdf.regions.Line{ .{ .page = 8, .first = 0, .end = 2, .bounds = footer }, .{ .page = 8, .first = 2, .end = 3, .bounds = header } };
    const margin = (try pdf.printedPage(8, "front", null, null, 100, &glyphs, layout[0..1], &buf)).?;
    try std.testing.expectEqualStrings("iv", margin.label);
    try std.testing.expectEqual(.margin, margin.origin);
    try std.testing.expect(try pdf.printedPage(8, "front", null, null, 100, &glyphs, &layout, &buf) == null);
    const meta = (try pdf.printedPage(8, "front", null, "iv", 100, &glyphs, &layout, &buf)).?;
    try std.testing.expectEqual(.metadata, meta.origin);
    const fixed = (try pdf.printedPage(8, "appendix", "A-1", "iv", 100, &glyphs, &layout, &buf)).?;
    try std.testing.expectEqualStrings("A-1", fixed.label);
    try std.testing.expectEqualStrings("appendix", fixed.namespace);
    try std.testing.expectEqual(.correction, fixed.origin);
}

test "registered PDF converts to an unreviewed draft with searchable printed page" {
    const q = @import("quilldoc");
    const pack = @import("pack");
    const ingest = @import("pdf_import");
    pdf.init();
    defer pdf.deinit();
    const a = std.testing.allocator;
    const object = pack.source.Snapshot{ .name = "synthetic", .generation = 7, .bytes = @embedFile("roman.pdf") };
    var reg = try pack.source.Registration.register(.{ .work = "Quill", .edition = "I", .filename = "roman.pdf", .registered_ms = 1, .rights = .{ .evidence = "local fixture", .ingest = true } }, .{ .subject = "test", .can_ingest = true }, object, limits.bytes);
    var ids: [5]q.Id = undefined;
    for (&ids, 1..) |*id, i| id.* = .{ 1, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, @intCast(i) };
    const metadata = q.writer.Metadata{ .title = "Quill", .authors = &.{}, .root = ids[2], .edition = "I", .language = "en", .rights = "Synthetic", .indexes = undefined, .sources = &.{} };
    const pages = [_]ingest.PageIdentity{.{ .namespace = "front", .boundary = ids[3], .paragraph = ids[4] }};
    var dir: [4096]u8 = undefined;
    var output: [8192]u8 = undefined;
    const scratch = try a.alloc(u8, 4 << 20);
    defer a.free(scratch);
    var w = q.writer.Writer{ .output = &output, .allocator = a, .directory = &dir, .document = ids[0], .revision = ids[1] };
    reg.rights.revoked = true;
    try std.testing.expectError(error.PermissionDenied, ingest.convert(&w, reg, object, metadata, &pages, limits, scratch, .{}));
    reg.rights.revoked = false;
    const draft = try ingest.convert(&w, reg, object, metadata, &pages, limits, scratch, .{});
    defer draft.deinit(a);
    try std.testing.expectEqual(.metadata, draft.origins[0]);
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(draft.bytes), .{}, &.{});
    defer reader.deinit();
    const memory = try a.alloc(u8, 1 << 20);
    defer a.free(memory);
    var query = try q.query.Query.init(&reader, memory, scratch, .{});
    const spans = try query.page("front", "iv");
    try std.testing.expectEqual(2, spans.len);
    try std.testing.expectEqualStrings("Quill", spans[1].text());
}

test "source crops match page pixels and preserve device coordinates" {
    const a = std.testing.allocator;
    pdf.init();
    defer pdf.deinit();
    const doc = try pdf.Document.open(@embedFile("quill.pdf"), limits);
    defer doc.close();
    const page = try doc.load(0);
    defer page.close();
    const image = try page.render(a, 72);
    defer a.free(image.bgra);
    const crop = try page.renderCrop(a, 72, .{ .x = 10, .y = 20, .width = 80, .height = 60 });
    defer a.free(crop.bgra);
    for (0..60) |row| {
        const pos = ((row + 20) * 120 + 10) * 4;
        try std.testing.expectEqualSlices(u8, image.bgra[pos..][0..320], crop.bgra[row * 320 ..][0..320]);
    }
    try std.testing.expectEqual(try page.sourcePoint(image, 60, 50), try page.sourcePoint(crop, 50, 30));
    try std.testing.expectError(error.InvalidDimensions, page.renderCrop(a, 72, .{ .x = 100, .y = 10, .width = 21, .height = 1 }));
    const detail = try page.renderCrop(a, 144, .{ .x = 20, .y = 40, .width = 120, .height = 80 });
    defer a.free(detail.bgra);
    try std.testing.expectEqual(try page.sourcePoint(image, 60, 50), try page.sourcePoint(detail, 100, 60));
}
