//! Read-only OCF archive. Neither source bytes nor member paths touch the filesystem.
const std = @import("std");
const c = @cImport({
    @cInclude("zip.h");
    @cInclude("libxml/parser.h");
});
const Allocator = std.mem.Allocator;
const equal = std.mem.eql;

pub const Limits = struct {
    bytes: usize,
    entries: usize,
    inflated: usize,
    member: usize,
    depth: usize,
};

fn validatePath(path: []const u8, depth: usize) !void {
    if (path.len == 0 or !std.unicode.utf8ValidateSlice(path) or std.mem.indexOfAny(u8, path, "\\:?#") != null) return error.UnsafePath;
    for (path) |b| if (b < 32 or b == 127) return error.UnsafePath;
    var parts = std.mem.splitScalar(u8, path, '/');
    var n: usize = 0;
    while (parts.next()) |part| {
        if (part.len == 0 or equal(u8, part, ".") or equal(u8, part, "..")) return error.UnsafePath;
        n += 1;
        if (n > depth) return error.DepthLimit;
    }
}

/// Resolve a local, fragment-free resource IRI relative to a member filename.
pub fn resolve(a: Allocator, base: []const u8, href: []const u8, depth: usize) ![]u8 {
    if (href.len == 0 or href[0] == '/') return error.UnsafePath;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    if (std.mem.lastIndexOfScalar(u8, base, '/')) |slash| try buf.appendSlice(a, base[0 .. slash + 1]);
    var parts = std.mem.splitScalar(u8, href, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return error.UnsafePath;
        if (equal(u8, part, ".") or equal(u8, part, "..")) {
            if (parts.peek() == null) return error.UnsafePath;
            if (part.len == 2) {
                if (buf.items.len == 0) return error.UnsafePath;
                const parent = std.mem.lastIndexOfScalar(u8, buf.items[0 .. buf.items.len - 1], '/');
                buf.shrinkRetainingCapacity(if (parent) |p| p + 1 else 0);
            }
            continue;
        }
        const start = buf.items.len;
        var i: usize = 0;
        while (i < part.len) : (i += 1) {
            var b = part[i];
            if (b == '%') {
                if (part.len - i < 3) return error.UnsafePath;
                const hi = std.fmt.charToDigit(part[i + 1], 16) catch return error.UnsafePath;
                const lo = std.fmt.charToDigit(part[i + 2], 16) catch return error.UnsafePath;
                b = (hi << 4) | lo;
                if (b == '/') return error.UnsafePath;
                i += 2;
            }
            try buf.append(a, b);
        }
        try validatePath(buf.items[start..], 1);
        if (parts.peek() != null) try buf.append(a, '/');
    }
    try validatePath(buf.items, depth);
    return buf.toOwnedSlice(a);
}

