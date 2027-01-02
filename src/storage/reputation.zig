//! Decisions create an audit event and two rebuildable count projections in
//! the same Firestore transaction. Weight changes never rewrite history.
const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const Allocator = std.mem.Allocator;
const hex = std.fmt.bytesToHex;

pub const Kind = enum { accepted_correction, verified_solution };
pub const Weights = struct { accepted_correction: u16, verified_solution: u16 };
const Fields = struct {
    beneficiary: fs.Text,
    actor: fs.Text,
    subject: fs.Text,
    action: fs.Text,
    source: fs.Text,
    created_ms: fs.Integer,
};
const Create = struct { update: struct { name: []const u8, fields: Fields }, currentDocument: struct { exists: bool = false } = .{} };
const Increment = struct { transform: struct { document: []const u8, fieldTransforms: [1]struct { fieldPath: []const u8, increment: fs.Integer } } };
const collection = "reputation_counts";
fn countsKey(a: Allocator, member: q.Hash, subject: ?q.Id) ![]const u8 {
    return if (subject) |id| std.fmt.allocPrint(a, "{s}_{s}", .{ hex(member, .lower), hex(id, .lower) }) else a.dupe(u8, &hex(member, .lower));
}
fn increment(tx: fs.Transaction, member: q.Hash, subject: ?q.Id, kind: Kind) !Increment {
    return .{ .transform = .{ .document = try tx.db.name(tx.arena, collection, try countsKey(tx.arena, member, subject)), .fieldTransforms = .{.{ .fieldPath = @tagName(kind), .increment = .{ .integerValue = "1" } }} } };
}

pub fn award(tx: *fs.Transaction, writes: anytype, kind: Kind, source: []const u8, member: q.Hash, actor: q.Hash, subject: q.Id, now: i64) !void {
    if (std.mem.eql(u8, &member, &actor) or std.mem.allEqual(u8, &actor, 0) or std.mem.allEqual(u8, &member, 0) or !q.validId(subject) or now <= 0) return error.Forbidden;
    const a = tx.arena;
    const key = try std.fmt.allocPrint(a, "{s}_{s}", .{ @tagName(kind), source });
    const fields = Fields{ .beneficiary = fs.text(&hex(member, .lower)), .actor = fs.text(&hex(actor, .lower)), .subject = fs.text(&hex(subject, .lower)), .action = fs.text(@tagName(kind)), .source = fs.text(source), .created_ms = try fs.Integer.from(a, now) };
    const event = Create{ .update = .{ .name = try tx.db.name(a, "reputation_events", key), .fields = fields } };
    try tx.commit(writes ++ .{ event, try increment(tx.*, member, null, kind), try increment(tx.*, member, subject, kind) });
}

const Counts = struct {
    accepted_correction: fs.Integer = .{ .integerValue = "0" },
    verified_solution: fs.Integer = .{ .integerValue = "0" },
};
pub const Summary = struct { accepted_corrections: u32, verified_solutions: u32, points: ?u64 };
pub const Ledger = struct {
    db: fs.Firestore,
    weights: ?Weights = null,

    pub fn summary(self: Ledger, a: Allocator, member: q.Hash, subject: ?q.Id) !Summary {
        if (subject) |id| if (!q.validId(id)) return error.BadRequest;
        const row = try self.db.get(a, Counts, collection, try countsKey(a, member, subject), null);
        const count = if (row) |doc| doc.fields else Counts{};
        const edits = try count.accepted_correction.as(u32);
        const solutions = try count.verified_solution.as(u32);
        return .{ .accepted_corrections = edits, .verified_solutions = solutions, .points = if (self.weights) |w| @as(u64, edits) * w.accepted_correction + @as(u64, solutions) * w.verified_solution else null };
    }
};
