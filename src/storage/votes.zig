//! One positive vote per member and immutable scoped solution. A shared
//! pair document serializes simultaneous votes in opposite directions.
const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const community = @import("../solutions/community.zig");
const ledger = @import("reputation.zig");
const hex = std.fmt.bytesToHex;
const equal = std.mem.eql;
const Vote = struct { voter: fs.Text, solution: fs.Text, digest: fs.Text, created_ms: fs.Integer };
const Pair = struct { voter: fs.Text, created_ms: fs.Integer };
const Tally = struct { subject: fs.Text, count: fs.Integer };

pub fn cast(tx: *fs.Transaction, key: []const u8, item: community.Revision, voter: q.Hash, subject: q.Id, window: u32) !void {
    const author = item.author;
    if (equal(u8, &author, &voter) or window == 0) return error.Forbidden;
    const a = tx.arena;
    const id = hex(q.hash(&(item.partition ++ item.id ++ voter)), .lower);
    const actor = hex(voter, .lower);
    const digest = hex(try item.digest(a), .lower);
    if (try tx.get(Vote, "votes", &id)) |existing| {
        const saved = existing.fields;
        if (!equal(u8, saved.voter.stringValue, &actor) or !equal(u8, saved.solution.stringValue, key) or !equal(u8, saved.digest.stringValue, &digest)) return error.InvalidResponse;
        return;
    }
    const pair = hex(if (std.mem.order(u8, &voter, &author) == .lt) q.hash(&(voter ++ author)) else q.hash(&(author ++ voter)), .lower);
    const previous = try tx.get(Pair, "vote_pairs", &pair);
    const now = std.time.milliTimestamp();
    if (previous) |row| {
        const last = try row.fields.created_ms.as(i64);
        const prior = row.fields.voter.stringValue;
        if (last <= 0 or (!equal(u8, prior, &actor) and !equal(u8, prior, &hex(author, .lower)))) return error.InvalidResponse;
        if (last > now or (!equal(u8, prior, &actor) and now - last < @as(i64, window) * 1000)) return error.Conflict;
    }
    const current = try tx.get(Tally, "solution_votes", key);
    const count = if (current) |row| blk: {
        if (!equal(u8, row.fields.subject.stringValue, &hex(subject, .lower))) return error.ReconciliationRequired;
        break :blk try row.fields.count.as(u32);
    } else 0;
    const created = try fs.Integer.from(a, now);
    const vote = Vote{ .voter = fs.text(&actor), .solution = fs.text(key), .digest = fs.text(&digest), .created_ms = created };
    const tally = Tally{ .count = try fs.Integer.from(a, try std.math.add(u32, count, 1)), .subject = fs.text(&hex(subject, .lower)) };
    try ledger.award(tx, .{
        .{ .update = .{ .name = try tx.db.name(a, "votes", &id), .fields = vote }, .currentDocument = .{ .exists = false } },
        .{ .update = .{ .name = try tx.db.name(a, "vote_pairs", &pair), .fields = Pair{ .voter = fs.text(&actor), .created_ms = created } } },
        .{ .update = .{ .name = try tx.db.name(a, "solution_votes", key), .fields = tally } },
    }, .useful_vote, &id, author, voter, subject, now);
}

pub fn reverse(tx: fs.Transaction, key: []const u8, item: community.Revision, actor: q.Hash, now: i64) !?ledger.Reversal {
    const row = try tx.get(Tally, "solution_votes", key) orelse return null;
    var subject: q.Id = undefined;
    const raw = row.fields.subject.stringValue;
    if (raw.len != 32) return error.InvalidResponse;
    _ = std.fmt.hexToBytes(&subject, raw) catch return error.InvalidResponse;
    const count = try row.fields.count.as(u32);
    if (!q.validId(subject) or count == 0) return error.InvalidResponse;
    return try ledger.reverseVotes(tx, key, item.author, actor, subject, count, now);
}
