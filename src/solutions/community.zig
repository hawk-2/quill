//! Immutable community submissions. Authentication supplies the author.
//! A verifier can attach evidence later without changing these bytes.
const std = @import("std");
const q = @import("quilldoc");
const request = @import("request.zig");
const notes = @import("../collaboration/annotations.zig");
const equal = std.mem.eql;

pub const Step = struct { explanation: []const u8, justification: []const u8 };
pub const Body = struct {
    steps: []const Step,
    answer: []const u8,
    assumptions: []const u8,
    hints: []const []const u8 = &.{},

    pub fn check(self: Body) !void {
        if (self.steps.len == 0 or self.steps.len > 64 or self.hints.len > 16) return error.InvalidSolution;
        var left: usize = 48 * 1024;
        try checkText(self.answer, 16384, &left);
        if (self.assumptions.len != 0) try checkText(self.assumptions, 4096, &left);
        for (self.steps) |step| {
            try checkText(step.explanation, 16384, &left);
            try checkText(step.justification, 16384, &left);
        }
        for (self.hints) |hint| try checkText(hint, 4096, &left);
    }
};
fn checkText(text: []const u8, limit: usize, left: *usize) !void {
    if (text.len > @min(limit, left.*) or std.mem.trim(u8, text, " \t\r\n").len == 0 or !std.unicode.utf8ValidateSlice(text)) return error.InvalidSolution;
    left.* -= text.len;
}

pub const Target = struct {
    scope: notes.Scope,
    problem: request.Reference,
    dependencies: []const request.Reference,

    fn audience(scope: notes.Scope) !request.Scope {
        _ = try scope.partition();
        return switch (scope.visibility) {
            .private => .{ .private = scope.member },
            .hunter => .hunter,
            .class => .{ .class = scope.class_id.? },
        };
    }

    pub fn resolve(query: *q.query.Query, scope: notes.Scope, id: q.Id, refs: []request.Reference) !Target {
        const req = try request.resolve(query, id, try audience(scope), policy(), refs);
        if (!equal(u8, &scope.document, &req.document) or !equal(u8, &scope.revision, &req.revision)) return error.SourceChanged;
        return .{ .scope = scope, .problem = req.problem, .dependencies = req.dependencies };
    }

    fn policy() q.Hash {
        return q.hash("quill/community-solutions/v1");
    }

    pub fn partition(self: Target) !q.Hash {
        const req = request.Request{ .document = self.scope.document, .revision = self.scope.revision, .problem = self.problem, .dependencies = self.dependencies, .policy = policy(), .scope = try audience(self.scope) };
        return (try req.input()).key();
    }
};

pub const Revision = struct {
    id: q.Id,
    document: q.Id,
    revision: q.Id,
    problem: request.Reference,
    dependencies: []const request.Reference,
    author: q.Hash,
    partition: q.Hash,
    created_ms: i64,
    body: Body,

    pub fn submit(target: Target, id: q.Id, body: Body, now: i64) !Revision {
        const item = Revision{ .id = id, .document = target.scope.document, .revision = target.scope.revision, .problem = target.problem, .dependencies = target.dependencies, .author = target.scope.member, .partition = try target.partition(), .created_ms = now, .body = body };
        try item.check(target);
        return item;
    }

    pub fn check(self: Revision, target: Target) !void {
        if (!q.validId(self.id) or self.created_ms <= 0 or std.mem.allEqual(u8, &self.author, 0)) return error.InvalidSolution;
        if (!equal(u8, &self.partition, &try target.partition()) or !equal(u8, &self.document, &target.scope.document) or !equal(u8, &self.revision, &target.scope.revision) or !std.meta.eql(self.problem, target.problem) or self.dependencies.len != target.dependencies.len) return error.SourceChanged;
        for (self.dependencies, target.dependencies) |saved, current| if (!std.meta.eql(saved, current)) return error.SourceChanged;
        if (target.scope.visibility == .private and !equal(u8, &self.author, &target.scope.member)) return error.Forbidden;
        try self.body.check();
    }

    pub fn digest(self: Revision, a: std.mem.Allocator) !q.Hash {
        const bytes = try std.json.Stringify.valueAlloc(a, self, .{});
        defer a.free(bytes);
        return q.hash(bytes);
    }

    pub fn retry(self: Revision, a: std.mem.Allocator, other: Revision) !void {
        var candidate = other;
        candidate.created_ms = self.created_ms;
        const old = try std.json.Stringify.valueAlloc(a, self, .{});
        defer a.free(old);
        const new = try std.json.Stringify.valueAlloc(a, candidate, .{});
        defer a.free(new);
        if (!equal(u8, old, new)) return error.Conflict;
    }
};
pub const page_size = 4;
pub const Action = union(enum) { vote: struct { solution: q.Id, expected: q.Hash }, put: Revision, list: ?q.Id, recommended, report: Report, moderate: Moderation, review: Judgment };
pub const Api = struct { queue: ?*const fn (*anyopaque, std.mem.Allocator, Target, ?q.Hash) anyerror!Queue = null, context: *anyopaque, perform: *const fn (*anyopaque, std.mem.Allocator, Target, Action) anyerror![]const Entry };

pub const Decision = struct {
    outcome: enum { verified, disputed, rejected },
    reasoning: []const u8,
    answer: []const u8,

    pub fn check(self: Decision) !void {
        var remaining: usize = 4096;
        try checkText(self.reasoning, 2048, &remaining);
        try checkText(self.answer, 2048, &remaining);
    }
};
pub const Review = struct {
    solution: q.Id,
    digest: q.Hash,
    reviewer: q.Hash,
    subject: q.Id,
    reviewed_ms: i64,
    decision: Decision,
    version: u8,

    pub fn check(self: Review, a: std.mem.Allocator, item: Revision) !void {
        if (self.version != 1 or !q.validId(self.subject) or self.reviewed_ms < item.created_ms or std.mem.allEqual(u8, &self.reviewer, 0) or equal(u8, &self.reviewer, &item.author)) return error.InvalidReview;
        try self.decision.check();
        if (!equal(u8, &self.solution, &item.id) or !equal(u8, &self.digest, &try item.digest(a))) return error.SourceChanged;
    }
};
pub const Entry = struct { withdrawn: bool = false, can_moderate: bool = false, item: Revision, review: ?Review = null, can_review: bool = false };
pub const Judgment = struct { solution: q.Id, expected: q.Hash, decision: Decision };

pub const Report = struct {
    solution: q.Id,
    expected: q.Hash,
    category: enum { incorrect, abuse, privacy, other },
    reason: []const u8,

    pub fn check(self: Report) !void {
        if (!q.validId(self.solution) or std.mem.allEqual(u8, &self.expected, 0)) return error.BadRequest;
        var left: usize = 2048;
        try checkText(self.reason, 2048, &left);
    }
};

pub const Case = struct { key: q.Hash, item: Revision, issue: Report, submitted_ms: i64 };
pub const Queue = struct { items: []const Case, next: ?q.Hash };

pub const Moderation = struct {
    report: q.Hash,
    solution: q.Id,
    expected: q.Hash,
    outcome: enum { dismiss, withdraw },
    reason: []const u8,

    pub fn check(self: Moderation) !void {
        if (!q.validId(self.solution) or std.mem.allEqual(u8, &self.report, 0) or std.mem.allEqual(u8, &self.expected, 0)) return error.BadRequest;
        var remaining: usize = 2048;
        try checkText(self.reason, 2048, &remaining);
    }
};
