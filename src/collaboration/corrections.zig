//! One immutable, same-node replacement. Structural edits that split or
//! merge identities require separate revision mappings. Records borrow
//! canonical bytes from the caller until the revision has been packed.
const std = @import("std");
const q = @import("quilldoc");
const Record = q.schema.Record;
const equal = std.mem.eql;

pub const Proposal = struct {
    id: q.Id,
    document: q.Id,
    revision: q.Id,
    node: q.Id,
    subject: q.Id,
    author: q.Hash,
    submitted_ms: i64,
    reason: []const u8,
    before: q.Hash,
    replacement: []const u8,

    pub fn check(self: Proposal, ends: []u32) !Record {
        for ([_]q.Id{ self.id, self.document, self.revision, self.node, self.subject }) |id| if (!q.validId(id)) return error.InvalidCorrection;
        if (self.submitted_ms <= 0 or std.mem.allEqual(u8, &self.author, 0) or std.mem.allEqual(u8, &self.before, 0)) return error.InvalidCorrection;
        if (self.reason.len > 2048 or std.mem.trim(u8, self.reason, " \r\n\t").len == 0 or !std.unicode.utf8ValidateSlice(self.reason)) return error.InvalidCorrection;
        if (self.replacement.len > 128 * 1024) return error.ResourceLimit;
        const record = try Record.parse(self.replacement, ends);
        if (!equal(u8, &record.id, &self.node) or equal(u8, &record.contentHash(), &self.before)) return error.InvalidCorrection;
        return record;
    }

    pub fn validateBase(self: Proposal, query: *q.query.Query, ends: []u32) !void {
        _ = try self.checkedBase(query, ends);
    }

    pub fn checkedBase(self: Proposal, query: *q.query.Query, ends: []u32) !Record {
        const header = query.reader.header;
        if (!equal(u8, &header.document, &self.document) or !equal(u8, &header.revision, &self.revision)) return error.SourceChanged;
        const base = try query.node(self.node);
        if (!equal(u8, &base.contentHash(), &self.before)) return error.SourceChanged;
        const patch = try self.check(ends);
        if (base.kind != patch.kind or base.children.n != patch.children.n or !equal(u8, base.children.body, patch.children.body)) return error.StructuralEdit;
        return base;
    }
};

pub const Appointment = struct {
    reviewer: q.Hash,
    subject: q.Id,
    expires_ms: i64,
    revoked: bool,
};

pub const Approval = struct {
    proposal: Proposal,
    reviewer: q.Hash,
    reviewed_ms: i64,

    /// Appointment and current membership must be read within the same
    /// transaction that commits this decision.
    pub fn approve(proposal: Proposal, query: *q.query.Query, ends: []u32, appointment: Appointment, actor: q.Hash, now_ms: i64) !Approval {
        if (appointment.revoked or appointment.expires_ms <= now_ms or !equal(u8, &actor, &appointment.reviewer) or std.mem.allEqual(u8, &actor, 0) or !equal(u8, &appointment.subject, &proposal.subject) or equal(u8, &actor, &proposal.author)) return error.Forbidden;
        if (now_ms < proposal.submitted_ms) return error.InvalidTime;
        try proposal.validateBase(query, ends);
        return .{ .proposal = proposal, .reviewer = actor, .reviewed_ms = now_ms };
    }

    /// Never replace a divergent new extraction automatically. Replaying
    /// the same approved content is safe even after a model retry.
    pub fn apply(self: Approval, document: q.Id, candidate: Record, ends: []u32) !Record {
        const p = self.proposal;
        if (!equal(u8, &document, &p.document) or !equal(u8, &candidate.id, &p.node)) return error.SourceChanged;
        if (self.reviewed_ms < p.submitted_ms or std.mem.allEqual(u8, &self.reviewer, 0) or equal(u8, &self.reviewer, &p.author)) return error.InvalidCorrection;
        const approved = try p.check(ends);
        const hash = candidate.contentHash();
        if (equal(u8, &hash, &approved.contentHash())) return candidate;
        if (!equal(u8, &hash, &p.before)) return error.ReconciliationRequired;
        if (candidate.kind != approved.kind or candidate.children.n != approved.children.n or !equal(u8, candidate.children.body, approved.children.body)) return error.StructuralEdit;
        return approved;
    }
};

pub const Preview = struct { current: []const u8, proposed: []const u8 };

/// Return slices around the entire encoded text item, including its length.
const Parts = struct { prefix: []const u8, suffix: []const u8 };
fn parts(record: Record) !?Parts {
    switch (record.kind) {
        .paragraph, .heading, .problem, .subproblem, .shared_instructions => {},
        else => return null,
    }
    if (record.text.len > 8192) return null;
    var it = (try q.cbor.parse(record.payload)).children();
    var result: ?Parts = null;
    while (it.rest.len != 0) {
        const key = try it.next();
        if (key.n == 7) return null;
        const start = record.payload.len - it.rest.len;
        _ = try it.next();
        if (key.n == 2) result = .{ .prefix = record.payload[0..start], .suffix = it.rest };
    }
    return result;
}

pub fn editable(record: Record) !bool {
    return try parts(record) != null;
}

fn validEdit(base: Record, text: []const u8) bool {
    return text.len <= 8192 and std.mem.trim(u8, text, " \r\n\t").len != 0 and !equal(u8, base.text, text);
}

pub fn preview(base: Record, patch: Record) !?Preview {
    if (base.kind != patch.kind or !equal(u8, &base.id, &patch.id) or !validEdit(base, patch.text)) return null;
    const left = try parts(base) orelse return null;
    const right = try parts(patch) orelse return null;
    if (!equal(u8, left.prefix, right.prefix) or !equal(u8, left.suffix, right.suffix)) return null;
    return .{ .current = base.text, .proposed = patch.text };
}

/// Caller owns the record. Keep every other canonical field byte-for-byte.
pub fn replaceText(a: std.mem.Allocator, base: Record, text: []const u8) ![]const u8 {
    if (!validEdit(base, text)) return error.BadRequest;
    const split = try parts(base) orelse return error.BadRequest;
    var encoded: [8195]u8 = undefined;
    var encoder = q.cbor.Encoder{ .dst = &encoded };
    try encoder.string(.text, text);
    const size = split.prefix.len + encoder.used + split.suffix.len;
    if (size + 24 > 128 * 1024) return error.BadRequest;
    const payload = try std.mem.concat(a, u8, &.{ split.prefix, encoded[0..encoder.used], split.suffix });
    defer a.free(payload);
    const result = try a.alloc(u8, size + 24);
    errdefer a.free(result);
    return q.schema.writeRecord(result, base.id, base.kind, payload, &.{}) catch return error.BadRequest;
}
