//! One serial PDFium worker per process. The caller retains source bytes until close.
const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @cImport({
    @cInclude("fpdfview.h");
    @cInclude("fpdf_text.h");
    @cInclude("fpdf_doc.h");
    @cInclude("fpdf_edit.h");
});

pub const Limits = struct {
    bytes: usize,
    pages: u32,
    glyphs: usize,
    objects: usize,
    pixels: usize,
    label_bytes: usize,
};

pub fn init() void {
    c.FPDF_InitLibrary();
}
pub fn deinit() void {
    c.FPDF_DestroyLibrary();
}

pub const Document = struct {
    handle: c.FPDF_DOCUMENT,
    pages: u32,
    limits: Limits,

    pub fn open(bytes: []const u8, limits: Limits) !Document {
        if (bytes.len > limits.bytes) return error.SourceTooLarge;
        if (!std.mem.startsWith(u8, bytes, "%PDF-")) return error.InvalidPdf;
        const doc = c.FPDF_LoadMemDocument64(bytes.ptr, bytes.len, null) orelse return switch (c.FPDF_GetLastError()) {
            c.FPDF_ERR_PASSWORD, c.FPDF_ERR_SECURITY => error.ProtectedPdf,
            else => error.InvalidPdf,
        };
        errdefer c.FPDF_CloseDocument(doc);
        const count = c.FPDF_GetPageCount(doc);
        if (count <= 0) return error.InvalidPdf;
        if (count > limits.pages) return error.PageLimit;
        return .{ .handle = doc, .pages = @intCast(count), .limits = limits };
    }

    pub fn close(self: Document) void {
        c.FPDF_CloseDocument(self.handle);
    }

    pub fn load(self: Document, ordinal: u32) !Page {
        if (ordinal >= self.pages) return error.NoSuchPage;
        const handle = c.FPDF_LoadPage(self.handle, @intCast(ordinal)) orelse return error.InvalidPage;
        errdefer c.FPDF_ClosePage(handle);
        const width = c.FPDF_GetPageWidth(handle);
        const height = c.FPDF_GetPageHeight(handle);
        if (!std.math.isFinite(width) or !std.math.isFinite(height) or width <= 0 or height <= 0) return error.InvalidPage;
        return .{ .doc = self, .handle = handle, .ordinal = ordinal, .width = width, .height = height };
    }
};

pub const Box = struct {
    left: f64,
    bottom: f64,
    right: f64,
    top: f64,
    fn checked(self: Box) !Box {
        inline for (std.meta.fields(Box)) |f| if (!std.math.isFinite(@field(self, f.name))) return error.InvalidGeometry;
        if (self.left > self.right or self.bottom > self.top) return error.InvalidGeometry;
        return self;
    }
};
pub const Glyph = struct { scalar: ?u21, bounds: ?Box };
pub const Object = struct {
    kind: enum { text, path, image, shading, form, unknown },
    bounds: Box,
};
pub const Raster = struct {
    width: c_int,
    height: c_int,
    bgra: []u8,
    viewport: Page.Crop,
    ordinal: u32,
};

