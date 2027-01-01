//! Trusted scheduler input. Resolve content and dependencies from the pinned
//! publication, never from a client-supplied set of hashes or private notes.
const std = @import("std");
const q = @import("quilldoc");
const jobs = @import("../worker/jobs.zig");

pub const Scope = union(enum) {
    private: q.Hash,
    class: q.Id,
    hunter,
};
pub const Reference = struct { node: q.Id, content: q.Hash };

pub const Request = struct {
    document: q.Id,
    revision: q.Id,
    problem: Reference,
    /// Canonical reading order, including shared instructions and figures.
    dependencies: []const Reference,
    policy: q.Hash,
    scope: Scope,

    pub fn input(self: Request) !jobs.Input {
        if (!q.validId(self.document) or !q.validId(self.revision) or !q.validId(self.problem.node) or
            std.mem.allEqual(u8, &self.problem.content, 0) or std.mem.allEqual(u8, &self.policy, 0) or self.dependencies.len > 128) return error.InvalidProblem;
        var hash = std.crypto.hash.Blake3.init(.{});
        hash.update("quill-solution-v1");
        hash.update(&self.problem.node);
        hash.update(@tagName(self.scope));
        switch (self.scope) {
            .private => |owner| {
                if (std.mem.allEqual(u8, &owner, 0)) return error.InvalidScope;
                hash.update(&owner);
            },
            .class => |id| {
                if (!q.validId(id)) return error.InvalidScope;
                hash.update(&id);
            },
            .hunter => {},
        }
        for (self.dependencies, 0..) |dep, i| {
            if (!q.validId(dep.node) or std.mem.allEqual(u8, &dep.content, 0) or std.mem.eql(u8, &dep.node, &self.problem.node)) return error.InvalidDependency;
            for (self.dependencies[0..i]) |prior| if (std.mem.eql(u8, &dep.node, &prior.node)) return error.InvalidDependency;
            hash.update(&dep.node);
            hash.update(&dep.content);
        }
        var region: q.Hash = undefined;
        hash.final(&region);
        return .{ .document = self.document, .revision = self.revision, .source = self.problem.content, .configuration = self.policy, .region = region, .stage = .solution, .parser_versions = "quilldoc-v1", .schema_version = 1, .model_policy = "solution-v1" };
    }
};

/// Resolve a complete problem from a validated, authorized revision. The
/// caller owns dependency storage. Subparts are included in their parent
/// problem so a request never silently loses shared instructions.
pub fn resolve(query: *q.query.Query, problem: q.Id, scope: Scope, policy: q.Hash, storage: []Reference) !Request {
    const exercise = try query.exercise(problem);
    if (exercise.statement.kind != .problem) return error.ParentProblemRequired;
    var deps = Dependencies{ .problem = problem, .out = storage[0..@min(storage.len, 128)] };
    for (exercise.instructions) |record| try deps.add(record);
    for (exercise.descendants) |record| try deps.add(record);

    // Direct references may point outside the problem tree. Capture one
    // level only. Cross-references can form cycles in valid QuillDoc.
    for (exercise.instructions) |record| try deps.direct(query, record);
    try deps.direct(query, exercise.statement);
    for (exercise.descendants) |record| try deps.direct(query, record);
    const header = query.reader.header;
    const result = Request{ .document = header.document, .revision = header.revision, .problem = reference(exercise.statement), .dependencies = deps.out[0..deps.count], .policy = policy, .scope = scope };
    _ = try result.input();
    return result;
}

fn reference(record: q.schema.Record) Reference {
    return .{ .node = record.id, .content = record.contentHash() };
}

const Dependencies = struct {
    problem: q.Id,
    out: []Reference,
    count: usize = 0,
    remaining: usize = 512,

    fn seen(self: *Dependencies, id: q.Id) bool {
        if (std.mem.eql(u8, &self.problem, &id)) return true;
        for (self.out[0..self.count]) |ref| if (std.mem.eql(u8, &ref.node, &id)) return true;
        return false;
    }
    fn add(self: *Dependencies, record: q.schema.Record) !void {
        if (self.seen(record.id)) return;
        if (self.count == self.out.len) return error.ResourceLimit;
        self.out[self.count] = reference(record);
        self.count += 1;
    }
    fn capture(self: *Dependencies, query: *q.query.Query, id: q.Id) !void {
        if (self.remaining == 0) return error.ResourceLimit;
        self.remaining -= 1;
        if (!self.seen(id)) try self.add(try query.node(id));
    }
    fn direct(self: *Dependencies, query: *q.query.Query, record: q.schema.Record) !void {
        const fields = try q.schema.Fields.parse(try q.cbor.parse(record.payload), 0x7fffe);
        if (fields.slots[5]) |refs| {
            var it = refs.children();
            while (it.rest.len != 0) try self.capture(query, (try it.next()).body[0..16].*);
        }
        if (record.kind == .cross_reference) try self.capture(query, try fields.id(16));
    }
};
