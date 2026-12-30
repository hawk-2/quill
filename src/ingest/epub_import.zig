//! Convert XHTML in spine order. The caller supplies persisted node identities
//! and publisher paths. Ambiguous mappings fail for review before publication.
const std = @import("std");
const q = @import("quilldoc");
const pack = @import("pack");
const epub = @import("epub");
const Allocator = std.mem.Allocator;

pub const Identity = struct {
    id: q.Id,
    passage: ?[]const u8 = null,
};
pub const Limits = struct {
    archive: epub.Limits,
    elements: usize,
    depth: usize,
};

const Block = struct {
    identity: Identity,
    kind: q.schema.NodeType,
    children: std.ArrayList(q.Id) = .empty,
    text: std.ArrayList(u8) = .empty,
    runs: std.ArrayList(pack.Run) = .empty,
    fields: [3]pack.Field = undefined,
    count: usize = 0,
    assets: []const []const u8 = &.{},
    anchors: []const pack.Anchor,
    first_row: ?usize = null,

    fn extra(self: *Block, values: []const pack.Field) void {
        @memcpy(self.fields[0..values.len], values);
        self.count = values.len;
    }
};

const Mark = struct {
    node: usize,
    owner: usize,
    run: usize,
};

const Book = struct {
    a: Allocator,
    ids: []const Identity,
    blocks: std.ArrayList(Block) = .empty,
    resources: std.StringHashMapUnmanaged(epub.Item) = .empty,
    images: std.StringHashMapUnmanaged(epub.Asset) = .empty,
    targets: std.StringHashMapUnmanaged(q.Id) = .empty,
    links: std.ArrayList(struct { key: []const u8, owner: usize, run: usize }) = .empty,

    fn add(self: *Book, kind: q.schema.NodeType, parent: ?usize, anchors: []const pack.Anchor) !usize {
        const i = self.blocks.items.len;
        if (i >= self.ids.len) return error.IdentityMismatch;
        const identity = self.ids[i];
        if (parent) |p| try self.blocks.items[p].children.append(self.a, identity.id);
        try self.blocks.append(self.a, .{ .identity = identity, .kind = kind, .anchors = anchors });
        return i;
    }

    fn target(self: *Book, path: []const u8, fragment: []const u8, owner: usize) !void {
        const key = try std.mem.concat(self.a, u8, &.{ path, "#", fragment });
        const item = try self.targets.getOrPut(self.a, key);
        if (item.found_existing) return error.AmbiguousTarget;
        item.value_ptr.* = self.ids[owner].id;
    }

    fn image(self: *Book, archive: epub.Archive, element: epub.Element, block: *Block) !void {
        const path = element.path orelse return error.MissingMember;
        const item = self.resources.get(path) orelse return error.MissingMember;
        const entry = try self.images.getOrPut(self.a, path);
        if (!entry.found_existing) {
            entry.value_ptr.* = try epub.Asset.extract(self.a, archive, item);
            const assets = try self.a.alloc([]const u8, 1);
            assets[0] = entry.value_ptr.bytes;
            block.assets = assets;
        }
        const digest = try self.a.dupe(u8, &entry.value_ptr.hash);
        block.extra(&.{ .{ .bytes = digest }, .{ .text = item.media_type }, .{ .text = try self.a.dupe(u8, element.text) } });
    }

    fn chapter(self: *Book, archive: epub.Archive, content: epub.Content, anchors: []const pack.Anchor) !void {
        const a = self.a;
        const owners = try a.alloc(usize, content.nodes.len);
        var marks: std.ArrayList(Mark) = .empty;
        var ancestors: std.ArrayList(usize) = .empty;
        for (content.nodes, 0..) |element, i| {
            while (ancestors.items.len != 0 and ancestors.getLast() != element.parent) {
                const finished = ancestors.pop().?;
                if (marks.items.len != 0 and marks.getLast().node == finished) {
                    const mark = marks.pop().?;
                    const block = &self.blocks.items[mark.owner];
                    const run = &block.runs.items[mark.run];
                    run.end = block.text.items.len;
                    if (run.start == run.end) return error.EmptyInline;
                }
            }
            try ancestors.append(a, i);
            const parent = if (element.parent) |p| owners[p] else 0;
            var owner = parent;
            const kind: ?q.schema.NodeType = switch (element.kind) {
                .body => .chapter,
                .section, .navigation, .ordered_list, .list, .figure => .section,
                .heading => .heading,
                .paragraph, .caption, .item => .paragraph,
                .quotation => .quotation,
                .footnote => .footnote,
                .verse => .verse,
                .dialogue => .dialogue,
                .image => .image,
                .table => .table,
                .row => .table_row,
                .cell => .table_cell,
                .math => if (element.equation.?.display) .display_equation else .inline_equation,
                else => null,
            };
            if (kind) |node_type| {
                if (marks.items.len != 0) return error.MixedContentReview;
                owner = try self.add(node_type, parent, anchors);
                const block = &self.blocks.items[owner];
                switch (element.kind) {
                    .body => try self.target(content.path, "", owner),
                    .image => try self.image(archive, element, block),
                    .math => {
                        const latex = element.equation.?.latex orelse return error.MathReview;
                        block.extra(&.{.{ .text = try a.dupe(u8, latex) }});
                        try block.text.appendSlice(a, latex);
                    },
                    .dialogue => block.extra(&.{.{ .text = "" }}),
                    .table => block.extra(&.{.{ .number = 0 }}),
                    .row => {
                        const table = &self.blocks.items[parent];
                        if (table.kind != .table) return error.InvalidTable;
                        if (table.first_row == null) table.first_row = owner;
                        block.first_row = parent;
                    },
                    .cell => {
                        if (self.blocks.items[parent].kind != .table_row) return error.InvalidTable;
                        const table = &self.blocks.items[self.blocks.items[parent].first_row.?];
                        if (table.first_row == parent) table.fields[0].number += element.colspan;
                        block.extra(&.{ .{ .number = element.colspan }, .{ .number = element.rowspan } });
                    },
                    else => {},
                }
            } else {
                const block = &self.blocks.items[parent];
                switch (element.kind) {
                    .text, .br => {
                        const text = if (element.kind == .br) "\n" else element.text;
                        if (block.children.items.len > 0 or block.kind == .table or block.kind == .table_row) {
                            if (std.mem.trim(u8, text, " \n\t\r").len != 0) return error.MixedContentReview;
                        } else try block.text.appendSlice(a, text);
                    },
                    .group => {},
                    .link, .emphasis, .strong, .code, .superscript, .subscript => {
                        const run = block.runs.items.len;
                        if (element.kind == .link) {
                            const path = element.path orelse return error.UnresolvedLink;
                            const key = try std.mem.concat(a, u8, &.{ path, "#", element.fragment orelse "" });
                            try self.links.append(a, .{ .key = key, .owner = owner, .run = run });
                        }
                        try marks.append(a, .{ .node = i, .owner = owner, .run = run });
                        try block.runs.append(a, .{ .start = block.text.items.len, .end = 0, .kind = switch (element.kind) {
                            .link => .reference,
                            .emphasis => .emphasis,
                            .strong => .strong,
                            .code => .code,
                            .superscript => .superscript,
                            .subscript => .subscript,
                            else => unreachable,
                        } });
                    },
                    else => unreachable,
                }
            }
            owners[i] = owner;
            if (element.id) |fragment| try self.target(content.path, fragment, owner);
        }
        for (marks.items) |mark| {
            const block = &self.blocks.items[mark.owner];
            const run = &block.runs.items[mark.run];
            run.end = block.text.items.len;
            if (run.start == run.end) return error.EmptyInline;
        }
    }
};