pub const Archive = struct {
    handle: *c.zip_t,
    limits: Limits,

    pub fn open(bytes: []const u8, limits: Limits) !Archive {
        if (bytes.len > limits.bytes) return error.SourceTooLarge;
        const mime = "application/epub+zip";
        if (bytes.len < 58 or !equal(u8, bytes[0..4], "PK\x03\x04") or !equal(u8, bytes[26..30], "\x08\x00\x00\x00") or !equal(u8, bytes[30..58], "mimetype" ++ mime)) return error.InvalidEpub;
        var err: c.zip_error_t = undefined;
        c.zip_error_init(&err);
        defer c.zip_error_fini(&err);
        const src = c.zip_source_buffer_create(bytes.ptr, bytes.len, 0, &err) orelse return error.CreateSource;
        const zip = c.zip_open_from_source(src, c.ZIP_RDONLY | c.ZIP_CHECKCONS, &err) orelse {
            c.zip_source_free(src);
            return error.InvalidArchive;
        };
        errdefer c.zip_discard(zip);
        const count = c.zip_get_num_entries(zip, 0);
        if (count < 2) return error.InvalidEpub;
        if (count > limits.entries) return error.EntryLimit;
        var remaining = limits.inflated;
        for (0..@intCast(count)) |i| {
            var stat: c.zip_stat_t = undefined;
            c.zip_stat_init(&stat);
            if (c.zip_stat_index(zip, i, c.ZIP_FL_ENC_RAW, &stat) != 0) return error.InvalidArchive;
            const name = std.mem.span(stat.name);
            const dir = std.mem.endsWith(u8, name, "/");
            try validatePath(if (dir) name[0 .. name.len - 1] else name, limits.depth);
            if (dir and stat.size != 0) return error.InvalidArchive;
            if (stat.encryption_method != c.ZIP_EM_NONE or (stat.comp_method != c.ZIP_CM_STORE and stat.comp_method != c.ZIP_CM_DEFLATE)) return error.UnsupportedMember;
            if (stat.size > limits.member or stat.size > remaining) return error.InflationLimit;
            remaining -= @intCast(stat.size);
            if (equal(u8, name, "mimetype") and (stat.size != mime.len or stat.comp_method != c.ZIP_CM_STORE)) return error.InvalidEpub;
        }
        const archive = Archive{ .handle = zip, .limits = limits };
        var header: [mime.len]u8 = undefined;
        try archive.readExact("mimetype", &header);
        if (!equal(u8, &header, mime)) return error.InvalidEpub;
        return archive;
    }

    pub fn close(self: Archive) void {
        c.zip_discard(self.handle);
    }

    fn readExact(self: Archive, name: [:0]const u8, out: []u8) !void {
        const file = c.zip_fopen(self.handle, name.ptr, c.ZIP_FL_ENC_RAW) orelse return error.MissingMember;
        const n = c.zip_fread(file, out.ptr, out.len);
        var extra: u8 = undefined;
        const eof = c.zip_fread(file, &extra, 1);
        const status = c.zip_fclose(file);
        if (n != out.len or eof != 0 or status != 0) return error.CorruptMember;
    }

    pub fn read(self: Archive, a: Allocator, path: []const u8) ![]u8 {
        try validatePath(path, self.limits.depth);
        const name = try a.dupeZ(u8, path);
        defer a.free(name);
        var stat: c.zip_stat_t = undefined;
        c.zip_stat_init(&stat);
        if (c.zip_stat(self.handle, name.ptr, c.ZIP_FL_ENC_RAW, &stat) != 0) return error.MissingMember;
        if (stat.size > self.limits.member) return error.InflationLimit;
        const bytes = try a.alloc(u8, @intCast(stat.size));
        errdefer a.free(bytes);
        try self.readExact(name, bytes);
        return bytes;
    }
};

const container_ns = "urn:oasis:names:tc:opendocument:xmlns:container";
const opf = "http://www.idpf.org/2007/opf";
const dc = "http://purl.org/dc/elements/1.1/";
const Node = [*c]c.xmlNode;

fn is(node: Node, ns: []const u8, name: []const u8) bool {
    return node != null and node.*.type == c.XML_ELEMENT_NODE and node.*.ns != null and node.*.ns.*.href != null and equal(u8, std.mem.span(node.*.ns.*.href), ns) and equal(u8, std.mem.span(node.*.name), name);
}

fn child(parent: Node, ns: []const u8, name: []const u8) !Node {
    var n = parent.*.children;
    while (n != null) : (n = n.*.next) if (is(n, ns, name)) return n;
    return error.MissingElement;
}

fn copyString(a: Allocator, value: [*c]u8) ![]const u8 {
    if (value == null) return error.MissingValue;
    defer c.xmlFree.?(value);
    const s = std.mem.trim(u8, std.mem.span(value), " \n\r\t");
    if (s.len == 0) return error.MissingValue;
    return a.dupe(u8, s);
}

fn attr(a: Allocator, node: Node, key: [:0]const u8) ![]const u8 {
    return copyString(a, c.xmlGetNoNsProp(node, key.ptr));
}

