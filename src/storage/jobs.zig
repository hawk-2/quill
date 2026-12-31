const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const catalog = @import("catalog.zig");
const jobs = @import("../worker/jobs.zig");
const Allocator = std.mem.Allocator;

const Definition = struct { approved: fs.Flag, input: fs.Text, max_attempts: fs.Integer, billing_member: ?fs.Text = null, inference: ?fs.Text = null, solution_request: ?fs.Text = null };
const Stored = struct { record: fs.Text };
pub const Jobs = struct {
    db: fs.Firestore,
    objects: @import("artifacts.zig").Store,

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

    fn save(tx: *fs.Transaction, key: q.Hash, job: jobs.Job) !void {
        const a = tx.arena;
        const fields = .{
            .record = fs.text(try std.json.Stringify.valueAlloc(a, job, .{})),
            .state = fs.text(@tagName(job.state)),
            .dispatch_pending = fs.flag(job.dispatch_pending),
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

    /// Internal worker use only. Re-read approval and lease inside the same
    /// transaction. Retry a conflict by starting a new transaction.
    pub fn transition(self: Jobs, a: Allocator, key: q.Hash, cmd: jobs.Command) !jobs.Job {
        if (cmd == .complete) {
            // Avoid holding a Firestore transaction open during object I/O.
            // A cancellation or lease change during verification wins below.
            {
                var preflight = try self.db.begin(a);
                defer preflight.abort();
                _ = try definition(preflight, key);
                var pending = (try load(preflight, key)) orelse return error.NotFound;
                try pending.apply(cmd, std.time.timestamp());
            }
            const scratch = try a.alloc(u8, @intCast(@min(cmd.complete.receipt.bytes, 1 << 20)));
            defer a.free(scratch);
            try self.objects.verify(cmd.complete.receipt, scratch, 256 << 20);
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
