//! Immutable Firestore proposals and single-winner approvals. Only an
//! authenticated server principal may supply the actor hash.
const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const catalog = @import("catalog.zig");
const c = @import("../collaboration/corrections.zig");
const Allocator = std.mem.Allocator;
const base64 = std.base64.standard;
const hex = std.fmt.bytesToHex;
const equal = std.mem.eql;
const Fields = struct { partition: ?fs.Text = null, metadata: fs.Text, record: fs.Text };
const Decision = struct { proposal: fs.Text, reviewer: fs.Text, reviewed_ms: fs.Integer };
const Grant = struct { expires_ms: fs.Integer, revoked: fs.Flag };
const Subject = struct { subject: fs.Text };
const proposals = "corrections";
const approvals = "correction_approvals";

fn parseHex(comptime n: usize, value: []const u8) ![n]u8 {
    var bytes: [n]u8 = undefined;
    if (value.len != 2 * n) return error.InvalidResponse;
    _ = std.fmt.hexToBytes(&bytes, value) catch return error.InvalidResponse;
    if (!equal(u8, &hex(bytes, .lower), value)) return error.InvalidResponse;
    return bytes;
}

fn encode(a: Allocator, p: c.Proposal) !Fields {
    var meta = p;
    meta.replacement = "";
    const dst = try a.alloc(u8, base64.Encoder.calcSize(p.replacement.len));
    return .{ .partition = fs.text(try scopeKey(a, p.document, p.revision, p.subject)), .metadata = fs.text(try std.json.Stringify.valueAlloc(a, meta, .{})), .record = fs.text(base64.Encoder.encode(dst, p.replacement)) };
}
fn decode(a: Allocator, fields: Fields, id: q.Id) !c.Proposal {
    var p = try std.json.parseFromSliceLeaky(c.Proposal, a, fields.metadata.stringValue, .{});
    if (!equal(u8, &p.id, &id) or p.replacement.len != 0) return error.InvalidResponse;
    const record = fields.record.stringValue;
    const len = try base64.Decoder.calcSizeForSlice(record);
    if (len > 128 * 1024) return error.ResourceLimit;
    const data = try a.alloc(u8, len);
    try base64.Decoder.decode(data, record);
    p.replacement = data;
    return p;
}
fn decisionKey(a: Allocator, document: q.Id, revision: q.Id, node: q.Id) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}_{s}_{s}", .{ hex(document, .lower), hex(revision, .lower), hex(node, .lower) });
}
fn scopeKey(a: Allocator, document: q.Id, revision: q.Id, subject: q.Id) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}_{s}_{s}", .{ hex(document, .lower), hex(revision, .lower), hex(subject, .lower) });
}
pub fn requireAppointment(tx: fs.Transaction, actor: q.Hash, subject: q.Id, now: i64) !c.Appointment {
    const role_key = try std.fmt.allocPrint(tx.arena, "{s}_{s}", .{ hex(subject, .lower), hex(actor, .lower) });
    const grant = try tx.get(Grant, "reviewer_appointments", role_key) orelse return error.Forbidden;
    const expiry = try grant.fields.expires_ms.as(i64);
    if (grant.fields.revoked.booleanValue or expiry <= now) return error.Forbidden;
    return .{ .reviewer = actor, .subject = subject, .expires_ms = expiry, .revoked = false };
}
fn assigned(tx: fs.Transaction, actor: q.Hash, document: q.Id, revision: q.Id, now: i64) !q.Id {
    const member = try tx.get(catalog.Member, "memberships", &hex(actor, .lower)) orelse return error.Forbidden;
    const m = try member.fields.decode();
    if (m.state != .approved or (m.expires_at != null and m.expires_at.? <= @divFloor(now, 1000))) return error.Forbidden;
    const active = try catalog.active(tx, document, revision);
    try active.readable();
    if (!active.original_display or active.original == null) return error.Forbidden;
    return subjectOf(tx, document);
}
pub fn subjectOf(tx: fs.Transaction, document: q.Id) !q.Id {
    const subject = try tx.get(Subject, "document_subjects", &hex(document, .lower)) orelse return error.Forbidden;
    const id = try parseHex(16, subject.fields.subject.stringValue);
    if (!q.validId(id)) return error.InvalidResponse;
    return id;
}
fn authorize(tx: fs.Transaction, actor: q.Hash, document: q.Id, revision: q.Id, subject_id: q.Id, now: i64) !void {
    if (!equal(u8, &try assigned(tx, actor, document, revision, now), &subject_id)) return error.Forbidden;
}

