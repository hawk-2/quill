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

const epub = @import("epub");
const a = std.testing.allocator;
const limits = epub.Limits{ .bytes = 65536, .entries = 8, .inflated = 4096, .member = 2048, .depth = 4 };
const Member = struct { name: [:0]const u8, data: []const u8 };

fn fixture(members: []const Member) ![]u8 {
    var err: c.zip_error_t = undefined;
    c.zip_error_init(&err);
    defer c.zip_error_fini(&err);
    const source = c.zip_source_buffer_create(null, 0, 0, &err) orelse return error.CreateSource;
    defer c.zip_source_free(source);
    {
        const zip = c.zip_open_from_source(source, c.ZIP_CREATE | c.ZIP_TRUNCATE, &err) orelse return error.CreateArchive;
        c.zip_source_keep(source);
        errdefer c.zip_discard(zip);
        for (0..members.len + 1) |i| {
            const m = if (i == 0) Member{ .name = "mimetype", .data = "application/epub+zip" } else members[i - 1];
            const entry = c.zip_source_buffer(zip, m.data.ptr, m.data.len, 0) orelse return error.CreateEntry;
            const index = c.zip_file_add(zip, m.name.ptr, entry, 0);
            if (index < 0) {
                c.zip_source_free(entry);
                return error.AddEntry;
            }
            if (c.zip_set_file_compression(zip, @intCast(index), if (i == 0) c.ZIP_CM_STORE else c.ZIP_CM_DEFLATE, 0) != 0) return error.SetCompression;
        }
        if (c.zip_close(zip) != 0) return error.WriteArchive;
    }
    if (c.zip_source_open(source) != 0) return error.OpenSource;
    var bytes: [65536]u8 = undefined;
    const n = c.zip_source_read(source, &bytes, bytes.len);
    if (c.zip_source_close(source) != 0 or n < 0) return error.ReadSource;
    return a.dupe(u8, bytes[0..@intCast(n)]);
}

test "OCF validates archive budgets before reading members" {
    const data = "synthetic text" ** 60;
    const bytes = try fixture(&.{.{ .name = "Text/book.xhtml", .data = data }});
    defer a.free(bytes);
    const archive = try epub.Archive.open(bytes, limits);
    defer archive.close();
    const content = try archive.read(a, "Text/book.xhtml");
    defer a.free(content);
    try std.testing.expectEqualStrings(data, content);
    try std.testing.expectError(error.MissingMember, archive.read(a, "absent"));
    try std.testing.expectError(error.InvalidArchive, epub.Archive.open(bytes[0 .. bytes.len - 12], limits));
    var cap = limits;
    cap.entries = 1;
    try std.testing.expectError(error.EntryLimit, epub.Archive.open(bytes, cap));
    cap = limits;
    cap.inflated = data.len + 19;
    try std.testing.expectError(error.InflationLimit, epub.Archive.open(bytes, cap));
    cap = limits;
    cap.depth = 1;
    try std.testing.expectError(error.DepthLimit, epub.Archive.open(bytes, cap));
    bytes[30] = 'X';
    try std.testing.expectError(error.InvalidEpub, epub.Archive.open(bytes, limits));
}

test "reject unsafe archive names and external or escaping IRIs" {
    const bytes = try fixture(&.{.{ .name = "../escaped", .data = "x" }});
    defer a.free(bytes);
    try std.testing.expectError(error.UnsafePath, epub.Archive.open(bytes, limits));
    const base = "OPS/package.opf";
    const path = try epub.resolve(a, base, "../Text/./a%20b.xhtml", 4);
    defer a.free(path);
    try std.testing.expectEqualStrings("Text/a b.xhtml", path);
    for ([_][]const u8{ "", "//host", "/root", "https://host", "file:a", "../../x", "%2e%2e/x", "a%2fb", "a%5cb", "a%00", "a%ff", "a%2", "a//b", "a?b", "a#b" }) |bad| {
        try std.testing.expectError(error.UnsafePath, epub.resolve(a, base, bad, 4));
    }
}

const containerXml =
    \\<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
    \\<rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
    \\</container>
;
const packageXml =
    \\<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="uid" version="3.0">
    \\<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    \\<dc:title>Study &amp; review</dc:title><dc:language>en</dc:language>
    \\<dc:identifier>other</dc:identifier><dc:identifier id="uid">synthetic</dc:identifier></metadata>
    \\<manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    \\<item id="b" href="../b.xhtml" media-type="application/xhtml+xml"/></manifest>
    \\<spine><itemref idref="b"/><itemref idref="a" linear="no"/></spine></package>
;

fn readPackage(container: []const u8, package: []const u8) !epub.Package {
    const bytes = try fixture(&.{
        .{ .name = "META-INF/container.xml", .data = container },
        .{ .name = "OPS/book.opf", .data = package },
        .{ .name = "OPS/a.xhtml", .data = "<html/>" },
        .{ .name = "b.xhtml", .data = "<html/>" },
    });
    defer a.free(bytes);
    const archive = try epub.Archive.open(bytes, limits);
    defer archive.close();
    return epub.Package.read(archive, a);
}