pub const Page = struct {
    doc: Document,
    handle: c.FPDF_PAGE,
    ordinal: u32,
    width: f64,
    height: f64,

    pub fn close(self: Page) void {
        c.FPDF_ClosePage(self.handle);
    }

    /// All returned slices belong to the caller. Missing metadata stays missing.
    pub fn label(self: Page, allocator: Allocator) !?[]u8 {
        const index: c_int = @intCast(self.ordinal);
        const len = c.FPDF_GetPageLabel(self.doc.handle, index, null, 0);
        if (len == 0) return null;
        if (len > self.doc.limits.label_bytes) return error.LabelLimit;
        if (len % 2 != 0) return error.InvalidLabel;
        const units = try allocator.alloc(u16, len / 2);
        defer allocator.free(units);
        if (c.FPDF_GetPageLabel(self.doc.handle, index, units.ptr, len) != len or units[units.len - 1] != 0) return error.InvalidLabel;
        if (units.len == 1) return null;
        const text = units[0 .. units.len - 1];
        if (std.mem.indexOfScalar(u16, text, 0) != null) return error.InvalidLabel;
        return try std.unicode.utf16LeToUtf8Alloc(allocator, text);
    }

    pub fn glyphs(self: Page, allocator: Allocator) ![]Glyph {
        const text = c.FPDFText_LoadPage(self.handle) orelse return error.InvalidPage;
        defer c.FPDFText_ClosePage(text);
        const count = c.FPDFText_CountChars(text);
        if (count < 0) return error.InvalidPage;
        if (count > self.doc.limits.glyphs) return error.GlyphLimit;
        const result = try allocator.alloc(Glyph, @intCast(count));
        errdefer allocator.free(result);
        for (result, 0..) |*glyph, i| {
            const index: c_int = @intCast(i);
            const value = c.FPDFText_GetUnicode(text, index);
            var b: Box = undefined;
            glyph.* = .{
                .scalar = if (value != 0 and value <= 0x10ffff and std.unicode.utf8ValidCodepoint(@intCast(value))) @intCast(value) else null,
                .bounds = if (c.FPDFText_GetCharBox(text, index, &b.left, &b.right, &b.bottom, &b.top) != 0) try b.checked() else null,
            };
        }
        return result;
    }

    pub fn objects(self: Page, allocator: Allocator) ![]Object {
        const count = c.FPDFPage_CountObjects(self.handle);
        if (count < 0) return error.InvalidPage;
        if (count > self.doc.limits.objects) return error.ObjectLimit;
        const result = try allocator.alloc(Object, @intCast(count));
        errdefer allocator.free(result);
        for (result, 0..) |*object, i| {
            const obj = c.FPDFPage_GetObject(self.handle, @intCast(i)) orelse return error.InvalidPage;
            var l: f32 = undefined;
            var b: f32 = undefined;
            var r: f32 = undefined;
            var t: f32 = undefined;
            if (c.FPDFPageObj_GetBounds(obj, &l, &b, &r, &t) == 0) return error.InvalidGeometry;
            object.* = .{
                .kind = switch (c.FPDFPageObj_GetType(obj)) {
                    c.FPDF_PAGEOBJ_TEXT => .text,
                    c.FPDF_PAGEOBJ_PATH => .path,
                    c.FPDF_PAGEOBJ_IMAGE => .image,
                    c.FPDF_PAGEOBJ_SHADING => .shading,
                    c.FPDF_PAGEOBJ_FORM => .form,
                    else => .unknown,
                },
                .bounds = try (Box{ .left = l, .bottom = b, .right = r, .top = t }).checked(),
            };
        }
        return result;
    }

    pub fn render(self: Page, allocator: Allocator, dpi: u16) !Raster {
        return self.renderCrop(allocator, dpi, null);
    }
    pub const Crop = struct { x: c_int, y: c_int, width: c_int, height: c_int };
    /// Render only the selected device rectangle with the full page transform.
    pub fn renderCrop(self: Page, allocator: Allocator, dpi: u16, rect: ?Crop) !Raster {
        const w = @ceil(self.width * @as(f64, @floatFromInt(dpi)) / 72);
        const h = @ceil(self.height * @as(f64, @floatFromInt(dpi)) / 72);
        if (w < 1 or h < 1 or w > std.math.maxInt(c_int) / 4 or h > std.math.maxInt(c_int)) return error.InvalidDimensions;
        const full_width: c_int = @intFromFloat(w);
        const full_height: c_int = @intFromFloat(h);
        const crop = rect orelse Crop{ .x = 0, .y = 0, .width = full_width, .height = full_height };
        const width = crop.width;
        const height = crop.height;
        if (width <= 0 or height <= 0 or crop.x < 0 or crop.y < 0 or crop.x > full_width - width or crop.y > full_height - height) return error.InvalidDimensions;
        const pixels = try std.math.mul(usize, @intCast(width), @intCast(height));
        if (pixels > self.doc.limits.pixels) return error.PixelLimit;
        const bytes = try allocator.alloc(u8, try std.math.mul(usize, pixels, 4));
        errdefer allocator.free(bytes);
        const bitmap = c.FPDFBitmap_CreateEx(width, height, c.FPDFBitmap_BGRA, bytes.ptr, width * 4) orelse return error.InvalidBitmap;
        defer c.FPDFBitmap_Destroy(bitmap);
        @memset(bytes, 255);
        c.FPDF_RenderPageBitmap(bitmap, self.handle, -crop.x, -crop.y, full_width, full_height, 0, 0);
        return .{ .width = width, .height = height, .bgra = bytes, .ordinal = self.ordinal, .viewport = .{ .x = crop.x, .y = crop.y, .width = full_width, .height = full_height } };
    }

    pub fn sourcePoint(self: Page, raster: Raster, x: c_int, y: c_int) ![2]f64 {
        var pt: [2]f64 = undefined;
        const view = raster.viewport;
        if (raster.ordinal != self.ordinal or x < 0 or y < 0 or x > raster.width or y > raster.height or c.FPDF_DeviceToPage(self.handle, -view.x, -view.y, view.width, view.height, 0, x, y, &pt[0], &pt[1]) == 0 or !std.math.isFinite(pt[0]) or !std.math.isFinite(pt[1])) return error.InvalidGeometry;
        return pt;
    }
};
pub const regions = @import("regions.zig");