const Xml = struct {
    doc: *c.xmlDoc,
    root: Node,

    fn parse(archive: Archive, a: Allocator, path: []const u8, ns: []const u8, name: []const u8) !Xml {
        const bytes = try archive.read(a, path);
        defer a.free(bytes);
        return decode(bytes, ns, name);
    }

    fn decode(bytes: []const u8, ns: []const u8, name: []const u8) !Xml {
        if (bytes.len > std.math.maxInt(c_int)) return error.InflationLimit;
        const flags = c.XML_PARSE_NONET | c.XML_PARSE_NO_XXE | c.XML_PARSE_NOERROR | c.XML_PARSE_NOWARNING;
        const doc = c.xmlReadMemory(bytes.ptr, @intCast(bytes.len), null, null, flags) orelse return error.InvalidXml;
        errdefer c.xmlFreeDoc(doc);
        if (doc.*.extSubset != null) return error.Doctype;
        const dtd = doc.*.intSubset;
        if (dtd != null and (!equal(u8, ns, html) or !equal(u8, std.mem.span(dtd.*.name), "html") or dtd.*.children != null or dtd.*.SystemID != null or dtd.*.ExternalID != null)) return error.Doctype;
        const root = c.xmlDocGetRootElement(doc);
        if (!is(root, ns, name)) return error.InvalidRoot;
        return .{ .doc = doc, .root = root };
    }
    fn close(self: Xml) void {
        c.xmlFreeDoc(self.doc);
    }
};

pub const Item = struct {
    path: []const u8,
    media_type: []const u8,
};

pub const Chapter = struct { item: Item, linear: bool };

pub const Package = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    title: []const u8,
    language: []const u8,
    identifier: []const u8,
    manifest: std.StringArrayHashMapUnmanaged(Item),
    spine: []const Chapter,
    navigation: ?Item,

    pub fn deinit(self: *Package) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn read(archive: Archive, allocator: Allocator) !Package {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        const path = blk: {
            const container = try Xml.parse(archive, allocator, "META-INF/container.xml", container_ns, "container");
            defer container.close();
            const files = try child(container.root, container_ns, "rootfiles");
            const file = try child(files, container_ns, "rootfile");
            if (!equal(u8, try attr(a, file, "media-type"), "application/oebps-package+xml")) return error.UnsupportedPackage;
            const p = try attr(a, file, "full-path");
            try validatePath(p, archive.limits.depth);
            break :blk p;
        };
        const xml = try Xml.parse(archive, allocator, path, opf, "package");
        defer xml.close();
        const meta = try child(xml.root, opf, "metadata");
        const title = try copyString(a, c.xmlNodeGetContent(try child(meta, dc, "title")));
        const language = try copyString(a, c.xmlNodeGetContent(try child(meta, dc, "language")));
        const uid = try attr(a, xml.root, "unique-identifier");
        var identifier: ?[]const u8 = null;
        var n = meta.*.children;
        while (n != null) : (n = n.*.next) {
            if (!is(n, dc, "identifier") or c.xmlHasNsProp(n, "id", null) == null) continue;
            if (equal(u8, uid, try attr(a, n, "id"))) {
                if (identifier != null) return error.DuplicateId;
                identifier = try copyString(a, c.xmlNodeGetContent(n));
            }
        }
        var items: std.StringArrayHashMapUnmanaged(Item) = .empty;
        var nav: ?Item = null;
        n = (try child(xml.root, opf, "manifest")).*.children;
        while (n != null) : (n = n.*.next) {
            if (!is(n, opf, "item")) continue;
            if (items.count() >= archive.limits.entries) return error.EntryLimit;
            const id = try attr(a, n, "id");
            if (items.contains(id)) return error.DuplicateId;
            const href = try resolve(a, path, try attr(a, n, "href"), archive.limits.depth);
            const member = try a.dupeZ(u8, href);
            if (c.zip_name_locate(archive.handle, member.ptr, c.ZIP_FL_ENC_RAW) < 0) return error.MissingMember;
            const item = Item{ .path = href, .media_type = try attr(a, n, "media-type") };
            try items.put(a, id, item);
            if (c.xmlHasNsProp(n, "properties", null) != null) {
                var props = std.mem.tokenizeAny(u8, try attr(a, n, "properties"), " \r\n\t");
                while (props.next()) |p| {
                    if (!equal(u8, p, "nav")) continue;
                    if (nav != null or !equal(u8, item.media_type, "application/xhtml+xml")) return error.InvalidNavigation;
                    nav = item;
                }
            }
        }
        var spine: std.ArrayList(Chapter) = .empty;
        n = (try child(xml.root, opf, "spine")).*.children;
        while (n != null) : (n = n.*.next) {
            if (!is(n, opf, "itemref")) continue;
            if (spine.items.len >= archive.limits.entries) return error.EntryLimit;
            const item = items.get(try attr(a, n, "idref")) orelse return error.UnknownItem;
            const linear = if (c.xmlHasNsProp(n, "linear", null) != null) try attr(a, n, "linear") else "yes";
            if (!equal(u8, linear, "yes") and !equal(u8, linear, "no")) return error.InvalidSpine;
            try spine.append(a, .{ .item = item, .linear = equal(u8, linear, "yes") });
        }
        if (spine.items.len == 0) return error.InvalidSpine;
        return .{ .arena = arena, .path = path, .title = title, .language = language, .identifier = identifier orelse return error.MissingIdentifier, .manifest = items, .navigation = nav, .spine = spine.items };
    }
};

