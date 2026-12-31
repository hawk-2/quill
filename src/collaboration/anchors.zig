//! Offsets are UTF-8 bytes. Captured strings borrow the query arena and
//! must be serialized or copied before the query is released.
const std = @import("std");
const q = @import("quilldoc");
const Record = q.schema.Record;
const Query = q.query.Query;
const context = 32;

fn boundary(text: []const u8, index: usize) bool {
    return index == text.len or (index < text.len and text[index] & 0xc0 != 0x80);
}

pub const Anchor = struct {
    document: q.Id,
    revision: q.Id,
    node: q.Id,
    content: q.Hash,
    start: u32,
    end: u32,
    exact: []const u8,
    prefix: []const u8,
    suffix: []const u8,

    pub fn capture(query: *Query, id: q.Id, start: u32, end: u32) !Anchor {
        const record = try query.node(id);
        return fromRecord(query.reader.header.document, query.reader.header.revision, record, start, end);
    }

    pub fn fromRecord(document: q.Id, revision: q.Id, record: Record, start: u32, end: u32) !Anchor {
        const text = record.text;
        if (!q.validId(document) or !q.validId(revision) or start >= end or end - start > 4096 or !boundary(text, start) or !boundary(text, end)) return error.InvalidAnchor;
        var first: usize = start -| context;
        while (!boundary(text, first)) first += 1;
        var last = @min(text.len, end +| context);
        while (!boundary(text, last)) last -= 1;
        return .{ .document = document, .revision = revision, .node = record.id, .content = record.contentHash(), .start = start, .end = end, .exact = text[start..end], .prefix = text[first..start], .suffix = text[end..last] };
    }

    fn validate(self: Anchor) !void {
        if (!q.validId(self.document) or !q.validId(self.revision) or !q.validId(self.node) or self.start >= self.end or self.end - self.start != self.exact.len or self.exact.len > 4096 or self.prefix.len > context or self.prefix.len > self.start or self.suffix.len > context or std.mem.allEqual(u8, &self.content, 0)) return error.InvalidAnchor;
        for ([_][]const u8{ self.prefix, self.exact, self.suffix }) |part| if (!std.unicode.utf8ValidateSlice(part)) return error.InvalidAnchor;
    }

    fn matches(self: Anchor, text: []const u8, start: usize) bool {
        if (start > text.len or self.prefix.len > start or !std.mem.startsWith(u8, text[start..], self.exact)) return false;
        return std.mem.endsWith(u8, text[0..start], self.prefix) and std.mem.startsWith(u8, text[start + self.exact.len ..], self.suffix);
    }

    fn consider(self: Anchor, record: Record, revision: q.Id, found: *?Anchor) !void {
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, record.text, pos, self.exact)) |start| {
            pos = start + 1;
            if (!self.matches(record.text, start)) continue;
            if (found.* != null) return error.AmbiguousAnchor;
            found.* = try fromRecord(self.document, revision, record, @intCast(start), @intCast(start + self.exact.len));
        }
    }

    /// Never search unrelated passages. Keep the stored anchor intact on
    /// ambiguity, deletion, missing revision history or context mismatch.
    pub fn resolve(self: Anchor, query: *Query) !?Anchor {
        try self.validate();
        const header = query.reader.header;
        if (!std.mem.eql(u8, &header.document, &self.document)) return error.RevisionMismatch;
        const same: ?Record = query.node(self.node) catch |err| switch (err) {
            error.UnresolvedReference => null,
            else => return err,
        };
        if (same) |record| {
            if (std.mem.eql(u8, &record.contentHash(), &self.content)) {
                if (!self.matches(record.text, self.start)) return error.InvalidAnchor;
                return try fromRecord(self.document, header.revision, record, self.start, self.end);
            }
        }
        if (std.mem.eql(u8, &header.revision, &self.revision)) return error.InvalidAnchor;
        const prior = query.manifest.previous orelse return null;
        if (!std.mem.eql(u8, &prior, &self.revision)) return null;
        var found: ?Anchor = null;
        if (try query.mapping(self.revision, self.node)) |change| {
            if (change.replacements.n > 128) return error.ResourceLimit;
            var ids = change.replacements.children();
            while (ids.rest.len > 0) {
                const id = (try ids.next()).body[0..16].*;
                const record = try query.node(id);
                try self.consider(record, header.revision, &found);
            }
        } else if (same) |record| try self.consider(record, header.revision, &found);
        return found;
    }
};
