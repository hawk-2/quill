const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const scoped = @import("scoped.zig");
const community = @import("../solutions/community.zig");
const Allocator = std.mem.Allocator;
const collection = "solution_revisions";
const equal = std.mem.eql;

fn decode(tx: fs.Transaction, target: community.Target, doc: fs.Document(scoped.Fields)) !community.Revision {
    const item = try std.json.parseFromSliceLeaky(community.Revision, tx.arena, doc.fields.record.stringValue, .{});
    try item.check(target);
    const name = try tx.db.name(tx.arena, collection, try scoped.key(tx.arena, item.partition, item.id));
    if (!equal(u8, doc.name, name) or !equal(u8, doc.fields.partition.stringValue, &std.fmt.bytesToHex(item.partition, .lower))) return error.InvalidResponse;
    return item;
}

pub const Solutions = struct {
    db: fs.Firestore,

    pub fn api(self: *Solutions) community.Api {
        return .{ .context = self, .perform = perform };
    }

    fn perform(ctx: *anyopaque, a: Allocator, target: community.Target, action: community.Action) ![]const community.Revision {
        const self: *Solutions = @ptrCast(@alignCast(ctx));
        const partition = try target.partition();
        var tx = try self.db.begin(a);
        defer tx.abort();
        try scoped.authorize(tx, target.scope);
        if (action == .list) {
            const docs = try scoped.page(tx, collection, partition, action.list, community.page_size);
            const items = try a.alloc(community.Revision, docs.len);
            var last = action.list;
            for (items, docs) |*item, doc| {
                item.* = try decode(tx, target, doc);
                if (last) |id| if (std.mem.order(u8, &id, &item.id) != .lt) return error.InvalidResponse;
                last = item.id;
            }
            return items;
        }
        const item = action.put;
        try item.check(target);
        if (!equal(u8, &item.author, &target.scope.member)) return error.Forbidden;
        const key = try scoped.key(a, partition, item.id);
        if (try tx.get(scoped.Fields, collection, key)) |doc| {
            const stored = try decode(tx, target, doc);
            try stored.retry(a, item);
            return &.{};
        }
        const fields = scoped.Fields{ .partition = fs.text(&std.fmt.bytesToHex(partition, .lower)), .record = fs.text(try std.json.Stringify.valueAlloc(a, item, .{})) };
        try tx.commit(.{.{ .update = .{ .name = try self.db.name(a, collection, key), .fields = fields }, .currentDocument = .{ .exists = false } }});
        return &.{};
    }
};
