//! Build a draft only. The caller supplies the complete trusted approval
//! batch for a pinned base and the authorized ingestion inputs in preorder.
//! Search and publication must use the resulting revision, never the base.
const std = @import("std");
const q = @import("quilldoc");
pub const pack = @import("pack");
const Approval = @import("corrections.zig").Approval;

pub fn corrected(w: *q.writer.Writer, metadata: q.writer.Metadata, inputs: []const pack.Input, previous: []const u8, decisions: []const Approval, scratch: []u8, limits: q.validate.Limits) ![]const u8 {
    if (inputs.len > limits.nodes or decisions.len > inputs.len) return error.ResourceLimit;
    if (decisions.len == 0 or metadata.previous != null or metadata.maps.len != 0) return error.InvalidCorrection;
    const header = try q.wire.Header.parse(previous, previous.len, limits.layout);
    if (!std.mem.eql(u8, &w.document, &header.document) or std.mem.eql(u8, &w.revision, &header.revision)) return error.SourceChanged;
    var arena = std.heap.ArenaAllocator.init(w.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var by_node = std.AutoHashMap(q.Id, *const Approval).init(a);
    for (decisions) |*decision| {
        const p = decision.proposal;
        if (!std.mem.eql(u8, &p.revision, &header.revision) or !std.mem.eql(u8, &p.document, &w.document)) return error.SourceChanged;
        const slot = try by_node.getOrPut(p.node);
        if (slot.found_existing) return error.Conflict;
        slot.value_ptr.* = decision;
    }
    const records = try a.dupe(pack.Input, inputs);
    const changes = try a.alloc(q.validate.Change, decisions.len);
    const ends = try a.alloc(u32, limits.run_depth);
    var used: usize = 0;
    for (records) |*input| {
        const candidate = try q.schema.Record.parse(input.record, ends);
        const decision = (by_node.fetchRemove(candidate.id) orelse continue).value;
        const patch = try decision.apply(w.document, candidate, ends);
        // Page offsets for a partial span cannot be assumed to survive a text edit.
        for (input.pages) |page| if (page.start != 0 or page.end != 0xffffffff) return error.ReconciliationRequired;
        input.record = decision.proposal.replacement;
        changes[used] = .{ .node = candidate.id, .before = decision.proposal.before, .after = patch.contentHash() };
        used += 1;
    }
    if (used != decisions.len) return error.UnresolvedReference;
    var m = metadata;
    m.previous = header.revision;
    return pack.corrected(w, m, records, previous, changes, scratch, limits);
}

/// A Firestore snapshot is sorted by node ID, while a draft is in reading
/// order. Verify every decision independently of either ordering.
pub fn verify(a: std.mem.Allocator, previous: []const u8, current: []const u8, decisions: []const Approval, scratch: []u8, limits: q.validate.Limits) !void {
    if (decisions.len == 0 or decisions.len > limits.nodes) return error.InvalidCorrection;
    const base = try q.wire.Header.parse(previous, previous.len, limits.layout);
    const changes = try a.alloc(q.validate.Change, decisions.len);
    defer a.free(changes);
    const ends = try a.alloc(u32, limits.run_depth);
    defer a.free(ends);
    for (decisions, changes) |decision, *change| {
        const p = decision.proposal;
        if (!std.mem.eql(u8, &p.document, &base.document) or !std.mem.eql(u8, &p.revision, &base.revision)) return error.SourceChanged;
        const record = try p.check(ends);
        _ = try decision.apply(base.document, record, ends);
        change.* = .{ .node = p.node, .before = p.before, .after = record.contentHash() };
    }
    try q.validate.sameNodes(previous, current, changes, scratch, limits);
}