const html = "http://www.w3.org/1999/xhtml";
const epub_ns = "http://www.idpf.org/2007/ops";
const mathml = "http://www.w3.org/1998/Math/MathML";

pub const Element = struct {
    pub const Kind = enum {
        body,
        section,
        heading,
        paragraph,
        quotation,
        verse,
        dialogue,
        footnote,
        figure,
        caption,
        image,
        table,
        row,
        cell,
        navigation,
        link,
        ordered_list,
        list,
        item,
        emphasis,
        strong,
        code,
        superscript,
        subscript,
        br,
        text,
        group,
        math,
    };
    parent: ?usize,
    kind: Kind,
    id: ?[]const u8 = null,
    text: []const u8 = "",
    path: ?[]const u8 = null,
    fragment: ?[]const u8 = null,
    colspan: u16 = 1,
    rowspan: u16 = 1,
    equation: ?Equation = null,
};

const tags = std.StaticStringMap(Element.Kind).initComptime(.{
    .{ "body", .body },       .{ "section", .section },      .{ "article", .section },
    .{ "h1", .heading },      .{ "h2", .heading },           .{ "h3", .heading },
    .{ "h4", .heading },      .{ "h5", .heading },           .{ "h6", .heading },
    .{ "p", .paragraph },     .{ "blockquote", .quotation }, .{ "q", .quotation },
    .{ "pre", .verse },       .{ "figure", .figure },        .{ "figcaption", .caption },
    .{ "img", .image },       .{ "table", .table },          .{ "tr", .row },
    .{ "th", .cell },         .{ "td", .cell },              .{ "nav", .navigation },
    .{ "a", .link },          .{ "ol", .ordered_list },      .{ "ul", .list },
    .{ "li", .item },         .{ "em", .emphasis },          .{ "i", .emphasis },
    .{ "b", .strong },        .{ "strong", .strong },        .{ "code", .code },
    .{ "sup", .superscript }, .{ "sub", .subscript },        .{ "br", .br },
});

fn optionalAttr(a: Allocator, node: Node, key: [:0]const u8) !?[]const u8 {
    return attr(a, node, key) catch |err| switch (err) {
        error.MissingValue => null,
        else => return err,
    };
}

fn kindOf(n: Node) ?Element.Kind {
    if (is(n, mathml, "math")) return .math;
    if (n.*.ns == null or n.*.ns.*.href == null or !equal(u8, std.mem.span(n.*.ns.*.href), html)) return null;
    const name = std.mem.span(n.*.name);
    for ([_][]const u8{ "script", "style", "object", "iframe", "embed", "template", "form", "canvas", "audio", "video", "noscript" }) |blocked| if (equal(u8, name, blocked)) return null;
    const roles = c.xmlGetNsProp(n, "type", epub_ns);
    if (roles != null) {
        defer c.xmlFree.?(roles);
        var parts = std.mem.tokenizeAny(u8, std.mem.span(roles), " \r\n\t");
        while (parts.next()) |role| {
            if (equal(u8, role, "footnote") or equal(u8, role, "endnote")) return .footnote;
            if (equal(u8, role, "verse") or equal(u8, role, "poem")) return .verse;
            if (equal(u8, role, "dialogue")) return .dialogue;
        }
    }
    return tags.get(name) orelse .group;
}

