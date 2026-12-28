const std = @import("std");
const c = @cImport({
    @cInclude("zip.h");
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
