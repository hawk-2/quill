const std = @import("std");
const q = @import("root.zig");
const w = q.wire;
pub const Kind = enum(u16) { manifest = 1, index_root, index_page, semantic, asset, revision };
pub const Codec = enum(u8) { raw, zstd };

/// Caller owns output and directory scratch. Input chunks must not alias either.
/// Finish validates the complete file before exposing it as a document.
pub const Writer = struct {
    output: []u8,
    allocator: std.mem.Allocator,
    directory: []u8,
    document: q.Id,
    revision: q.Id,
    used: usize = 128,
    count: usize = 0,
    last: u32 = 0,

    pub fn append(self: *Writer, id: u32, kind: Kind, codec: Codec, bytes: []const u8) !void {
        if (id <= self.last or (self.count == 0 and (id != 1 or kind != .manifest))) return error.InvalidFormat;
        if (self.count >= self.directory.len / 64 or self.used > self.output.len) return error.ResourceLimit;
        var entry = w.Entry{ .id = id, .kind = @intFromEnum(kind), .codec = @intFromEnum(codec), .offset = self.used, .stored = bytes.len, .decoded = bytes.len, .digest = undefined };
        try entry.check();
        const dst = self.output[self.used..];
        if (dst.len < bytes.len and codec == .raw) return error.ResourceLimit;
        const stored = switch (codec) {
            .raw => blk: {
                if (dst.ptr != bytes.ptr) @memcpy(dst[0..bytes.len], bytes);
                break :blk dst[0..bytes.len];
            },
            .zstd => try q.frame.encode(self.allocator, bytes, dst),
        };
        const padding = (8 - stored.len % 8) % 8;
        if (padding > dst.len - stored.len) return error.ResourceLimit;
        @memset(dst[stored.len..][0..padding], 0);
        entry.stored = stored.len;
        entry.digest = q.hash(stored);
        try entry.write(self.directory[self.count * 64 ..][0..64]);
        self.used += stored.len + padding;
        self.last = id;
        self.count += 1;
    }

    pub fn finish(self: *Writer, scratch: []u8, limits: q.validate.Limits) ![]const u8 {
        const bytes = try self.finishLayout();
        try q.validate.structure(bytes, scratch, limits);
        return bytes;
    }

    /// Framing only, for inspection or testing incomplete structures.
    pub fn finishLayout(self: *Writer) ![]const u8 {
        if (self.count == 0) return error.InvalidFormat;
        const dir = self.directory[0 .. self.count * 64];
        if (dir.len > self.output.len - self.used) return error.ResourceLimit;
        const h = w.Header{ .document = self.document, .revision = self.revision, .size = self.used + dir.len, .directory_offset = self.used, .directory_hash = q.hash(dir) };
        try h.write(self.output[0..128]);
        @memcpy(self.output[self.used..][0..dir.len], dir);
        return self.output[0 .. self.used + dir.len];
    }
};

pub const Metadata = struct {
    root: q.Id,
    title: []const u8,
    authors: []const []const u8,
    edition: []const u8,
    language: []const u8,
    rights: []const u8,
    indexes: [8]u32,
    sources: []const q.schema.Source,
    publisher: []const u8 = "",
    isbn: []const u8 = "",
    previous: ?q.Id = null,
    maps: []const u32 = &.{},
};

fn textField(enc: *q.cbor.Encoder, key: u8, text: []const u8) !void {
    try enc.head(.uint, key);
    try enc.string(.text, text);
}
fn idField(enc: *q.cbor.Encoder, key: u8, id: q.Id) !void {
    if (!q.validId(id)) return error.InvalidFormat;
    try enc.head(.uint, key);
    try enc.string(.bytes, &id);
}

/// Encode directly into the unused output buffer, reserving the directory entry
/// only after the manifest has passed schema validation.
pub fn manifest(writer: *Writer, m: Metadata) !void {
    if (writer.count != 0) return error.InvalidFormat;
    if (writer.output.len < 128 or writer.directory.len < 64) return error.ResourceLimit;
    const dst = writer.output[128..];
    var enc = q.cbor.Encoder{ .dst = dst[0..@min(dst.len, 16 << 20)] };
    try enc.head(.map, 14);
    try idField(&enc, 1, writer.document);
    try idField(&enc, 2, writer.revision);
    try textField(&enc, 3, m.title);
    try enc.head(.uint, 4);
    try enc.head(.array, m.authors.len);
    for (m.authors) |name| try enc.string(.text, name);
    try textField(&enc, 5, m.edition);
    try textField(&enc, 6, m.language);
    try idField(&enc, 7, m.root);
    try enc.head(.uint, 8);
    try enc.head(.map, 8);
    for (m.indexes, 1..) |id, k| {
        try enc.head(.uint, k);
        try enc.head(.uint, id);
    }
    try enc.head(.uint, 9);
    try enc.head(.array, m.sources.len);
    for (m.sources) |source| {
        try enc.head(.map, 5);
        try enc.head(.uint, 1);
        try enc.head(.uint, source.id);
        try textField(&enc, 2, source.media_type);
        try enc.head(.uint, 3);
        try enc.string(.bytes, &source.digest);
        try textField(&enc, 4, source.label);
        try enc.head(.uint, 5);
        if (source.uri) |uri| try enc.string(.text, uri) else try enc.head(.simple, 22);
    }
    try textField(&enc, 10, m.rights);
    if (m.previous) |prev| try idField(&enc, 11, prev) else {
        try enc.head(.uint, 11);
        try enc.head(.simple, 22);
    }
    try enc.head(.uint, 12);
    try enc.head(.array, m.maps.len);
    for (m.maps) |id| try enc.head(.uint, id);
    try textField(&enc, 13, m.publisher);
    try textField(&enc, 14, m.isbn);
    const payload = try enc.finish();
    const ids = try writer.allocator.alloc(u32, m.sources.len);
    defer writer.allocator.free(ids);
    _ = try q.schema.Manifest.parseFor(payload, writer.document, writer.revision, ids);
    try writer.append(1, .manifest, .raw, payload);
}

pub const Mapping = struct {
    old: q.Id,
    replacements: []const q.Id,
    kind: q.schema.Revision.Kind,
};

pub fn revisionMap(dst: []u8, mappings: []const Mapping) ![]const u8 {
    var enc = q.cbor.Encoder{ .dst = dst[0..@min(dst.len, 1 << 20)] };
    try enc.head(.array, mappings.len);
    for (mappings) |m| {
        try enc.head(.map, 3);
        try idField(&enc, 1, m.old);
        try enc.head(.uint, 2);
        try enc.head(.array, m.replacements.len);
        for (m.replacements) |id| try enc.string(.bytes, &id);
        try enc.head(.uint, 3);
        try enc.head(.uint, @intFromEnum(m.kind));
    }
    const bytes = try enc.finish();
    var items = (try q.cbor.parse(bytes)).children();
    while (items.rest.len > 0) _ = try q.schema.Revision.parse(try items.next());
    return bytes;
}