test "package owns metadata, manifest and spine in reading order" {
    var package = try readPackage(containerXml, packageXml);
    defer package.deinit();
    try std.testing.expectEqualStrings("Study & review", package.title);
    try std.testing.expectEqualStrings("synthetic", package.identifier);
    try std.testing.expectEqualStrings("en", package.language);
    try std.testing.expectEqualStrings("OPS/a.xhtml", package.navigation.?.path);
    try std.testing.expectEqual(2, package.manifest.count());
    try std.testing.expectEqual(2, package.spine.len);
    try std.testing.expectEqualStrings("b.xhtml", package.spine[0].item.path);
    try std.testing.expect(package.spine[0].linear);
    try std.testing.expect(!package.spine[1].linear);
}
test "reject DTDs, wrong namespaces and dangling spine references" {
    try std.testing.expectError(error.Doctype, readPackage("<!DOCTYPE container SYSTEM 'https://example.invalid/dtd'>" ++ containerXml, packageXml));
    try std.testing.expectError(error.InvalidRoot, readPackage("<container/>", packageXml));
    const bad = try std.mem.replaceOwned(u8, a, packageXml, "idref=\"b\"", "idref=\"z\"");
    defer a.free(bad);
    try std.testing.expectError(error.UnknownItem, readPackage(containerXml, bad));
}

fn parseChapter(data: []const u8, nodes: usize, depth: usize) !epub.Content {
    const bytes = try fixture(&.{.{ .name = "OPS/chapter.xhtml", .data = data }});
    defer a.free(bytes);
    const archive = try epub.Archive.open(bytes, limits);
    defer archive.close();
    return epub.Content.read(archive, a, .{ .path = "OPS/chapter.xhtml", .media_type = "application/xhtml+xml" }, nodes, depth);
}

const start = "<html xmlns='http://www.w3.org/1999/xhtml' xmlns:epub='http://www.idpf.org/2007/ops'><body>";
const end = "</body></html>";
test "mixed XHTML retains anchors and drops active subtrees" {
    var chapter = try parseChapter(start ++
        "<nav><a href='#s'>Start</a></nav><section id='s'><p>A<em>B</em>C<script>bad</script><iframe>bad</iframe></p>" ++
        "<aside epub:type='footnote' id='fn'>note</aside><img src='../picture.png' alt='map' onclick='bad'/>" ++
        "<table><tr><td colspan='2'>value</td></tr></table></section>" ++ end, 32, 8);
    defer chapter.deinit();
    const nodes = chapter.nodes;
    try std.testing.expectEqual(.navigation, nodes[1].kind);
    try std.testing.expectEqualStrings("s", nodes[2].fragment.?);
    try std.testing.expectEqual(4, chapter.anchors.get("s").?);
    try std.testing.expectEqualStrings("A", nodes[6].text);
    try std.testing.expectEqual(.emphasis, nodes[7].kind);
    try std.testing.expectEqual(7, nodes[8].parent.?);
    try std.testing.expectEqualStrings("C", nodes[9].text);
    try std.testing.expectEqual(5, nodes[9].parent.?);
    try std.testing.expectEqual(.footnote, nodes[chapter.anchors.get("fn").?].kind);
    try std.testing.expectEqualStrings("picture.png", nodes[12].path.?);
    try std.testing.expectEqualStrings("map", nodes[12].text);
    try std.testing.expectEqual(2, nodes[15].colspan);
    for (nodes) |node| try std.testing.expect(!std.mem.eql(u8, node.text, "bad"));
}
test "reject unsafe chapter links, duplicate anchors and excess structure" {
    try std.testing.expectError(error.UnsafePath, parseChapter(start ++ "<img src='https://example.invalid/a'/>" ++ end, 4, 4));
    try std.testing.expectError(error.DuplicateId, parseChapter(start ++ "<p id='p'/><p id='p'/>" ++ end, 4, 4));
    try std.testing.expectError(error.DepthLimit, parseChapter(start ++ "<p>Hi</p>" ++ end, 4, 2));
    try std.testing.expectError(error.NodeLimit, parseChapter(start ++ "<p>Hi</p>" ++ end, 2, 4));
}

test "allow bare HTML doctype and retain unsupported MathML as inert source" {
    const prefix = "<math xmlns='http://www.w3.org/1998/Math/MathML' display='block'>";
    var chapter = try parseChapter("<!DOCTYPE html>" ++ start ++ prefix ++
        "<mfrac><msup><mi>x</mi><mn>2</mn></msup><msqrt><mn>3</mn></msqrt></mfrac></math>" ++
        prefix ++ "<mi>\\input</mi></math>" ++ end, 16, 12);
    defer chapter.deinit();
    const good = chapter.nodes[1].equation.?;
    try std.testing.expect(good.display);
    try std.testing.expectEqualStrings("\\frac{{x}^{2}}{\\sqrt{3}}", good.latex.?);
    const bad = chapter.nodes[2].equation.?;
    try std.testing.expect(bad.latex == null);
    try std.testing.expect(std.mem.indexOf(u8, bad.source, "\\input") != null);
    try std.testing.expectError(error.Doctype, parseChapter("<!DOCTYPE html [<!ENTITY a 'test'>]>" ++ start ++ end, 16, 12));
}