pub const Corrections = struct {
    pub const Access = struct { subject: q.Id, reviewer: bool };
    pub fn access(self: Corrections, a: Allocator, actor: q.Hash, document: q.Id, revision: q.Id) !Access {
        var tx = try self.db.begin(a);
        defer tx.abort();
        const now = std.time.milliTimestamp();
        const subject = try assigned(tx, actor, document, revision, now);
        _ = requireAppointment(tx, actor, subject, now) catch |err| switch (err) {
            error.Forbidden => return .{ .subject = subject, .reviewer = false },
            else => return err,
        };
        return .{ .subject = subject, .reviewer = true };
    }
    pub const Page = struct { items: []const c.Proposal, next: ?q.Id };
    pub const page_size = 4;

    /// A page may be empty when all scanned proposals were resolved or
    /// submitted by the reviewer. Advance the cursor using the last scan.
    pub fn pending(self: Corrections, a: Allocator, actor: q.Hash, document: q.Id, revision: q.Id, subject: q.Id, after: ?q.Id) !Page {
        var tx = try self.db.begin(a);
        defer tx.abort();
        const now = std.time.milliTimestamp();
        try authorize(tx, actor, document, revision, subject, now);
        _ = try requireAppointment(tx, actor, subject, now);
        const partition = try scopeKey(a, document, revision, subject);
        const Cursor = struct { before: bool, values: [1]struct { referenceValue: []const u8 } };
        const cursor: ?Cursor = if (after) |id| .{ .before = false, .values = .{.{ .referenceValue = try tx.db.name(a, proposals, &hex(id, .lower)) }} } else null;
        const raw = try tx.runQuery(.{
            .from = .{.{ .collectionId = proposals }},
            .where = .{ .fieldFilter = .{ .field = .{ .fieldPath = "partition" }, .op = "EQUAL", .value = fs.text(partition) } },
            .orderBy = .{.{ .field = .{ .fieldPath = "__name__" }, .direction = "ASCENDING" }},
            .startAt = cursor,
            .limit = page_size,
        });
        const Row = struct { document: ?fs.Document(Fields) = null, readTime: ?[]const u8 = null };
        const rows = try std.json.parseFromSliceLeaky([]const Row, a, raw, .{ .ignore_unknown_fields = true });
        if (rows.len > page_size + 1) return error.InvalidResponse;
        const items = try a.alloc(c.Proposal, page_size);
        var count: usize = 0;
        var scanned: usize = 0;
        var last = after;
        for (rows) |row| {
            const doc = row.document orelse {
                if (row.readTime == null) return error.InvalidResponse;
                continue;
            };
            if (scanned == page_size or doc.name.len < 32 or doc.updateTime.len == 0) return error.InvalidResponse;
            const key = doc.name[doc.name.len - 32 ..];
            const id = try parseHex(16, key);
            if (!q.validId(id) or !equal(u8, doc.name, try tx.db.name(a, proposals, key))) return error.InvalidResponse;
            if (last) |prior| if (std.mem.order(u8, &prior, &id) != .lt) return error.InvalidResponse;
            scanned += 1;
            last = id;
            const p = try decode(a, doc.fields, id);
            if (!equal(u8, &document, &p.document) or !equal(u8, &revision, &p.revision) or !equal(u8, &subject, &p.subject)) return error.InvalidResponse;
            if (equal(u8, &p.author, &actor)) continue;
            if (try tx.get(Decision, approvals, try decisionKey(a, document, revision, p.node)) != null) continue;
            items[count] = p;
            count += 1;
        }
        return .{ .items = items[0..count], .next = if (scanned == page_size) last else null };
    }
    db: fs.Firestore,

    pub fn submit(self: Corrections, a: Allocator, actor: q.Hash, p: c.Proposal, query: *q.query.Query) !void {
        if (!equal(u8, &actor, &p.author) or p.submitted_ms > std.time.milliTimestamp()) return error.Forbidden;
        try p.validateBase(query, try a.alloc(u32, 4096));
        var submitted = p;
        var tx = try self.db.begin(a);
        defer tx.abort();
        try authorize(tx, actor, p.document, p.revision, p.subject, std.time.milliTimestamp());
        const key = hex(p.id, .lower);
        if (try tx.get(Fields, proposals, &key)) |doc| {
            submitted.submitted_ms = (try decode(a, doc.fields, p.id)).submitted_ms;
            const fields = try encode(a, submitted);
            if (!equal(u8, fields.metadata.stringValue, doc.fields.metadata.stringValue) or !equal(u8, fields.record.stringValue, doc.fields.record.stringValue)) return error.Conflict;
            return;
        }
        const fields = try encode(a, submitted);
        try tx.commit(.{.{ .update = .{ .name = try self.db.name(a, proposals, &key), .fields = fields }, .currentDocument = .{ .exists = false } }});
    }

    pub fn approve(self: Corrections, a: Allocator, actor: q.Hash, id: q.Id, query: *q.query.Query) !void {
        var tx = try self.db.begin(a);
        defer tx.abort();
        const stored = try tx.get(Fields, proposals, &hex(id, .lower)) orelse return error.NotFound;
        const p = try decode(a, stored.fields, id);
        const now = std.time.milliTimestamp();
        try authorize(tx, actor, p.document, p.revision, p.subject, now);
        const appointment = try requireAppointment(tx, actor, p.subject, now);
        const result = try c.Approval.approve(p, query, try a.alloc(u32, 4096), appointment, actor, now);
        const key = try decisionKey(a, p.document, p.revision, p.node);
        if (try tx.get(Decision, approvals, key)) |doc| {
            if (!equal(u8, doc.fields.proposal.stringValue, &hex(id, .lower)) or !equal(u8, doc.fields.reviewer.stringValue, &hex(actor, .lower))) return error.Conflict;
            return;
        }
        const fields = Decision{ .proposal = fs.text(&hex(id, .lower)), .reviewer = fs.text(&hex(actor, .lower)), .reviewed_ms = try fs.Integer.from(a, result.reviewed_ms) };
        try @import("reputation.zig").award(&tx, .{.{ .update = .{ .name = try self.db.name(a, approvals, key), .fields = fields }, .currentDocument = .{ .exists = false } }}, .accepted_correction, key, p.author, actor, p.subject, result.reviewed_ms);
    }

    /// The caller owns the request arena and discards it after packing.
    pub fn batch(self: Corrections, a: Allocator, document: q.Id, revision: q.Id) !?Batch {
        const current = try snapshot(self.db, a, null, document, revision) orelse return null;
        const decisions = try a.alloc(c.Approval, current.entries.len);
        const ends = try a.alloc(u32, 4096);
        for (current.entries, decisions) |entry, *approval| {
            const stored = try self.db.get(a, Fields, proposals, &hex(entry.proposal, .lower), null) orelse return error.InvalidResponse;
            const p = try decode(a, stored.fields, entry.proposal);
            _ = try p.check(ends);
            if (!equal(u8, &p.document, &document) or !equal(u8, &p.revision, &revision) or !equal(u8, &p.node, &entry.node) or equal(u8, &p.author, &entry.reviewer) or entry.reviewed_ms < p.submitted_ms) return error.InvalidResponse;
            approval.* = .{ .proposal = p, .reviewer = entry.reviewer, .reviewed_ms = entry.reviewed_ms };
        }
        return .{ .decisions = decisions, .digest = current.digest };
    }
    /// Rebuild workers use immutable decisions for the explicitly pinned base.
    pub fn approved(self: Corrections, a: Allocator, document: q.Id, revision: q.Id, node: q.Id) !?c.Approval {
        const key = try decisionKey(a, document, revision, node);
        const decision = try self.db.get(a, Decision, approvals, key, null) orelse return null;
        const id = try parseHex(16, decision.fields.proposal.stringValue);
        const stored = try self.db.get(a, Fields, proposals, &hex(id, .lower), null) orelse return error.InvalidResponse;
        const p = try decode(a, stored.fields, id);
        if (!equal(u8, &p.document, &document) or !equal(u8, &p.revision, &revision) or !equal(u8, &p.node, &node)) return error.InvalidResponse;
        return .{ .proposal = p, .reviewer = try parseHex(32, decision.fields.reviewer.stringValue), .reviewed_ms = try decision.fields.reviewed_ms.as(i64) };
    }
};

