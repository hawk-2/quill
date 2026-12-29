const std = @import("std");
const pdf = @cImport({
    @cInclude("fpdfview.h");
    @cInclude("fpdf_text.h");
});

export fn probePage(bytes: [*]const u8, len: usize) c_int {
    pdf.FPDF_InitLibrary();
    defer pdf.FPDF_DestroyLibrary();
    const doc = pdf.FPDF_LoadMemDocument64(bytes, len, null) orelse return -1;
    defer pdf.FPDF_CloseDocument(doc);
    const page = pdf.FPDF_LoadPage(doc, 0) orelse return -1;
    defer pdf.FPDF_ClosePage(page);
    const bitmap = pdf.FPDFBitmap_Create(64, 64, 0) orelse return -1;
    defer pdf.FPDFBitmap_Destroy(bitmap);
    if (pdf.FPDFBitmap_FillRect(bitmap, 0, 0, 64, 64, 0xffffffff) == 0) return -1;
    pdf.FPDF_RenderPageBitmap(bitmap, page, 0, 0, 64, 64, 0, 0);
    const text = pdf.FPDFText_LoadPage(page) orelse return -1;
    defer pdf.FPDFText_ClosePage(text);
    const count = pdf.FPDFText_CountChars(text);
    if (count > 0) {
        var left: f64 = undefined;
        var right: f64 = undefined;
        var bottom: f64 = undefined;
        var top: f64 = undefined;
        if (pdf.FPDFText_GetCharBox(text, 0, &left, &right, &bottom, &top) == 0) return -1;
        if (left >= right or bottom >= top or pdf.FPDFText_GetUnicode(text, 0) != 'Q') return -1;
        const stride = pdf.FPDFBitmap_GetStride(bitmap);
        if (stride < 64 * 4) return -1;
        const pixels: [*]const u8 = @ptrCast(pdf.FPDFBitmap_GetBuffer(bitmap) orelse return -1);
        if (std.mem.allEqual(u8, pixels[0 .. 64 * @as(usize, @intCast(stride))], 255)) return -1;
    }
    return count;
}

test "render synthetic text, extract geometry and reject truncation" {
    const bytes = @embedFile("quill.pdf");
    try std.testing.expectEqual(5, probePage(bytes, bytes.len));
    try std.testing.expectEqual(-1, probePage(bytes, 9));
}