pub fn convert(w: *q.writer.Writer, registration: pack.source.Registration, object: pack.source.Snapshot, metadata: q.writer.Metadata, identities: []const Identity, limits: Limits, scratch: []u8, validation: q.validate.Limits) ![]const u8 {
    try registration.verify(object, limits.archive.bytes);
    if (registration.format != .epub or !std.mem.eql(u8, registration.edition, metadata.edition)) return error.SourceMismatch;
    if (identities.len == 0 or !std.mem.eql(u8, &metadata.root, &identities[0].id)) return error.IdentityMismatch;
    if (identities.len > validation.nodes) return error.ResourceLimit;
    const allocator = w.allocator;
    const archive = try epub.Archive.open(object.bytes, limits.archive);
    defer archive.close();
    var package = try epub.Package.read(archive, allocator);
    defer package.deinit();
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var book = Book{ .a = a, .ids = identities };
    _ = try book.add(.document, null, &.{});
    for (package.manifest.values()) |item| {
        const entry = try book.resources.getOrPut(a, item.path);
        if (entry.found_existing) return error.AmbiguousTarget;
        entry.value_ptr.* = item;
    }
    const sources = try a.alloc(q.schema.Source, 1 + package.spine.len);
    sources[0] = .{ .id = 1, .label = registration.filename, .digest = registration.digest, .media_type = registration.format.mediaType(), .uri = null };
    var remaining = limits.elements;
    for (package.spine, 2..) |chapter, index| {
        if (index > std.math.maxInt(u32)) return error.ResourceLimit;
        const item = chapter.item;
        const bytes = try archive.read(allocator, item.path);
        defer allocator.free(bytes);
        if (bytes.len > std.math.maxInt(u32) or !std.unicode.utf8ValidateSlice(bytes)) return error.UnsupportedEncoding;
        sources[index - 1] = .{ .id = @intCast(index), .label = item.path, .digest = q.hash(bytes), .media_type = item.media_type, .uri = null };
        const anchors = try a.alloc(pack.Anchor, 1);
        anchors[0] = .{ .bytes = .{ .source = @intCast(index), .start = 0, .end = @intCast(bytes.len) } };
        var content = try epub.Content.decode(bytes, limits.archive, allocator, item, remaining, limits.depth);
        defer content.deinit();
        remaining -= content.nodes.len;
        try book.chapter(archive, content, anchors);
    }
    if (book.blocks.items.len != identities.len) return error.IdentityMismatch;
    for (book.links.items) |link| {
        const target = book.targets.get(link.key) orelse return error.UnresolvedLink;
        book.blocks.items[link.owner].runs.items[link.run].target = target;
    }
    const payload = try a.alloc(u8, (1 << 20) - 24);
    const ends = try a.alloc(u32, validation.run_depth);
    const records = try a.alloc(pack.Input, identities.len);
    for (records, book.blocks.items) |*record, block| {
        record.* = .{
            .record = try pack.richRecord(a, payload, block.identity.id, block.kind, block.children.items, block.text.items, block.fields[0..block.count], block.runs.items, ends),
            .anchors = block.anchors,
            .passage = block.identity.passage,
            .assets = block.assets,
        };
    }
    var m = metadata;
    m.sources = sources;
    m.language = package.language;
    m.title = package.title;
    return pack.initial(w, m, records, scratch, validation);
}