fn span(a: Allocator, n: Node, key: [:0]const u8) !u16 {
    const s = (try optionalAttr(a, n, key)) orelse return 1;
    for (s) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidSpan;
    const value = std.fmt.parseInt(u16, s, 10) catch return error.InvalidSpan;
    if (value == 0) return error.InvalidSpan;
    return value;
}

/// Preorder nodes retain mixed-content ordering. No source markup is executable.
pub const Content = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    nodes: []const Element,
    anchors: std.StringHashMapUnmanaged(usize),

    pub fn deinit(self: *Content) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn read(archive: Archive, allocator: Allocator, item: Item, max_nodes: usize, max_depth: usize) !Content {
        const bytes = try archive.read(allocator, item.path);
        defer allocator.free(bytes);
        return decode(bytes, archive.limits, allocator, item, max_nodes, max_depth);
    }

    pub fn decode(bytes: []const u8, limits: Limits, allocator: Allocator, item: Item, max_nodes: usize, max_depth: usize) !Content {
        if (bytes.len > limits.member) return error.InflationLimit;
        if (!equal(u8, item.media_type, "application/xhtml+xml")) return error.UnsupportedContent;
        const xml = try Xml.decode(bytes, html, "html");
        defer xml.close();
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        const path = try a.dupe(u8, item.path);
        var nodes: std.ArrayList(Element) = .empty;
        var anchors: std.StringHashMapUnmanaged(usize) = .empty;
        const body = try child(xml.root, html, "body");
        var n = body;
        var parent: ?usize = null;
        var depth: usize = 1;
        while (true) {
            if (depth > max_depth) return error.DepthLimit;
            const kind: ?Element.Kind = switch (n.*.type) {
                c.XML_ELEMENT_NODE => kindOf(n),
                c.XML_TEXT_NODE, c.XML_CDATA_SECTION_NODE => .text,
                else => null,
            };
            if (kind) |k| {
                if (nodes.items.len >= max_nodes) return error.NodeLimit;
                var element = Element{ .parent = parent, .kind = k };
                if (k == .text) {
                    element.text = try a.dupe(u8, std.mem.span(n.*.content));
                } else {
                    element.id = try optionalAttr(a, n, "id");
                    if (element.id) |id| {
                        const entry = try anchors.getOrPut(a, id);
                        if (entry.found_existing) return error.DuplicateId;
                        entry.value_ptr.* = nodes.items.len;
                    }
                }
                switch (k) {
                    .math => element.equation = try Equation.read(a, n, max_depth - depth + 1),
                    .cell => {
                        element.colspan = try span(a, n, "colspan");
                        element.rowspan = try span(a, n, "rowspan");
                    },
                    .link, .image => {
                        if (try optionalAttr(a, n, if (k == .image) "src" else "href")) |ref| {
                            const cut = std.mem.indexOfScalar(u8, ref, '#') orelse ref.len;
                            element.path = if (cut == 0) path else try resolve(a, path, ref[0..cut], limits.depth);
                            if (cut < ref.len) element.fragment = ref[cut + 1 ..];
                        }
                        if (k == .image) {
                            if (element.path == null) return error.MissingValue;
                            element.text = (try optionalAttr(a, n, "alt")) orelse "";
                        }
                    },
                    else => {},
                }
                try nodes.append(a, element);
                if (n.*.children != null and k != .math and k != .image) {
                    parent = nodes.items.len - 1;
                    depth += 1;
                    n = n.*.children;
                    continue;
                }
            }
            while (n != body and n.*.next == null) {
                n = n.*.parent;
                parent = nodes.items[parent.?].parent;
                depth -= 1;
            }
            if (n == body) break;
            n = n.*.next;
        }
        return .{ .arena = arena, .path = path, .nodes = nodes.items, .anchors = anchors };
    }
};

