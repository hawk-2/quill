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
    reciprocal_seconds: u32 = 86400,

    pub fn api(self: *Solutions) community.Api {
        return .{ .context = self, .perform = perform, .queue = queue };
    }

    fn perform(ctx: *anyopaque, a: Allocator, target: community.Target, action: community.Action) ![]const community.Entry {
        const self: *Solutions = @ptrCast(@alignCast(ctx));
        const partition = try target.partition();
        var tx = try self.db.begin(a);
        defer tx.abort();
        const moderator = try scoped.authorize(tx, target.scope);
        if (action == .vote) {
            if (target.scope.visibility == .private) return error.Forbidden;
            const key = try scoped.key(a, partition, action.vote.solution);
            if (try hidden(tx, key)) return error.NotFound;
            const doc = try tx.get(scoped.Fields, collection, key) orelse return error.NotFound;
            const item = try decode(tx, target, doc);
            if (!equal(u8, &action.vote.expected, &try item.digest(a))) return error.SourceChanged;
            if (try readReview(tx, item)) |assessment| if (assessment.decision.outcome != .verified) return error.Conflict;
            const subject = try roles.subjectOf(tx, target.scope.document);
            try @import("votes.zig").cast(&tx, key, item, target.scope.member, subject, self.reciprocal_seconds);
            return &.{};
        }
        if (action == .moderate) {
            if (!moderator) return error.Forbidden;
            try moderate(&tx, target, action.moderate);
            return &.{};
        }
        if (action == .report) {
            try report(&tx, target, action.report);
            return &.{};
        }
        if (action == .recommended) return recommended(tx, target, partition);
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
                if (last) |id| if (std.mem.order(u8, &id, &item.id) != .lt) return error.InvalidResponse;
                if (target.scope.visibility != .private and try hidden(tx, try scoped.key(a, partition, item.id))) {
                    entry.* = .{ .item = item, .withdrawn = true };
                    last = item.id;
                    continue;
                }
                const saved = if (target.scope.visibility == .private) null else try readReview(tx, item);
                entry.* = .{ .item = item, .can_moderate = moderator and target.scope.visibility != .private, .review = saved, .can_review = eligible and saved == null and !equal(u8, &item.author, &target.scope.member) };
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
        const insert = .{ .update = .{ .name = try self.db.name(a, collection, key), .fields = fields }, .currentDocument = .{ .exists = false } };
        if (target.scope.visibility == .private) try tx.commit(.{insert}) else try tx.commit(.{ insert, try promote(tx, item, false) });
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
    if (try hidden(tx.*, key)) return error.NotFound;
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
    const decision = .{ .update = .{ .name = try tx.db.name(a, evidence, key), .fields = fields }, .currentDocument = .{ .exists = false } };
    const remove = .{ .delete = try rankName(tx.*, item, false), .currentDocument = .{ .exists = true } };
    if (input.decision.outcome == .verified) try @import("reputation.zig").award(tx, .{ decision, remove, try promote(tx.*, item, true) }, .verified_solution, key, item.author, result.reviewer, subject, result.reviewed_ms) else try tx.commit(.{ decision, remove });
}

// The document name orders the entire partition before Firestore applies
// its limit. A future automatic check tier fits between verified and unreviewed.
const ranks = "solution_recommendations";
fn rankName(tx: fs.Transaction, item: community.Revision, verified: bool) ![]const u8 {
    const key = try std.fmt.allocPrint(tx.arena, "{s}_{d}_{s}", .{ std.fmt.bytesToHex(item.partition, .lower), @as(u8, if (verified) 0 else 2), std.fmt.bytesToHex(item.id, .lower) });
    return tx.db.name(tx.arena, ranks, key);
}
const Insert = struct { update: struct { name: []const u8, fields: scoped.Fields }, currentDocument: struct { exists: bool } };
fn promote(tx: fs.Transaction, item: community.Revision, verified: bool) !Insert {
    const a = tx.arena;
    return .{ .update = .{ .name = try rankName(tx, item, verified), .fields = .{
        .record = fs.text(try a.dupe(u8, &std.fmt.bytesToHex(item.id, .lower))),
        .partition = fs.text(try a.dupe(u8, &std.fmt.bytesToHex(item.partition, .lower))),
    } }, .currentDocument = .{ .exists = false } };
}

fn recommended(tx: fs.Transaction, target: community.Target, partition: q.Hash) ![]const community.Entry {
    if (target.scope.visibility == .private) return error.BadRequest;
    const a = tx.arena;
    const docs = try scoped.page(tx, ranks, partition, null, community.page_size);
    const result = try a.alloc(community.Entry, docs.len);
    var previous: []const u8 = "";
    for (docs, result) |row, *entry| {
        const raw = row.fields.record.stringValue;
        if (raw.len != 32 or !equal(u8, row.fields.partition.stringValue, &std.fmt.bytesToHex(partition, .lower)) or std.mem.order(u8, previous, row.name) != .lt) return error.InvalidResponse;
        previous = row.name;
        var id: q.Id = undefined;
        _ = std.fmt.hexToBytes(&id, raw) catch return error.InvalidResponse;
        if (!q.validId(id)) return error.InvalidResponse;
        const key = try scoped.key(a, partition, id);
        const doc = try tx.get(scoped.Fields, collection, key) orelse return error.InvalidResponse;
        const item = try decode(tx, target, doc);
        if (try hidden(tx, key)) return error.InvalidResponse;
        const assessment = try readReview(tx, item);
        if (assessment) |saved| if (saved.decision.outcome != .verified) return error.InvalidResponse;
        if (!equal(u8, row.name, try rankName(tx, item, assessment != null))) return error.InvalidResponse;
        entry.* = .{ .item = item, .review = assessment };
    }
    return result;
}

