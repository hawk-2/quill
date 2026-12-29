// Compile-only ABI check until the full GN dependency tree is pinned.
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
    }
    return count;
}
