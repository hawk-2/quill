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