const max_decisions = 256;
const Entry = struct { node: q.Id, proposal: q.Id, reviewer: q.Hash, reviewed_ms: i64 };
const Snapshot = struct { entries: []const Entry, digest: q.Hash };

/// Fetch a complete immutable decision set in document-name order or fail.
/// Activation repeats this query in the publication transaction.
fn snapshot(db: fs.Firestore, a: Allocator, tx: ?fs.Transaction, document: q.Id, revision: q.Id) !?Snapshot {
    if (!q.validId(document) or !q.validId(revision)) return error.InvalidRequest;
    const lower = try db.name(a, approvals, try decisionKey(a, document, revision, .{0} ** 16));
    const upper = try db.name(a, approvals, try decisionKey(a, document, revision, .{255} ** 16));
    const query = .{
        .from = .{.{ .collectionId = approvals }},
        .orderBy = .{.{ .field = .{ .fieldPath = "__name__" }, .direction = "ASCENDING" }},
        .startAt = .{ .before = true, .values = .{.{ .referenceValue = lower }} },
        .endAt = .{ .before = false, .values = .{.{ .referenceValue = upper }} },
        .limit = max_decisions + 1,
    };
    const raw = if (tx) |transaction| try transaction.runQuery(query) else try db.runQuery(a, query);
    const Row = struct { document: ?fs.Document(Decision) = null, readTime: ?[]const u8 = null };
    const rows = try std.json.parseFromSliceLeaky([]const Row, a, raw, .{ .ignore_unknown_fields = true });
    if (rows.len > max_decisions + 2) return error.ResourceLimit;
    const entries = try a.alloc(Entry, @min(rows.len, max_decisions));
    var count: usize = 0;
    var hash = std.crypto.hash.Blake3.init(.{});
    hash.update("quill/correction-batch/v1");
    hash.update(&document);
    hash.update(&revision);
    const prefix = lower[0 .. lower.len - 32];
    for (rows) |row| {
        const doc = row.document orelse {
            if (row.readTime == null) return error.InvalidResponse;
            continue;
        };
        if (count == max_decisions) return error.ResourceLimit;
        if (!std.mem.startsWith(u8, doc.name, prefix) or doc.updateTime.len == 0) return error.InvalidResponse;
        const node = try parseHex(16, doc.name[prefix.len..]);
        const proposal = try parseHex(16, doc.fields.proposal.stringValue);
        const reviewer = try parseHex(32, doc.fields.reviewer.stringValue);
        const when = try doc.fields.reviewed_ms.as(i64);
        if (!q.validId(node) or !q.validId(proposal) or when <= 0 or std.mem.allEqual(u8, &reviewer, 0)) return error.InvalidResponse;
        if (count > 0 and std.mem.order(u8, &entries[count - 1].node, &node) != .lt) return error.InvalidResponse;
        entries[count] = .{ .node = node, .proposal = proposal, .reviewer = reviewer, .reviewed_ms = when };
        count += 1;
        hash.update(&node);
        hash.update(&proposal);
        hash.update(&reviewer);
        var timestamp: [8]u8 = undefined;
        std.mem.writeInt(i64, &timestamp, when, .little);
        hash.update(&timestamp);
    }
    if (count == 0) return null;
    var digest: q.Hash = undefined;
    hash.final(&digest);
    return .{ .entries = entries[0..count], .digest = digest };
}

pub fn checkPublication(tx: fs.Transaction, document: q.Id, revision: q.Id, staged: ?fs.Text) !void {
    const current = try snapshot(tx.db, tx.arena, tx, document, revision);
    if (current) |batch| {
        const expected = staged orelse return error.ReconciliationRequired;
        if (!equal(u8, expected.stringValue, &hex(batch.digest, .lower))) return error.ReconciliationRequired;
    } else if (staged != null) return error.ReconciliationRequired;
}

pub const Batch = struct { decisions: []const c.Approval, digest: q.Hash };
