const std = @import("std");
const q = @import("quilldoc");

pub const Artifact = struct {
    bucket: []const u8,
    object: []const u8,
    generation: u64,
    bytes: u64,
    digest: q.Hash,

    pub fn check(self: Artifact) !void {
        if (self.bucket.len == 0 or self.object.len == 0 or self.generation == 0 or self.bytes == 0 or std.mem.allEqual(u8, &self.digest, 0)) return error.InvalidArtifact;
    }
};

pub const Publication = struct {
    document: q.Id,
    revision: q.Id,
    title: []const u8,
    edition: []const u8,
    artifact: Artifact,
    original: ?Artifact,
    search: Artifact,
    state: enum { authored, candidate, unreviewed, reported, verified, corrected, incorrect, withdrawn },
    hunter_distribution: bool,
    original_display: bool,
    scenes: []const @import("assignment").Scene = &.{},

    pub fn readable(self: Publication) !void {
        if (!self.hunter_distribution) return error.NotFound;
        if (!q.validId(self.document) or !q.validId(self.revision)) return error.InvalidArtifact;
        switch (self.state) {
            .candidate, .incorrect, .withdrawn => return error.NotFound,
            .unreviewed, .reported => {
                if (!self.original_display) return error.NotFound;
                const original = self.original orelse return error.NotFound;
                try original.check();
            },
            .authored, .verified, .corrected => {},
        }
        try self.artifact.check();
        try self.search.check();
    }
    pub fn requiresOriginal(self: Publication) bool {
        return self.state == .unreviewed or self.state == .reported;
    }
};

pub const Expectation = struct { revision: q.Id, search: q.Hash };
pub const Page = struct { items: []const Publication, next: ?[]const u8 };
pub const Catalog = struct {
    context: *anyopaque,
    list: *const fn (*anyopaque, std.mem.Allocator, []const u8, u8, ?[]const u8) anyerror!Page,
    // Returned strings borrow the request arena or immutable adapter data.
    current: *const fn (*anyopaque, std.mem.Allocator, []const u8, q.Id) anyerror!?Publication,
    // Transaction checks current operator rights and the expected pointer.
    commit: *const fn (*anyopaque, []const u8, ?Expectation, Publication) anyerror!void,
};
