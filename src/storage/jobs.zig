const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const catalog = @import("catalog.zig");
const jobs = @import("../worker/jobs.zig");
const Allocator = std.mem.Allocator;

const Definition = struct { approved: fs.Flag, input: fs.Text, max_attempts: fs.Integer, billing_member: ?fs.Text = null, inference: ?fs.Text = null, solution_request: ?fs.Text = null, validation_plan: ?fs.Text = null };
const Stored = struct { record: fs.Text };
pub const Jobs = struct {
    db: fs.Firestore,
    objects: ?@import("artifacts.zig").Store = null,

    pub fn api(self: *Jobs) jobs.Api {
        return .{ .context = self, .perform = perform };
    }
    pub fn load(tx: fs.Transaction, key: q.Hash) !?jobs.Job {
        const doc = (try tx.get(Stored, "region_jobs", &std.fmt.bytesToHex(key, .lower))) orelse return null;
        const job = try std.json.parseFromSliceLeaky(jobs.Job, tx.arena, doc.fields.record.stringValue, .{});
        if (!std.mem.eql(u8, &key, &try job.input.key())) return error.InvalidJob;
        return job;
    }
    pub fn definition(tx: fs.Transaction, key: q.Hash) !Definition {
        const d = (try tx.get(Definition, "ingestion_runs", &std.fmt.bytesToHex(key, .lower))) orelse return error.NotFound;
        if (!d.fields.approved.booleanValue) return error.Forbidden;
        return d.fields;
    }

    const extraction = @import("../extraction/regions.zig");
    const Artifact = @import("../catalog/publication.zig").Artifact;
    fn approvedInput(tx: fs.Transaction, key: q.Hash) !jobs.Input {
        const d = try definition(tx, key);
        const input = try std.json.parseFromSliceLeaky(jobs.Input, tx.arena, d.input.stringValue, .{});
        if (!std.mem.eql(u8, &key, &try input.key())) return error.InvalidJob;
        return input;
    }

    fn cachedReceipt(tx: fs.Transaction, destination: q.Hash, source: q.Hash) !?Artifact {
        _ = try approvedInput(tx, destination);
        const record = try load(tx, source) orelse return null;
        if (record.state != .completed) return null;
        if (!std.mem.eql(u8, &destination, &source)) _ = try approvedInput(tx, source);
        const receipt = record.receipt orelse return error.InvalidArtifact;
        try receipt.check();
        return receipt;
    }

    pub const Hit = struct { checkpoint: extraction.Checkpoint, receipt: Artifact };

    /// Internal worker read. Both revision-specific approvals must still be
    /// active after storage I/O. No scans or cross-document lookup.
    pub fn checkpoint(self: Jobs, a: Allocator, plan: extraction.Plan, document: q.Id, revision: q.Id, previous: q.Id) !?Hit {
        const destination = try (try plan.input(document, revision)).key();
        const source = try (try plan.input(document, previous)).key();
        const receipt = blk: {
            var tx = try self.db.begin(a);
            defer tx.abort();
            break :blk try cachedReceipt(tx, destination, source) orelse return null;
        };
        const parsed = try self.readCheckpoint(a, plan, receipt);
        var tx = try self.db.begin(a);
        defer tx.abort();
        const current = try cachedReceipt(tx, destination, source) orelse return error.SourceChanged;
        if (current.generation != receipt.generation or current.bytes != receipt.bytes or !std.mem.eql(u8, &current.digest, &receipt.digest) or
            !std.mem.eql(u8, current.bucket, receipt.bucket) or !std.mem.eql(u8, current.object, receipt.object)) return error.SourceChanged;
        return .{ .checkpoint = parsed, .receipt = receipt };
    }

    fn readCheckpoint(self: Jobs, a: Allocator, plan: extraction.Plan, receipt: Artifact) !extraction.Checkpoint {
        if (receipt.bytes > 1 << 20) return error.OutputLimit;
        const bytes = try a.alloc(u8, @intCast(receipt.bytes));
        try (self.objects orelse return error.MissingObjectStore).range(receipt, 0, bytes);
        if (!std.mem.eql(u8, &receipt.digest, &q.hash(bytes))) return error.Integrity;
        const parsed = try extraction.Checkpoint.parse(a, plan.region, bytes);
        for (parsed.output.nodes) |node| if (node.warnings.len != 0) return error.ReviewRequired;
        return parsed;
    }

    fn save(tx: *fs.Transaction, key: q.Hash, job: jobs.Job) !void {
        const a = tx.arena;
        const fields = .{
            .record = fs.text(try std.json.Stringify.valueAlloc(a, job, .{})),
            .state = fs.text(@tagName(job.state)),
            .dispatch_pending = fs.flag(job.dispatch_pending),
            .retry_at = try fs.Integer.from(a, job.retry_at),
            .lease_expires = try fs.Integer.from(a, if (job.lease) |l| l.expires else @as(i64, 0)),
            .fence = try fs.Integer.from(a, job.fence),
            .stage = fs.text(@tagName(job.input.stage)),
        };
        const name = try tx.db.name(a, "region_jobs", &std.fmt.bytesToHex(key, .lower));
        try tx.commit(.{.{ .update = .{ .name = name, .fields = fields } }});
    }

    pub const Result = union(enum) {
        queued,
        pending: jobs.State,
        candidate: @import("../catalog/publication.zig").Artifact,
    };

    /// An approved definition grants generation for this exact stage key.
    /// A conflicting transaction must retry from the membership check.
    pub fn solution(self: Jobs, a: Allocator, uid: []const u8, request: @import("../solutions/request.zig").Request) !Result {
        if (uid.len == 0 or uid.len > 128) return error.Forbidden;
        const input = try request.input();
        const key = try input.key();
        var tx = try self.db.begin(a);
        defer tx.abort();
        const member_key = catalog.memberKey(uid);
        try approved(tx, "memberships", &member_key);
        try authorizeScope(tx, q.hash(uid), request);
        const d = try definition(tx, key);
        if (try load(tx, key)) |existing| {
            if (existing.state != .completed) return .{ .pending = existing.state };
            const receipt = existing.receipt orelse return error.InvalidArtifact;
            try receipt.check();
            return .{ .candidate = receipt };
        }
        _ = try enqueue(&tx, key, d);
        return .queued;
    }

    pub fn authorizeScope(tx: fs.Transaction, member: q.Hash, request: @import("../solutions/request.zig").Request) !void {
        switch (request.scope) {
            .private => |owner| if (!std.mem.eql(u8, &owner, &member)) return error.Forbidden,
            .class => |id| try approved(tx, "class_memberships", try std.fmt.allocPrint(tx.arena, "{s}_{s}", .{ std.fmt.bytesToHex(id, .lower), std.fmt.bytesToHex(member, .lower) })),
            .hunter => {},
        }
        _ = try catalog.active(tx, request.document, request.revision);
    }

    fn approved(tx: fs.Transaction, collection: []const u8, key: []const u8) !void {
        const record = (try tx.get(catalog.Member, collection, key)) orelse return error.Forbidden;
        const member = try record.fields.decode();
        if (member.state != .approved or (member.expires_at != null and member.expires_at.? <= std.time.timestamp())) return error.Forbidden;
    }
    fn perform(ctx: *anyopaque, a: Allocator, uid: []const u8, key: q.Hash, action: jobs.Action) !jobs.Job {
        const self: *Jobs = @ptrCast(@alignCast(ctx));
        var tx = try self.db.begin(a);
        defer tx.abort();
        const doc = (try tx.get(catalog.Member, "memberships", &catalog.memberKey(uid))) orelse return error.Forbidden;
        const member = try doc.fields.decode();
        const now = std.time.timestamp();
        if (member.state != .approved or (!member.operator and !member.administrator) or (member.expires_at != null and member.expires_at.? <= now)) return error.Forbidden;
        if (try load(tx, key)) |record| {
            if (action != .cancel or record.state == .cancelled) return record;
            var job = record;
            try job.apply(.cancel, now);
            try save(&tx, key, job);
            return job;
        }
        if (action != .enqueue) return error.NotFound;
        const d = try definition(tx, key);
        return enqueue(&tx, key, d);
    }

    fn enqueue(tx: *fs.Transaction, key: q.Hash, d: Definition) !jobs.Job {
        const a = tx.arena;
        const input = try std.json.parseFromSliceLeaky(jobs.Input, a, d.input.stringValue, .{});
        if (!std.mem.eql(u8, &key, &try input.key())) return error.InvalidJob;
        const attempts = try d.max_attempts.as(u16);
        if (attempts == 0) return error.InvalidJob;
        const job = jobs.Job{ .input = input, .max_attempts = attempts };
        try save(tx, key, job);
        return job;
    }

    fn stageKey(self: Jobs, a: Allocator, name: []const u8) !q.Hash {
        if (name.len < 64) return error.InvalidResponse;
        var key: q.Hash = undefined;
        _ = std.fmt.hexToBytes(&key, name[name.len - 64 ..]) catch return error.InvalidResponse;
        const canonical = try self.db.name(a, "region_jobs", &std.fmt.bytesToHex(key, .lower));
        if (!std.mem.eql(u8, canonical, name)) return error.InvalidResponse;
        return key;
    }

    /// Read one bounded page, oldest expiry first. Successfully recovered
    /// records leave this query, so the next pass advances without a cursor.
    pub fn expired(self: Jobs, a: Allocator, now: i64) ![]const q.Hash {
        if (now <= 0) return error.InvalidDeadline;
        const field = .{ .fieldPath = "lease_expires" };
        const query = .{
            .select = .{ .fields = .{.{ .fieldPath = "__name__" }} },
            .from = .{.{ .collectionId = "region_jobs" }},
            .where = .{ .compositeFilter = .{ .op = "AND", .filters = .{
                .{ .fieldFilter = .{ .field = field, .op = "GREATER_THAN", .value = try fs.Integer.from(a, 0) } },
                .{ .fieldFilter = .{ .field = field, .op = "LESS_THAN_OR_EQUAL", .value = try fs.Integer.from(a, now) } },
            } } },
            .orderBy = .{.{ .field = field, .direction = "ASCENDING" }},
            .limit = 32,
        };
        const bytes = try self.db.runQuery(a, query);
        const rows = try std.json.parseFromSliceLeaky([]const QueryRow, a, bytes, .{ .ignore_unknown_fields = true });
        if (rows.len > 33) return error.InvalidResponse;
        const keys = try a.alloc(q.Hash, rows.len);
        var used: usize = 0;
        for (rows) |row| {
            const doc = row.document orelse {
                if (row.readTime == null) return error.InvalidResponse;
                continue;
            };
            if (used == 32) return error.InvalidResponse;
            keys[used] = try self.stageKey(a, doc.name);
            used += 1;
        }
        return keys[0..used];
    }

    pub fn recover(self: Jobs, a: Allocator, key: q.Hash) !bool {
        var tx = try self.db.begin(a);
        defer tx.abort();
        var job = try load(tx, key) orelse return false;
        if (!try job.expire(std.time.timestamp())) return false;
        if (job.dispatch_pending) {
            _ = approvedInput(tx, key) catch |err| switch (err) {
                error.NotFound, error.Forbidden => {
                    job.state = .blocked;
                    job.failure = .permission;
                    job.dispatch_pending = false;
                    try save(&tx, key, job);
                    return true;
                },
                else => return err,
            };
        }
        try save(&tx, key, job);
        return true;
    }

    const QueryRow = struct { document: ?struct { name: []const u8 } = null, readTime: ?[]const u8 = null };

    /// Query only keys. A later dispatch rechecks the full record and approval.
    /// Resume after the last returned key, even when that job has since run.
    pub fn pending(self: Jobs, a: Allocator, after: ?q.Hash, limit: u8) ![]const q.Hash {
        if (limit == 0 or limit > 100) return error.BadRequest;
        const collection = "region_jobs";
        const Cursor = struct { before: bool, values: [1]struct { referenceValue: []const u8 } };
        const cursor: ?Cursor = if (after) |key| .{ .before = false, .values = .{.{ .referenceValue = try self.db.name(a, collection, &std.fmt.bytesToHex(key, .lower)) }} } else null;
        const field = .{ .fieldPath = "__name__" };
        const query = .{
            .select = .{ .fields = .{field} },
            .from = .{.{ .collectionId = collection }},
            .where = .{ .fieldFilter = .{ .field = .{ .fieldPath = "dispatch_pending" }, .op = "EQUAL", .value = fs.flag(true) } },
            .orderBy = .{.{ .field = field, .direction = "ASCENDING" }},
            .startAt = cursor,
            .limit = limit,
        };
        const bytes = try self.db.runQuery(a, query);
        const rows = try std.json.parseFromSliceLeaky([]const QueryRow, a, bytes, .{ .ignore_unknown_fields = true });
        if (rows.len > limit + 1) return error.InvalidResponse;
        const keys = try a.alloc(q.Hash, limit);
        var used: usize = 0;
        var last = after;
        for (rows) |row| {
            const doc = row.document orelse {
                if (row.readTime == null) return error.InvalidResponse;
                continue;
            };
            if (used == limit) return error.InvalidResponse;
            keys[used] = try self.stageKey(a, doc.name);
            if (last) |prior| if (std.mem.order(u8, &prior, &keys[used]) != .lt) return error.InvalidResponse;
            last = keys[used];
            used += 1;
        }
        return keys[0..used];
    }

    /// Reconcile one durable intent. Never send a task inside a transaction.
    pub fn dispatch(self: Jobs, a: Allocator, key: q.Hash, queue: @import("../worker/tasks.zig").Queue) !@import("../worker/tasks.zig").Queue.Submission {
        const job = blk: {
            var tx = try self.db.begin(a);
            defer tx.abort();
            _ = try approvedInput(tx, key);
            break :blk try load(tx, key) orelse return error.NotFound;
        };
        return queue.submit(a, job);
    }

    /// Caller authenticates the queue identity before decoding a delivery.
    pub fn claimDelivery(self: Jobs, a: Allocator, delivery: @import("../worker/tasks.zig").Delivery, worker: q.Id, seconds: u32) !jobs.Job {
        var tx = try self.db.begin(a);
        defer tx.abort();
        _ = try approvedInput(tx, delivery.key);
        var job = try load(tx, delivery.key) orelse return error.NotFound;
        if (!job.dispatch_pending or delivery.next_fence == 0 or job.fence != delivery.next_fence - 1) return error.ObsoleteDelivery;
        try job.apply(.{ .claim = .{ .worker = worker, .seconds = seconds } }, std.time.timestamp());
        try save(&tx, delivery.key, job);
        return job;
    }

    /// Internal worker use only. Re-read approval and lease inside the same
    /// transaction. Retry a conflict by starting a new transaction.
    pub fn transition(self: Jobs, a: Allocator, key: q.Hash, cmd: jobs.Command) !jobs.Job {
        return self.applyTransition(a, key, cmd, null);
    }

    pub fn finishExtraction(self: Jobs, a: Allocator, input: jobs.Input, lease: jobs.Lease, plan: extraction.Plan, receipt: Artifact) !jobs.Job {
        const key = try input.key();
        const expected = try (try plan.input(input.document, input.revision)).key();
        if (!std.mem.eql(u8, &key, &expected)) return error.InvalidJob;
        return self.applyTransition(a, key, .{ .complete = .{ .lease = lease, .receipt = receipt } }, plan);
    }

    fn applyTransition(self: Jobs, a: Allocator, key: q.Hash, cmd: jobs.Command, plan: ?extraction.Plan) !jobs.Job {
        if (cmd == .complete) {
            // Avoid holding a Firestore transaction open during object I/O.
            // A cancellation or lease change during verification wins below.
            {
                var preflight = try self.db.begin(a);
                defer preflight.abort();
                _ = try definition(preflight, key);
                var candidate = (try load(preflight, key)) orelse return error.NotFound;
                if (candidate.input.stage == .extract and plan == null) return error.MissingPlan;
                try candidate.apply(cmd, std.time.timestamp());
            }
            if (plan) |approved_plan| {
                _ = try self.readCheckpoint(a, approved_plan, cmd.complete.receipt);
            } else {
                const scratch = try a.alloc(u8, @intCast(@min(cmd.complete.receipt.bytes, 1 << 20)));
                defer a.free(scratch);
                try (self.objects orelse return error.MissingObjectStore).verify(cmd.complete.receipt, scratch, 256 << 20);
            }
        }
        var tx = try self.db.begin(a);
        defer tx.abort();
        _ = try definition(tx, key);
        var job = (try load(tx, key)) orelse return error.NotFound;
        try job.apply(cmd, std.time.timestamp());
        try save(&tx, key, job);
        return job;
    }
};