/// Namespace selection belongs to the edition. Repeated labels are valid and
/// must not cause another physical page to be overwritten.
pub const PrintedPage = struct {
    ordinal: u32,
    namespace: []const u8,
    label: []const u8,
    origin: enum { correction, metadata, margin },
};

/// Borrowed metadata and overrides must outlive the result. A margin candidate
/// refers to caller-owned scratch and is never automatically human-verified.
pub fn printedPage(ordinal: u32, namespace: []const u8, correction: ?[]const u8, metadata: ?[]const u8, height: f64, glyphs: []const Glyph, layout: []const regions.Line, scratch: *[16]u8) !?PrintedPage {
    if (namespace.len == 0 or !std.unicode.utf8ValidateSlice(namespace)) return error.InvalidNamespace;
    if (correction orelse metadata) |label| {
        if (label.len == 0 or !std.unicode.utf8ValidateSlice(label)) return error.InvalidLabel;
        return .{ .ordinal = ordinal, .namespace = namespace, .label = label, .origin = if (correction != null) .correction else .metadata };
    }
    if (height <= 0 or !std.math.isFinite(height)) return error.InvalidGeometry;
    var candidate: ?[]const u8 = null;
    outer: for (layout) |line| {
        if (line.page != ordinal or line.first > line.end or line.end > glyphs.len) return error.InvalidLayout;
        const box = line.bounds orelse continue;
        if (box.bottom < 0 or box.top > height or (box.bottom < height * 0.9 and box.top > height * 0.1)) continue;
        var buf: [16]u8 = undefined;
        var len: usize = 0;
        var trailing = false;
        for (glyphs[line.first..line.end]) |glyph| {
            const ch = glyph.scalar orelse continue :outer;
            if (ch > 127) continue :outer;
            const byte: u8 = @intCast(ch);
            if (std.ascii.isWhitespace(byte)) {
                if (len > 0) trailing = true;
                continue;
            }
            if (trailing or len == buf.len) continue :outer;
            if (std.ascii.isDigit(byte)) {
                if (len > 0 and !std.ascii.isDigit(buf[0])) continue :outer;
            } else if (std.mem.indexOfScalar(u8, "ivxlcdmIVXLCDM", byte) == null or (len > 0 and std.ascii.isDigit(buf[0]))) continue :outer;
            buf[len] = byte;
            len += 1;
        }
        if (len == 0) continue;
        if (candidate) |prev| {
            if (!std.mem.eql(u8, prev, buf[0..len])) return null;
        } else {
            @memcpy(scratch[0..len], buf[0..len]);
            candidate = scratch[0..len];
        }
    }
    return .{ .ordinal = ordinal, .namespace = namespace, .label = candidate orelse return null, .origin = .margin };
}