const reports = "reports";
const ReportRecord = struct {
    partition: q.Hash,
    reporter: q.Hash,
    submitted_ms: i64,
    issue: community.Report,
};

// One immutable report per member and solution, with an opaque, scoped
// identifier. A report is not a decision and cannot change recommendations.
fn report(tx: *fs.Transaction, target: community.Target, issue: community.Report) !void {
    if (target.scope.visibility == .private) return error.Forbidden;
    try issue.check();
    const a = tx.arena;
    const partition = try target.partition();
    const key = try scoped.key(a, partition, issue.solution);
    if (try hidden(tx.*, key)) return error.NotFound;
    const doc = try tx.get(scoped.Fields, collection, key) orelse return error.NotFound;
    const item = try decode(tx.*, target, doc);
    const actor = target.scope.member;
    if (equal(u8, &item.author, &actor)) return error.Forbidden;
    if (!equal(u8, &issue.expected, &try item.digest(a))) return error.SourceChanged;
    const id = std.fmt.bytesToHex(q.hash(&(partition ++ issue.solution ++ actor)), .lower);
    if (try tx.get(scoped.Fields, reports, &id)) |existing| {
        const saved = try std.json.parseFromSliceLeaky(ReportRecord, a, existing.fields.record.stringValue, .{});
        if (!equal(u8, &saved.partition, &partition) or !equal(u8, &saved.reporter, &actor) or !equal(u8, &saved.issue.solution, &issue.solution) or !equal(u8, &saved.issue.expected, &issue.expected)) return error.InvalidResponse;
        if (saved.issue.category != issue.category or !equal(u8, saved.issue.reason, issue.reason)) return error.Conflict;
        return;
    }
    const record = ReportRecord{ .partition = partition, .reporter = actor, .submitted_ms = std.time.milliTimestamp(), .issue = issue };
    const fields = scoped.Fields{ .partition = fs.text(&std.fmt.bytesToHex(partition, .lower)), .record = fs.text(try std.json.Stringify.valueAlloc(a, record, .{})) };
    try tx.commit(.{.{ .update = .{ .name = try tx.db.name(a, reports, &id), .fields = fields }, .currentDocument = .{ .exists = false } }});
}

fn queue(ctx: *anyopaque, a: Allocator, target: community.Target, after: ?q.Hash) !community.Queue {
    const self: *Solutions = @ptrCast(@alignCast(ctx));
    if (target.scope.visibility == .private) return error.Forbidden;
    const partition = try target.partition();
    var tx = try self.db.begin(a);
    defer tx.abort();
    if (!try scoped.authorize(tx, target.scope)) return error.Forbidden;
    const rows = try scoped.pageFrom(tx, reports, partition, if (after) |key| &std.fmt.bytesToHex(key, .lower) else null, community.page_size);
    const cases = try a.alloc(community.Case, rows.len);
    var last = after;
    var count: usize = 0;
    for (rows) |row| {
        const record = try std.json.parseFromSliceLeaky(ReportRecord, a, row.fields.record.stringValue, .{});
        try record.issue.check();
        const id = record.issue.solution;
        const key = q.hash(&(partition ++ id ++ record.reporter));
        const name = try tx.db.name(a, reports, &std.fmt.bytesToHex(key, .lower));
        if (!equal(u8, row.name, name) or !equal(u8, &partition, &record.partition) or !equal(u8, row.fields.partition.stringValue, &std.fmt.bytesToHex(partition, .lower)) or std.mem.allEqual(u8, &record.reporter, 0)) return error.InvalidResponse;
        if (last) |prev| if (std.mem.order(u8, &prev, &key) != .lt) return error.InvalidResponse;
        last = key;
        if (try tx.get(Evidence, moderation, &std.fmt.bytesToHex(key, .lower)) != null or try hidden(tx, try scoped.key(a, partition, id))) continue;
        if (equal(u8, &record.reporter, &target.scope.member)) continue;
        const source = try tx.get(scoped.Fields, collection, try scoped.key(a, partition, id)) orelse return error.InvalidResponse;
        const item = try decode(tx, target, source);
        if (!equal(u8, &record.issue.expected, &try item.digest(a)) or record.submitted_ms < item.created_ms or equal(u8, &item.author, &record.reporter)) return error.InvalidResponse;
        if (equal(u8, &item.author, &target.scope.member)) continue;
        if (try readReview(tx, item)) |assessment| if (equal(u8, &assessment.reviewer, &target.scope.member)) continue;
        cases[count] = .{ .key = key, .item = item, .issue = record.issue, .submitted_ms = record.submitted_ms };
        count += 1;
    }
    return .{ .items = cases[0..count], .next = if (rows.len == community.page_size) last else null };
}
const moderation = "moderation_events";
const withdrawals = "solution_withdrawals";
const Withdrawal = struct { event: fs.Text };
const Audit = struct {
    input: community.Moderation,
    actor: q.Hash,
    partition: q.Hash,
    created_ms: i64,
};

