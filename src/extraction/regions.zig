//! Model candidates are inert, unverified evidence. All anchors are indices
//! into the original ordered PDF line stream, never URLs or persistent IDs.
const std = @import("std");
const preprocessing = @import("../ingest/regions.zig");
pub const Region = preprocessing.Region;
const Allocator = std.mem.Allocator;
const Hash = [32]u8;

pub const Cache = struct {
    source: Hash,
    context: Hash,
    parser: Hash,
    schema: Hash,
    prompt: Hash,
    configuration: Hash,
    model: []const u8,

    pub fn key(self: Cache, region: Region) !Hash {
        try checkBounds(region);
        if (self.model.len == 0 or self.model.len > 128 or !std.unicode.utf8ValidateSlice(self.model)) return error.InvalidPolicy;
        var hash = std.crypto.hash.Blake3.init(.{});
        hash.update("quill/extraction/v1");
        for ([_]Hash{ self.source, region.key, self.context, self.parser, self.schema, self.prompt, self.configuration }) |digest| {
            if (std.mem.allEqual(u8, &digest, 0)) return error.InvalidPolicy;
            hash.update(&digest);
        }
        for ([_]usize{ region.context.start, region.target.start, region.target.end, region.context.end }) |index| {
            var buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &buf, index, .little);
            hash.update(&buf);
        }
        hash.update(&.{@intFromBool(region.continuation)});
        hash.update(self.model);
        var result: Hash = undefined;
        hash.final(&result);
        return result;
    }
};

fn checkBounds(r: Region) !void {
    if (r.context.start > r.target.start or r.target.start >= r.target.end or r.target.end > r.context.end or r.context.end - r.context.start > 4096) return error.InvalidBounds;
}

pub const Candidate = struct {
    kind: enum { heading, paragraph, problem, subproblem, shared_instructions, display_equation, figure, diagram, table },
    start: u32,
    end: u32,
    text: []const u8,
    label: ?[]const u8 = null,
    parent: ?u16 = null,
    references: []const u32 = &.{},
    warnings: []const enum { unreadable, ambiguous_label, incomplete_boundary } = &.{},
};

pub const Output = struct {
    nodes: []const Candidate,
    continues_previous: bool,
    continues_next: bool,
};

pub const Checkpoint = struct {
    region: Region,
    output: Output,

    /// Returned strings borrow the input or the caller's bounded arena.
    pub fn parse(a: Allocator, region: Region, raw: []const u8) !Checkpoint {
        try checkBounds(region);
        if (raw.len == 0 or raw.len > 1 << 20) return error.OutputLimit;
        const output = try std.json.parseFromSliceLeaky(Output, a, raw, .{ .max_value_len = 65536 });
        const result = Checkpoint{ .region = region, .output = output };
        try result.validate();
        return result;
    }

    fn validate(self: Checkpoint) !void {
        try checkBounds(self.region);
        const nodes = self.output.nodes;
        if (nodes.len == 0 or nodes.len > 1024) return error.OutputLimit;
        var covered = self.region.target.start;
        var ends = [_]u32{0} ** 1025;
        for (nodes, 0..) |node, i| {
            if (node.start < self.region.target.start or node.end > self.region.target.end or node.start >= node.end) return error.NotOwned;
            if (node.start > covered or (i > 0 and node.start < nodes[i - 1].start)) return error.Coverage;
            covered = @max(covered, node.end);
            if (node.text.len > 65536 or node.references.len > 32 or node.warnings.len > 3) return error.OutputLimit;
            if (std.mem.trim(u8, node.text, " \r\n\t").len == 0 and node.warnings.len == 0) return error.EmptyCandidate;
            if (node.label) |label| if (label.len == 0 or label.len > 128) return error.InvalidLabel;
            if (node.parent) |index| {
                if (index >= i) return error.InvalidParent;
                const parent = nodes[index];
                if (node.start < parent.start or node.end > parent.end) return error.InvalidParent;
            }
            const group: usize = if (node.parent) |p| @as(usize, p) + 1 else 0;
            if (node.start < ends[group]) return error.TranscriptionConflict;
            ends[group] = node.end;
            for (node.references, 0..) |line, j| {
                if (line < self.region.context.start or line >= self.region.context.end or std.mem.indexOfScalar(u32, node.references[0..j], line) != null) return error.InvalidReference;
            }
        }
        if (covered != self.region.target.end) return error.Coverage;
    }
};

pub const Entry = struct {
    candidate: Candidate,
    parent: ?usize,
    previous: ?usize = null,
    references: []usize,
};

/// Merge checkpoints in source order. Never guess which node an ambiguous
/// source reference means. The caller must retain checkpoints and arena.
pub fn merge(a: Allocator, parts: []const Checkpoint, line_count: usize) ![]Entry {
    if (parts.len == 0 or parts.len > 4096 or line_count > 1 << 20) return error.OutputLimit;
    var total: usize = 0;
    var next: usize = 0;
    var continuing = false;
    for (parts) |part| {
        try part.validate();
        if (part.region.target.start != next or part.region.context.end > line_count) return error.Coverage;
        if (continuing != part.output.continues_previous or (continuing and !part.region.continuation)) return error.BoundaryConflict;
        continuing = part.output.continues_next;
        next = part.region.target.end;
        total += part.output.nodes.len;
        if (total > 65536) return error.OutputLimit;
    }
    if (next != line_count or continuing) return error.Coverage;
    const entries = try a.alloc(Entry, total);
    const anchors = try a.alloc(?usize, line_count);
    defer a.free(anchors);
    @memset(anchors, null);
    var base: usize = 0;
    var last_root: usize = 0;
    for (parts) |part| {
        for (part.output.nodes, 0..) |node, i| {
            const index = base + i;
            const entry = &entries[index];
            entry.* = .{ .candidate = node, .parent = if (node.parent) |parent| base + parent else null, .references = try a.alloc(usize, node.references.len) };
            if (i == 0 and part.output.continues_previous) {
                const prior = entries[last_root].candidate;
                if (prior.kind != node.kind or prior.end != node.start or (prior.label != null and node.label != null and !std.mem.eql(u8, prior.label.?, node.label.?))) return error.BoundaryConflict;
                entry.previous = last_root;
            }
            if (node.parent == null) last_root = index;
            const slot = &anchors[node.start];
            slot.* = if (slot.* == null) index else total;
        }
        base += part.output.nodes.len;
    }
    for (entries, 0..) |entry, i| {
        for (entry.candidate.references, entry.references) |line, *ref| {
            const target = anchors[line] orelse return error.UnresolvedReference;
            if (target == total or target == i) return error.UnresolvedReference;
            ref.* = target;
        }
    }
    return entries;
}

/// The cache digest covers the precise preprocessing and inference inputs.
/// Revision is kept outside that digest to permit explicit revision reuse.
pub const Plan = struct {
    cache: Cache,
    region: Region,

    pub fn input(self: Plan, document: [16]u8, revision: [16]u8) !@import("../worker/jobs.zig").Input {
        return .{ .document = document, .revision = revision, .source = self.cache.source, .region = self.region.key, .configuration = try self.cache.key(self.region), .stage = .extract, .parser_versions = "region-v1", .schema_version = 1, .model_policy = self.cache.model };
    }
};