pub const Equation = struct {
    /// Inert XML only. Keep the archive for exact source bytes and inherited namespaces.
    source: []const u8,
    display: bool,
    latex: ?[]const u8,

    fn read(a: Allocator, n: Node, depth: usize) !Equation {
        const buf = c.xmlBufferCreate() orelse return error.OutOfMemory;
        defer c.xmlBufferFree(buf);
        const len = c.xmlNodeDump(buf, n.*.doc, n, 0, 0);
        if (len < 0) return error.InvalidXml;
        const source = try a.dupe(u8, c.xmlBufferContent(buf)[0..@intCast(len)]);
        const display = equal(u8, (try optionalAttr(a, n, "display")) orelse "inline", "block");
        var out: std.ArrayList(u8) = .empty;
        const supported = try convert(a, n, &out, @min(depth, 32));
        return .{ .source = source, .display = display, .latex = if (supported and out.items.len != 0) out.items else null };
    }

    fn convert(a: Allocator, n: Node, out: *std.ArrayList(u8), depth: usize) Allocator.Error!bool {
        if (depth == 0) return false;
        if (is(n, mathml, "mi") or is(n, mathml, "mn") or is(n, mathml, "mo")) {
            const token = n.*.children;
            if (token == null or token.*.next != null or token.*.type != c.XML_TEXT_NODE) return false;
            const value = std.mem.trim(u8, std.mem.span(token.*.content), " \t\n\r");
            if (value.len == 0) return false;
            if (is(n, mathml, "mi")) {
                if (value.len != 1 or !std.ascii.isAlphabetic(value[0])) return false;
            } else if (is(n, mathml, "mn")) {
                for (value) |ch| if (!std.ascii.isDigit(ch) and ch != '.') return false;
            } else if (value.len != 1 or std.mem.indexOfScalar(u8, "+-*/=(),<>", value[0]) == null) return false;
            try out.appendSlice(a, value);
            return true;
        }
        const frac = is(n, mathml, "mfrac");
        const sup = is(n, mathml, "msup");
        const sub = is(n, mathml, "msub");
        const sqrt = is(n, mathml, "msqrt");
        const pair = frac or sup or sub;
        if (!pair and !sqrt and !is(n, mathml, "math") and !is(n, mathml, "mrow")) return false;
        if (frac and n.*.properties != null) return false;
        if (frac) try out.appendSlice(a, "\\frac");
        if (sqrt) try out.appendSlice(a, "\\sqrt{");
        var count: usize = 0;
        var node = n.*.children;
        while (node != null) : (node = node.*.next) {
            if (node.*.type == c.XML_COMMENT_NODE) continue;
            if (node.*.type == c.XML_TEXT_NODE and std.mem.trim(u8, std.mem.span(node.*.content), " \r\n\t").len == 0) continue;
            if (pair and count >= 2) return false;
            if (count == 1 and (sub or sup)) try out.append(a, if (sub) '_' else '^');
            if (pair) try out.append(a, '{');
            if (!try convert(a, node, out, depth - 1)) return false;
            if (pair) try out.append(a, '}');
            count += 1;
        }
        if (sqrt) try out.append(a, '}');
        return if (pair) count == 2 else count > 0;
    }
};

/// Source-derived bytes only. Media declarations are untrusted and must be
/// checked against a decoder before display, including for raster images.
pub const Asset = struct {
    bytes: []u8,
    hash: [32]u8,

    pub fn extract(a: Allocator, archive: Archive, item: Item) !Asset {
        if (!std.mem.startsWith(u8, item.media_type, "image/") or item.media_type.len == 6) return error.UnsupportedAsset;
        const bytes = try archive.read(a, item.path);
        errdefer a.free(bytes);
        if (bytes.len == 0) return error.EmptyAsset;
        var hash: [32]u8 = undefined;
        std.crypto.hash.Blake3.hash(bytes, &hash, .{});
        return .{ .bytes = bytes, .hash = hash };
    }
};
