const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const catalog = @import("catalog.zig");
const notes = @import("../collaboration/annotations.zig");
const Allocator = std.mem.Allocator;

const Fields = struct { partition: fs.Text, record: fs.Text };
const collection = "annotations";
fn key(a: Allocator, partition: q.Hash, id: q.Id) ![]const u8 {
    if (!q.validId(id)) return error.BadRequest;
    return std.fmt.allocPrint(a, "{s}_{s}", .{ std.fmt.bytesToHex(partition, .lower), std.fmt.bytesToHex(id, .lower) });
}
fn approved(tx: fs.Transaction, table: []const u8, member: []const u8) !void {
    const record = try tx.get(catalog.Member, table, member) orelse return error.Forbidden;
    const m = try record.fields.decode();
    if (m.state != .approved or (m.expires_at != null and m.expires_at.? <= std.time.timestamp())) return error.Forbidden;
}
fn decode(tx: fs.Transaction, scope: notes.Scope, doc: fs.Document(Fields)) !notes.Note {
    const note = try std.json.parseFromSliceLeaky(notes.Note, tx.arena, doc.fields.record.stringValue, .{});
    try note.check(scope);
    const name = try tx.db.name(tx.arena, collection, try key(tx.arena, note.partition, note.id));
    if (!std.mem.eql(u8, doc.name, name) or !std.mem.eql(u8, doc.fields.partition.stringValue, &std.fmt.bytesToHex(note.partition, .lower))) return error.InvalidResponse;
    return note;
}
fn list(tx: fs.Transaction, scope: notes.Scope, partition: q.Hash, after: ?q.Id) ![]const notes.Note {
    const a = tx.arena;
    const Cursor = struct { before: bool, values: [1]struct { referenceValue: []const u8 } };
    const cursor: ?Cursor = if (after) |id| .{ .before = false, .values = .{.{ .referenceValue = try tx.db.name(a, collection, try key(a, partition, id)) }} } else null;
    const query = .{
        .from = .{.{ .collectionId = collection }},
        .where = .{ .fieldFilter = .{ .field = .{ .fieldPath = "partition" }, .op = "EQUAL", .value = fs.text(&std.fmt.bytesToHex(partition, .lower)) } },
        .orderBy = .{.{ .field = .{ .fieldPath = "__name__" }, .direction = "ASCENDING" }},
        .startAt = cursor,
        .limit = notes.page_size,
    };
    const raw = try tx.runQuery(query);
    const Row = struct { document: ?fs.Document(Fields) = null, readTime: ?[]const u8 = null };
    const rows = try std.json.parseFromSliceLeaky([]const Row, a, raw, .{ .ignore_unknown_fields = true });
    if (rows.len > notes.page_size + 1) return error.InvalidResponse;
    var result: std.ArrayList(notes.Note) = .empty;
    var last = after;
    for (rows) |row| {
        const doc = row.document orelse {
            if (row.readTime == null) return error.InvalidResponse;
            continue;
        };
        if (result.items.len >= notes.page_size) return error.InvalidResponse;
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
        const member = std.fmt.bytesToHex(scope.member, .lower);
        try approved(tx, "memberships", &member);
        if (scope.class_id) |id| try approved(tx, "class_memberships", try std.fmt.allocPrint(a, "{s}_{s}", .{ std.fmt.bytesToHex(id, .lower), member }));
        _ = try catalog.active(tx, scope.document, scope.revision);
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