fn hidden(tx: fs.Transaction, key: []const u8) !bool {
    return try tx.get(Withdrawal, withdrawals, key) != null;
}

fn moderate(tx: *fs.Transaction, target: community.Target, input: community.Moderation) !void {
    if (target.scope.visibility == .private) return error.Forbidden;
    try input.check();
    const a = tx.arena;
    const partition = try target.partition();
    const actor = target.scope.member;
    const report_key = std.fmt.bytesToHex(input.report, .lower);
    const report_doc = try tx.get(scoped.Fields, reports, &report_key) orelse return error.NotFound;
    const record = try std.json.parseFromSliceLeaky(ReportRecord, a, report_doc.fields.record.stringValue, .{});
    try record.issue.check();
    const id = record.issue.solution;
    if (!equal(u8, &partition, &record.partition) or !equal(u8, &input.solution, &id) or !equal(u8, &input.report, &q.hash(&(partition ++ id ++ record.reporter))) or !equal(u8, report_doc.fields.partition.stringValue, &std.fmt.bytesToHex(partition, .lower))) return error.NotFound;
    const key = try scoped.key(a, partition, id);
    const doc = try tx.get(scoped.Fields, collection, key) orelse return error.NotFound;
    const item = try decode(tx.*, target, doc);
    if (equal(u8, &actor, &item.author) or equal(u8, &actor, &record.reporter) or equal(u8, &item.author, &record.reporter)) return error.Forbidden;
    if (!equal(u8, &input.expected, &record.issue.expected) or !equal(u8, &input.expected, &try item.digest(a))) return error.SourceChanged;
    const now = std.time.milliTimestamp();
    if (record.submitted_ms < item.created_ms or record.submitted_ms > now) return error.InvalidResponse;
    if (try tx.get(Evidence, moderation, &report_key)) |saved| {
        const old = try std.json.parseFromSliceLeaky(Audit, a, saved.fields.record.stringValue, .{});
        if (!equal(u8, &old.actor, &actor) or old.input.outcome != input.outcome or !equal(u8, old.input.reason, input.reason) or !equal(u8, &old.input.expected, &input.expected) or !equal(u8, &old.input.report, &input.report) or !equal(u8, &old.partition, &partition)) return error.Conflict;
        return;
    }
    if (try hidden(tx.*, key)) return error.Conflict;
    const prior = try readReview(tx.*, item);
    if (prior) |r| if (equal(u8, &r.reviewer, &actor)) return error.Forbidden;
    const audit = Audit{ .input = input, .actor = actor, .partition = partition, .created_ms = now };
    const entry = .{ .update = .{ .name = try tx.db.name(a, moderation, &report_key), .fields = Evidence{ .record = fs.text(try std.json.Stringify.valueAlloc(a, audit, .{})) } }, .currentDocument = .{ .exists = false } };
    if (input.outcome == .dismiss) return tx.commit(.{entry});
    const withdraw = .{ .update = .{ .name = try tx.db.name(a, withdrawals, key), .fields = Withdrawal{ .event = fs.text(&report_key) } }, .currentDocument = .{ .exists = false } };
    const subject = try roles.subjectOf(tx.*, target.scope.document);
    const ledger = @import("reputation.zig");
    const verified = if (prior) |r| r.decision.outcome == .verified else false;
    const remove = .{ .delete = try rankName(tx.*, item, verified), .currentDocument = .{ .exists = true } };
    const base = .{ entry, withdraw };
    const votes = try @import("votes.zig").reverse(tx.*, key, item, actor, now);
    if (verified) {
        const reversal = try ledger.reverseSolution(tx.*, key, item.author, actor, prior.?.subject, now);
        if (votes) |undo| return ledger.award(tx, base ++ .{remove} ++ reversal ++ undo, .confirmed_report, &report_key, record.reporter, actor, subject, now);
        return ledger.award(tx, base ++ .{remove} ++ reversal, .confirmed_report, &report_key, record.reporter, actor, subject, now);
    }
    if (votes) |undo| {
        if (prior == null) return ledger.award(tx, base ++ .{remove} ++ undo, .confirmed_report, &report_key, record.reporter, actor, subject, now);
        return ledger.award(tx, base ++ undo, .confirmed_report, &report_key, record.reporter, actor, subject, now);
    }
    if (prior == null) return ledger.award(tx, base ++ .{remove}, .confirmed_report, &report_key, record.reporter, actor, subject, now);
    try ledger.award(tx, base, .confirmed_report, &report_key, record.reporter, actor, subject, now);
}
