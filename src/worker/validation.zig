//! Restricted Cloud Run delivery handler. Cloud Run IAM authenticates the
//! invoker upstream. No request header or payload can select the source.
const std = @import("std");
const httpz = @import("httpz");
const q = @import("quilldoc");
const Jobs = @import("../storage/jobs.zig").Jobs;
const Artifact = @import("../catalog/publication.zig").Artifact;
const Store = @import("../storage/artifacts.zig").Store;
const Delivery = @import("tasks.zig").Delivery;
const jobs = @import("jobs.zig");
const Allocator = std.mem.Allocator;

pub const Plan = struct {
    candidate: Artifact,
    previous: ?Artifact = null,
    correction_batch: ?q.Hash = null,

    pub fn digest(self: Plan, a: Allocator) !q.Hash {
        const serialized = if (self.correction_batch == null) try std.json.Stringify.valueAlloc(a, .{ .candidate = self.candidate, .previous = self.previous }, .{}) else try std.json.Stringify.valueAlloc(a, self, .{});
        defer a.free(serialized);
        return q.hash(serialized);
    }
};

fn fetch(store: Store, artifact: Artifact) ![]u8 {
    try artifact.check();
    if (artifact.bytes > 256 << 20) return error.ArtifactLimit;
    const buffer = try std.heap.page_allocator.alloc(u8, @intCast(artifact.bytes));
    errdefer std.heap.page_allocator.free(buffer);
    var start: usize = 0;
    while (start < buffer.len) {
        const end = @min(buffer.len, start + (1 << 20));
        try store.range(artifact, start, buffer[start..end]);
        start = end;
    }
    if (!std.mem.eql(u8, &artifact.digest, &q.hash(buffer))) return error.Integrity;
    return buffer;
}

pub fn validate(store: Store, plan: Plan, input: jobs.Input) !void {
    return validateWithReviews(store, plan, input, null);
}
const Reviews = struct { db: @import("../storage/firestore.zig").Firestore, arena: Allocator };
fn validateWithReviews(store: Store, plan: Plan, input: jobs.Input, reviews: ?Reviews) !void {
    const current = try fetch(store, plan.candidate);
    defer std.heap.page_allocator.free(current);
    const prior = if (plan.previous) |item| try fetch(store, item) else null;
    defer if (prior) |bytes| std.heap.page_allocator.free(bytes);
    const scratch = try std.heap.page_allocator.alloc(u8, 128 << 20);
    defer std.heap.page_allocator.free(scratch);
    try q.validate.bound(current, prior, .{ .document = input.document, .revision = input.revision, .source = input.source }, scratch, .{});
    if (plan.correction_batch) |expected| {
        const previous = prior orelse return error.InvalidArtifact;
        const access = reviews orelse return error.ReconciliationRequired;
        const header = try q.wire.Header.parse(previous, previous.len, .{});
        const corrections = @import("../storage/corrections.zig").Corrections{ .db = access.db };
        const batch = try corrections.batch(access.arena, input.document, header.revision) orelse return error.ReconciliationRequired;
        if (!std.mem.eql(u8, &expected, &batch.digest)) return error.ReconciliationRequired;
        try @import("../collaboration/rebuild.zig").verify(access.arena, previous, current, batch.decisions, scratch, .{});
    }
}

pub const Worker = struct {
    store: Jobs,
    worker: q.Id,

    pub fn execute(self: Worker, a: Allocator, delivery: Delivery) !void {
        const plan = blk: {
            var tx = try self.store.db.begin(a);
            defer tx.abort();
            const d = try Jobs.definition(tx, delivery.key);
            const input = try std.json.parseFromSliceLeaky(jobs.Input, a, d.input.stringValue, .{});
            if (input.stage != .validate) return error.UnsupportedStage;
            const configured = try std.json.parseFromSliceLeaky(Plan, a, (d.validation_plan orelse return error.MissingPlan).stringValue, .{});
            if (!std.mem.eql(u8, &input.configuration, &try configured.digest(a)) or !std.mem.eql(u8, &delivery.key, &try input.key())) return error.InvalidJob;
            break :blk configured;
        };
        const objects = self.store.objects orelse return error.MissingObjectStore;
        const claimed = try self.store.claimDelivery(a, delivery, self.worker, 900);
        const lease = claimed.lease orelse return error.InvalidJob;
        validateWithReviews(objects, plan, claimed.input, .{ .db = self.store.db, .arena = a }) catch |err| {
            const reason: jobs.Failure = switch (err) {
                error.Integrity, error.SourceChanged, error.InvalidArtifact, error.ArtifactLimit, error.InvalidFormat, error.UnresolvedReference, error.Unsupported => .invalid_input,
                error.OutOfMemory, error.ResourceLimit, error.ReconciliationRequired, error.InvalidCorrection, error.StructuralEdit, error.Conflict => .review,
                else => .transient,
            };
            _ = try self.store.transition(a, delivery.key, .{ .fail = .{ .lease = lease, .reason = reason } });
            return;
        };
        _ = try self.store.transition(a, delivery.key, .{ .complete = .{ .lease = lease, .receipt = plan.candidate } });
    }

    pub fn routes(server: *httpz.Server(*Worker)) !void {
        var router = try server.router(.{});
        router.post("/internal/stages", handle, .{});
    }

    fn handle(self: *Worker, req: *httpz.Request, res: *httpz.Response) !void {
        res.header("Cache-Control", "private, no-store, no-transform");
        if (!std.ascii.eqlIgnoreCase(req.header("content-type") orelse "", "application/x-protobuf")) {
            res.status = 415;
            return;
        }
        const delivery = Delivery.decode(req.arena, req.body() orelse "") catch {
            res.status = 400;
            return;
        };
        self.execute(req.arena, delivery) catch |err| {
            res.status = switch (err) {
                error.ObsoleteDelivery, error.Forbidden, error.NotFound => 204,
                error.UnsupportedStage => 422,
                else => 503,
            };
            if (res.status != 204) std.log.warn("validation delivery failed ({s})", .{@errorName(err)});
            return;
        };
        res.status = 204;
    }
};
