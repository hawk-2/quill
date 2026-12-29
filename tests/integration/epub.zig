const std = @import("std");
const c = @cImport({
    @cInclude("zip.h");
    @cInclude("zlib.h");
    @cInclude("libxml/parser.h");
});

test "libzip rejects truncated archive and returns owned error" {
    var err: c.zip_error_t = undefined;
    c.zip_error_init(&err);
    defer c.zip_error_fini(&err);
    const src = c.zip_source_buffer_create("PK", 2, 0, &err) orelse return error.SourceFailure;
    defer c.zip_source_free(src);
    try std.testing.expect(c.zip_open_from_source(src, c.ZIP_RDONLY, &err) == null);
    try std.testing.expectEqual(c.ZIP_ER_NOZIP, c.zip_error_code_zip(&err));
}

test "libxml2 parses synthetic container without external entities" {
    const xml = "<container><rootfiles/></container>";
    const flags = c.XML_PARSE_NONET | c.XML_PARSE_NO_XXE | c.XML_PARSE_NOERROR | c.XML_PARSE_NOWARNING;
    const doc = c.xmlReadMemory(xml, xml.len, null, null, flags) orelse return error.Parse;
    defer c.xmlFreeDoc(doc);
    try std.testing.expectEqualStrings("container", std.mem.span(c.xmlDocGetRootElement(doc).*.name));
    try std.testing.expect(c.xmlReadMemory(xml, xml.len - 1, null, null, flags) == null);
}

test "linked EPUB libraries match pinned versions" {
    try std.testing.expectEqualStrings("1.4", std.mem.span(c.zlibVersion()));
    try std.testing.expectEqualStrings("1.12.1", std.mem.span(c.zip_libzip_version()));
    try std.testing.expectEqualStrings("21504", std.mem.span(c.xmlParserVersion));
}

fn writeContainer(dst: *c.zip_source_t, err: *c.zip_error_t, xml: []const u8) !void {
    const archive = c.zip_open_from_source(dst, c.ZIP_CREATE | c.ZIP_TRUNCATE, err) orelse return error.CreateArchive;
    c.zip_source_keep(dst);
    errdefer c.zip_discard(archive);
    const entry = c.zip_source_buffer(archive, xml.ptr, xml.len, 0) orelse return error.CreateEntry;
    const index = c.zip_file_add(archive, "META-INF/container.xml", entry, 0);
    if (index < 0) {
        c.zip_source_free(entry);
        return error.AddEntry;
    }
    if (c.zip_set_file_compression(archive, @intCast(index), c.ZIP_CM_DEFLATE, 6) != 0) return error.SetCompression;
    if (c.zip_close(archive) != 0) return error.WriteArchive;
}

test "libzip round trip uses static zlib and parses the recovered container" {
    const xml = "<container><rootfiles><rootfile full-path='book.opf'/></rootfiles></container>";
    var err: c.zip_error_t = undefined;
    c.zip_error_init(&err);
    defer c.zip_error_fini(&err);
    const source = c.zip_source_buffer_create(null, 0, 0, &err) orelse return error.CreateSource;
    defer c.zip_source_free(source);
    try writeContainer(source, &err, xml);
    const archive = c.zip_open_from_source(source, c.ZIP_RDONLY | c.ZIP_CHECKCONS, &err) orelse return error.OpenArchive;
    c.zip_source_keep(source);
    defer c.zip_discard(archive);
    var stat: c.zip_stat_t = undefined;
    c.zip_stat_init(&stat);
    try std.testing.expectEqual(0, c.zip_stat_index(archive, 0, 0, &stat));
    try std.testing.expectEqual(c.ZIP_CM_DEFLATE, stat.comp_method);
    const file = c.zip_fopen(archive, "META-INF/container.xml", 0) orelse return error.OpenEntry;
    var bytes: [xml.len + 1]u8 = undefined;
    const n = c.zip_fread(file, &bytes, bytes.len);
    try std.testing.expectEqual(0, c.zip_fclose(file));
    try std.testing.expectEqual(@as(c.zip_int64_t, xml.len), n);
    try std.testing.expectEqualSlices(u8, xml, bytes[0..xml.len]);
    const doc = c.xmlReadMemory(&bytes, @intCast(n), null, null, c.XML_PARSE_NONET | c.XML_PARSE_NO_XXE) orelse return error.Parse;
    defer c.xmlFreeDoc(doc);
    try std.testing.expectEqualStrings("container", std.mem.span(c.xmlDocGetRootElement(doc).*.name));
}
