//! At-least-once stage delivery. No inference or artifact I/O is performed by
//! state transitions. A completion receipt must refer to a durable upload.
const std = @import("std");
const q = @import("quilldoc");
const Artifact = @import("../catalog/publication.zig").Artifact;

pub const Stage = enum { preprocess, extract, assemble, validate, index, publish, solution };
pub const State = enum { queued, running, retryable_failure, blocked, completed, cancelled };
pub const Failure = enum { invalid_input, permission, transient, model, budget, review, unknown_outcome };
pub const Input = struct {
    document: q.Id,
    revision: q.Id,
    source: q.Hash,
    configuration: q.Hash,
    region: q.Hash,
    stage: Stage,
    parser_versions: []const u8,
    schema_version: u16,
    model_policy: []const u8,

    pub fn key(self: Input) !q.Hash {
        if (!q.validId(self.document) or !q.validId(self.revision) or self.schema_version == 0 or self.parser_versions.len == 0 or self.parser_versions.len > 1024 or self.model_policy.len == 0 or self.model_policy.len > 256) return error.InvalidJob;
        var hash = std.crypto.hash.Blake3.init(.{});
        hash.update("quill-stage-v1");
        hash.update(&self.document);
        hash.update(&self.revision);
        hash.update(&self.source);
        hash.update(&self.configuration);
        hash.update(&self.region);
        var u16bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &u16bytes, self.schema_version, .little);
        hash.update(&u16bytes);
        for ([_][]const u8{ @tagName(self.stage), self.parser_versions, self.model_policy }) |field| {
            std.mem.writeInt(u16, &u16bytes, @intCast(field.len), .little);
            hash.update(&u16bytes);
            hash.update(field);
        }
        var result: q.Hash = undefined;
        hash.final(&result);
        return result;
    }
};

pub const Lease = struct { worker: q.Id, fence: u64, expires: i64 };
pub const Command = union(enum) {
    claim: struct { worker: q.Id, seconds: u32 },
    renew: struct { lease: Lease, seconds: u32 },
    complete: struct { lease: Lease, receipt: Artifact },
    fail: struct { lease: Lease, reason: Failure },
    cancel,
};

pub const Job = struct {
    input: Input,
    state: State = .queued,
    fence: u64 = 0,
    lease: ?Lease = null,
    receipt: ?Artifact = null,
    failure: ?Failure = null,
    attempts: u16 = 0,
    retry_at: i64 = 0,
    max_attempts: u16,
    dispatch_pending: bool = true,

    pub fn requireWorker(self: Job, worker: q.Id, fence: u64, now: i64) !void {
        const current = self.lease orelse return error.StaleLease;
        if (self.state != .running or current.fence != fence or !std.mem.eql(u8, &current.worker, &worker) or current.expires <= now) return error.StaleLease;
    }
    fn expiry(now: i64, seconds: u32) !i64 {
        if (seconds == 0 or seconds > 3600) return error.InvalidLease;
        return std.math.add(i64, now, seconds);
    }
    /// A queue consumer may have disappeared after it claimed the task.
    /// Recovery never itself claims work or replays uncertain inference.
    pub fn expire(self: *Job, now: i64) !bool {
        if (self.state != .running) return false;
        const lease = self.lease orelse return error.InvalidJob;
        if (lease.expires > now) return false;
        const inference = self.input.stage == .extract or self.input.stage == .solution;
        self.lease = null;
        self.failure = if (inference) .unknown_outcome else .transient;
        self.dispatch_pending = !inference and self.attempts < self.max_attempts;
        self.state = if (self.dispatch_pending) .retryable_failure else .blocked;
        self.retry_at = 0;
        return true;
    }

    pub fn apply(self: *Job, cmd: Command, now: i64) !void {
        switch (cmd) {
            .claim => |request| {
                if (!q.validId(request.worker)) return error.InvalidLease;
                switch (self.state) {
                    .queued => {},
                    .retryable_failure => if (now < self.retry_at) return error.RetryLater,
                    .running => {
                        if (!try self.expire(now)) return error.Busy;
                        if (!self.dispatch_pending) return;
                    },
                    else => return error.Conflict,
                }
                if (self.attempts >= self.max_attempts) {
                    self.state = .blocked;
                    self.lease = null;
                    self.dispatch_pending = false;
                    return;
                }
                const expires = try expiry(now, request.seconds);
                self.fence = try std.math.add(u64, self.fence, 1);
                self.lease = .{ .worker = request.worker, .expires = expires, .fence = self.fence };
                self.state = .running;
                self.retry_at = 0;
                self.failure = null;
                self.dispatch_pending = false;
                self.attempts += 1;
            },
            .renew => |request| {
                try self.requireWorker(request.lease.worker, request.lease.fence, now);
                self.lease.?.expires = @max(self.lease.?.expires, try expiry(now, request.seconds));
            },
            .complete => |request| {
                try self.requireWorker(request.lease.worker, request.lease.fence, now);
                try request.receipt.check();
                self.receipt = request.receipt;
                self.state = .completed;
                self.lease = null;
            },
            .fail => |request| {
                try self.requireWorker(request.lease.worker, request.lease.fence, now);
                const retry = self.attempts < self.max_attempts and (request.reason == .transient or request.reason == .model);
                // Delay doubles after each attempt, capped at five minutes.
                // The queue schedules the deadline. Workers never sleep on a lease.
                const shift: u6 = @intCast(@min(self.attempts -| 1, 6));
                const seconds = @min(@as(i64, 5) << shift, 300);
                self.retry_at = if (retry) try std.math.add(i64, now, seconds) else 0;
                self.failure = if (!retry and request.reason == .model) .review else request.reason;
                self.lease = null;
                self.dispatch_pending = retry;
                self.state = if (retry) .retryable_failure else .blocked;
            },
            .cancel => {
                if (self.state == .completed) return error.Conflict;
                self.state = .cancelled;
                self.retry_at = 0;
                self.dispatch_pending = false;
                self.lease = null;
            },
        }
    }
};

pub const Action = enum { enqueue, status, cancel };
pub const Api = struct {
    context: *anyopaque,
    perform: *const fn (*anyopaque, std.mem.Allocator, []const u8, q.Hash, Action) anyerror!Job,
};