test "equal image assets from different paths have a shared content key" {
    const svg = "<svg xmlns='http://www.w3.org/2000/svg'><circle r='1'/></svg>";
    const bytes = try fixture(&.{ .{ .name = "a.svg", .data = svg }, .{ .name = "b.svg", .data = svg } });
    defer a.free(bytes);
    const archive = try epub.Archive.open(bytes, limits);
    defer archive.close();
    const first = try epub.Asset.extract(a, archive, .{ .path = "a.svg", .media_type = "image/svg+xml" });
    defer a.free(first.bytes);
    const second = try epub.Asset.extract(a, archive, .{ .path = "b.svg", .media_type = "image/svg+xml" });
    defer a.free(second.bytes);
    try std.testing.expectEqualStrings(svg, first.bytes);
    try std.testing.expectEqual(first.hash, second.hash);
    try std.testing.expectError(error.UnsupportedAsset, epub.Asset.extract(a, archive, .{ .path = "a.svg", .media_type = "text/html" }));
}

test "registered EPUB becomes a searchable revision with cross-chapter references" {
    const q = @import("quilldoc");
    const pack = @import("pack");
    const ingest = @import("epub_import");
    const chapter = start ++ "<p id='p'>Study <strong>Quill</strong></p><table><tr><td>cell</td></tr></table>" ++ end;
    const nav = start ++ "<nav><a href='../b.xhtml#p'>Go</a></nav>" ++ end;
    const bytes = try fixture(&.{
        .{ .name = "META-INF/container.xml", .data = containerXml },
        .{ .name = "OPS/book.opf", .data = packageXml },
        .{ .name = "OPS/a.xhtml", .data = nav },
        .{ .name = "b.xhtml", .data = chapter },
    });
    defer a.free(bytes);
    const object = pack.source.Snapshot{ .name = "book", .generation = 2, .bytes = bytes };
    const reg = try pack.source.Registration.register(.{ .work = "Test", .edition = "I", .filename = "test.epub", .registered_ms = 1, .rights = .{ .evidence = "fixture", .ingest = true } }, .{ .subject = "test", .can_ingest = true }, object, limits.bytes);
    var ids: [8]ingest.Identity = undefined;
    for (&ids, 1..) |*item, i| item.* = .{ .id = .{ 1, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, @intCast(i) } };
    ids[2].passage = "chapter/p";
    const metadata = q.writer.Metadata{ .title = "", .authors = &.{}, .root = ids[0].id, .edition = "I", .language = "", .rights = "Synthetic", .indexes = undefined, .sources = &.{} };
    var dir: [4096]u8 = undefined;
    var output: [8192]u8 = undefined;
    const scratch = try a.alloc(u8, 4 << 20);
    defer a.free(scratch);
    var w = q.writer.Writer{ .output = &output, .allocator = a, .directory = &dir, .document = .{ 1, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 12 }, .revision = .{ 1, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 13 } };
    const file = try ingest.convert(&w, reg, object, metadata, &ids, .{ .archive = limits, .elements = 64, .depth = 12 }, scratch, .{});
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(file), .{}, &.{});
    defer reader.deinit();
    const memory = try a.alloc(u8, 1 << 20);
    defer a.free(memory);
    var query = try q.query.Query.init(&reader, memory, scratch, .{});
    const spans = try query.passage("chapter/p");
    try std.testing.expectEqualStrings("Study Quill", spans[0].text());
    const navigation = try query.node(ids[7].id);
    try std.testing.expectEqualStrings("Go", navigation.text);
    const fields = try q.schema.Fields.parse(try q.cbor.parse(navigation.payload), 0xfe);
    var runs = (try fields.get(7, .array)).children();
    const link = try q.schema.Fields.parse(try runs.next(), 0x1e);
    try std.testing.expectEqual(ids[2].id, try link.id(4));
}

fn fuzzReference(_: void, bytes: []const u8) !void {
    if (bytes.len > 4096) return;
    const path = epub.resolve(a, "OPS/book.opf", bytes, 16) catch |err| switch (err) {
        error.UnsafePath, error.DepthLimit => return,
        else => return err,
    };
    defer a.free(path);
    try std.testing.expect(std.unicode.utf8ValidateSlice(path));
    try std.testing.expect(std.mem.indexOfAny(u8, path, "\\:\x00?#") == null);
    var parts = std.mem.splitScalar(u8, path, '/');
    var count: usize = 0;
    while (parts.next()) |part| {
        try std.testing.expect(part.len != 0 and !std.mem.eql(u8, part, ".") and !std.mem.eql(u8, part, ".."));
        count += 1;
    }
    try std.testing.expect(count <= 16);
}

test "fuzz archive references and local resolution invariants" {
    try std.testing.fuzz({}, fuzzReference, .{ .corpus = &.{ "../a", "./b%20c", "%2e%2e/file", "//host", "%00", "%ff", "a%2Fb", "a/../../x" } });
}
