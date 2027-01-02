const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const scoped = @import("scoped.zig");
const notes = @import("../collaboration/annotations.zig");
const Allocator = std.mem.Allocator;

const Fields = scoped.Fields;
const key = scoped.key;
const collection = "annotations";
fn decode(tx: fs.Transaction, scope: notes.Scope, doc: fs.Document(Fields)) !notes.Note {
    const note = try std.json.parseFromSliceLeaky(notes.Note, tx.arena, doc.fields.record.stringValue, .{});
    try note.check(scope);
    const name = try tx.db.name(tx.arena, collection, try key(tx.arena, note.partition, note.id));
    if (!std.mem.eql(u8, doc.name, name) or !std.mem.eql(u8, doc.fields.partition.stringValue, &std.fmt.bytesToHex(note.partition, .lower))) return error.InvalidResponse;
    return note;
}
fn list(tx: fs.Transaction, scope: notes.Scope, partition: q.Hash, after: ?q.Id) ![]const notes.Note {
    const a = tx.arena;
    var result: std.ArrayList(notes.Note) = .empty;
    var last = after;
    for (try scoped.page(tx, collection, partition, after, notes.page_size)) |doc| {
        const note = try decode(tx, scope, doc);
        if (last) |id| if (std.mem.order(u8, &id, &note.id) != .lt) return error.InvalidResponse;
        last = note.id;
        try result.append(a, note);
    }
    return result.items;
}

pub const Annotations = struct {
    db: fs.Firestore,

    pub fn api(self: *Annotations) notes.Api {
        return .{ .context = self, .perform = perform };
    }

    fn perform(ctx: *anyopaque, a: Allocator, scope: notes.Scope, action: notes.Action) ![]const notes.Note {
        const self: *Annotations = @ptrCast(@alignCast(ctx));
        const partition = try scope.partition();
        var tx = try self.db.begin(a);
        defer tx.abort();
        _ = try scoped.authorize(tx, scope);
        const id = switch (action) {
            .list => |after| return list(tx, scope, partition, after),
            .put => |note| blk: {
                try note.check(scope);
                if (!std.mem.eql(u8, &note.author, &scope.member) or !std.mem.eql(u8, &note.anchor.revision, &scope.revision)) return error.Forbidden;
                break :blk note.id;
            },
            .remove => |target| target,
        };
        const name_key = try key(a, partition, id);
        if (try tx.get(Fields, collection, name_key)) |doc| {
            const stored = try decode(tx, scope, doc);
            if (!std.mem.eql(u8, &stored.author, &scope.member)) return error.Forbidden;
            if (action == .remove) {
                try tx.commit(.{.{ .delete = doc.name, .currentDocument = .{ .updateTime = doc.updateTime } }});
            } else if (!stored.same(action.put)) return error.Conflict;
        } else if (action == .put) {
            const fields = Fields{ .partition = fs.text(&std.fmt.bytesToHex(partition, .lower)), .record = fs.text(try std.json.Stringify.valueAlloc(a, action.put, .{})) };
            try tx.commit(.{.{ .update = .{ .name = try self.db.name(a, collection, name_key), .fields = fields }, .currentDocument = .{ .exists = false } }});
        }
        return &.{};
    }
};
