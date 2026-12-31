//! Immutable selections. The server captures exact text and context from
//! the active revision. Only the author can remove a contribution.
const std = @import("std");
const q = @import("quilldoc");
const Anchor = @import("anchors.zig").Anchor;
const Allocator = std.mem.Allocator;

pub const Visibility = enum { private, class, hunter };
pub const Scope = struct {
    document: q.Id,
    revision: q.Id,
    member: q.Hash,
    visibility: Visibility = .private,
    class_id: ?q.Id = null,

    pub fn partition(self: Scope) !q.Hash {
        if (!q.validId(self.document) or !q.validId(self.revision) or (self.class_id != null) != (self.visibility == .class)) return error.BadRequest;
        var hash = std.crypto.hash.Blake3.init(.{});
        hash.update("quill/annotations/v1");
        hash.update(&self.document);
        hash.update(@tagName(self.visibility));
        switch (self.visibility) {
            .private => hash.update(&self.member),
            .class => {
                if (!q.validId(self.class_id.?)) return error.BadRequest;
                hash.update(&self.class_id.?);
            },
            .hunter => {},
        }
        var key: q.Hash = undefined;
        hash.final(&key);
        return key;
    }
};

pub const Note = struct {
    id: q.Id,
    author: q.Hash,
    partition: q.Hash,
    anchor: Anchor,
    text: []const u8,

    pub fn check(self: Note, scope: Scope) !void {
        if (!q.validId(self.id) or !std.mem.eql(u8, &self.partition, &try scope.partition()) or !std.mem.eql(u8, &self.anchor.document, &scope.document) or self.text.len > 8192 or !std.unicode.utf8ValidateSlice(self.text)) return error.InvalidAnnotation;
        if (scope.visibility == .private and !std.mem.eql(u8, &self.author, &scope.member)) return error.Forbidden;
    }

    pub fn same(self: Note, other: Note) bool {
        return std.mem.eql(u8, &self.author, &other.author) and std.mem.eql(u8, &self.id, &other.id) and std.mem.eql(u8, &self.partition, &other.partition) and
            std.mem.eql(u8, &self.anchor.node, &other.anchor.node) and std.mem.eql(u8, &self.anchor.revision, &other.anchor.revision) and std.mem.eql(u8, &self.anchor.content, &other.anchor.content) and self.anchor.start == other.anchor.start and self.anchor.end == other.anchor.end and std.mem.eql(u8, self.text, other.text);
    }
};

pub const Action = union(enum) { put: Note, remove: q.Id, list: ?q.Id };
pub const page_size = 10;
pub const Api = struct {
    context: *anyopaque,
    perform: *const fn (*anyopaque, Allocator, Scope, Action) anyerror![]const Note,
};
