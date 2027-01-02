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

    fn perform(ctx: *anyopaque, a: Allocator, target: community.Target, action: community.Action) ![]const community.Entry {
        const self: *Solutions = @ptrCast(@alignCast(ctx));
        const partition = try target.partition();
        var tx = try self.db.begin(a);
        defer tx.abort();
        try scoped.authorize(tx, target.scope);
        if (action == .review) {
            try review(&tx, target, action.review);
            return &.{};
        }
        if (action == .list) {
            const docs = try scoped.page(tx, collection, partition, action.list, community.page_size);
            const items = try a.alloc(community.Entry, docs.len);
            const eligible = docs.len != 0 and try appointed(tx, target) != null;
            var last = action.list;
            for (items, docs) |*entry, doc| {
                const item = try decode(tx, target, doc);
                const saved = if (target.scope.visibility == .private) null else try readReview(tx, item);
                entry.* = .{ .item = item, .review = saved, .can_review = eligible and saved == null and !equal(u8, &item.author, &target.scope.member) };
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

const roles = @import("corrections.zig");
const evidence = "verification_records";
const Evidence = struct { record: fs.Text };

fn appointed(tx: fs.Transaction, target: community.Target) !?q.Id {
    if (target.scope.visibility == .private) return null;
    const subject = roles.subjectOf(tx, target.scope.document) catch |err| switch (err) {
        error.Forbidden => return null,
        else => return err,
    };
    _ = roles.requireAppointment(tx, target.scope.member, subject, std.time.milliTimestamp()) catch |err| switch (err) {
        error.Forbidden => return null,
        else => return err,
    };
    return subject;
}

fn readReview(tx: fs.Transaction, item: community.Revision) !?community.Review {
    const key = try scoped.key(tx.arena, item.partition, item.id);
    const doc = try tx.get(Evidence, evidence, key) orelse return null;
    if (!equal(u8, doc.name, try tx.db.name(tx.arena, evidence, key))) return error.InvalidResponse;
    const result = try std.json.parseFromSliceLeaky(community.Review, tx.arena, doc.fields.record.stringValue, .{});
    try result.check(tx.arena, item);
    return result;
}

fn review(tx: *fs.Transaction, target: community.Target, input: community.Judgment) !void {
    const a = tx.arena;
    const subject = try appointed(tx.*, target) orelse return error.Forbidden;
    const key = try scoped.key(a, try target.partition(), input.solution);
    const doc = try tx.get(scoped.Fields, collection, key) orelse return error.NotFound;
    const item = try decode(tx.*, target, doc);
    if (equal(u8, &target.scope.member, &item.author)) return error.Forbidden;
    const result = community.Review{ .reviewer = target.scope.member, .solution = input.solution, .digest = input.expected, .decision = input.decision, .reviewed_ms = std.time.milliTimestamp(), .subject = subject, .version = 1 };
    try result.check(a, item);
    if (try readReview(tx.*, item)) |saved| {
        if (!equal(u8, &saved.reviewer, &result.reviewer) or !equal(u8, &saved.subject, &subject) or saved.decision.outcome != input.decision.outcome or !equal(u8, saved.decision.reasoning, input.decision.reasoning) or !equal(u8, saved.decision.answer, input.decision.answer)) return error.Conflict;
        return;
    }
    const fields = Evidence{ .record = fs.text(try std.json.Stringify.valueAlloc(a, result, .{})) };
    try tx.commit(.{.{ .update = .{ .name = try tx.db.name(a, evidence, key), .fields = fields }, .currentDocument = .{ .exists = false } }});
}
