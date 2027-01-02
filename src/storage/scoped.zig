const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const catalog = @import("catalog.zig");
const notes = @import("../collaboration/annotations.zig");
const Allocator = std.mem.Allocator;

pub const Fields = struct { partition: fs.Text, record: fs.Text };
pub fn key(a: Allocator, partition: q.Hash, id: q.Id) ![]const u8 {
    if (!q.validId(id)) return error.BadRequest;
    return std.fmt.allocPrint(a, "{s}_{s}", .{ std.fmt.bytesToHex(partition, .lower), std.fmt.bytesToHex(id, .lower) });
}
fn approved(tx: fs.Transaction, table: []const u8, member: []const u8) !bool {
    const record = try tx.get(catalog.Member, table, member) orelse return error.Forbidden;
    const m = try record.fields.decode();
    if (m.state != .approved or (m.expires_at != null and m.expires_at.? <= std.time.timestamp())) return error.Forbidden;
    return m.moderator;
}
pub fn authorize(tx: fs.Transaction, scope: notes.Scope) !bool {
    const member = std.fmt.bytesToHex(scope.member, .lower);
    const moderator = try approved(tx, "memberships", &member);
    if (scope.class_id) |id| _ = try approved(tx, "class_memberships", try std.fmt.allocPrint(tx.arena, "{s}_{s}", .{ std.fmt.bytesToHex(id, .lower), member }));
    try (try catalog.active(tx, scope.document, scope.revision)).readable();
    return moderator;
}
pub fn page(tx: fs.Transaction, collection: []const u8, partition: q.Hash, after: ?q.Id, limit: usize) ![]const fs.Document(Fields) {
    return pageFrom(tx, collection, partition, if (after) |id| try key(tx.arena, partition, id) else null, limit);
}
pub fn pageFrom(tx: fs.Transaction, collection: []const u8, partition: q.Hash, after: ?[]const u8, limit: usize) ![]const fs.Document(Fields) {
    const a = tx.arena;
    const Cursor = struct { before: bool, values: [1]struct { referenceValue: []const u8 } };
    const cursor: ?Cursor = if (after) |id| .{ .before = false, .values = .{.{ .referenceValue = try tx.db.name(a, collection, id) }} } else null;
    const query = .{
        .from = .{.{ .collectionId = collection }},
        .where = .{ .fieldFilter = .{ .field = .{ .fieldPath = "partition" }, .op = "EQUAL", .value = fs.text(&std.fmt.bytesToHex(partition, .lower)) } },
        .orderBy = .{.{ .field = .{ .fieldPath = "__name__" }, .direction = "ASCENDING" }},
        .startAt = cursor,
        .limit = limit,
    };
    const raw = try tx.runQuery(query);
    const Row = struct { document: ?fs.Document(Fields) = null, readTime: ?[]const u8 = null };
    const rows = try std.json.parseFromSliceLeaky([]const Row, a, raw, .{ .ignore_unknown_fields = true });
    if (rows.len > limit + 1) return error.InvalidResponse;
    var result: std.ArrayList(fs.Document(Fields)) = .empty;
    for (rows) |row| {
        const doc = row.document orelse {
            if (row.readTime == null) return error.InvalidResponse;
            continue;
        };
        if (result.items.len >= limit) return error.InvalidResponse;
        try result.append(a, doc);
    }
    return result.items;
}
