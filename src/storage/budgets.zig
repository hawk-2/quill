//! Internal worker requests only. A single logical dispatch is identified by
//! its stage key and lease fence. Retrying an ambiguous commit cannot grant
//! another dispatch. A reconciler may settle old windows after they close.
const std = @import("std");
const fs = @import("firestore.zig");
const models = @import("../extraction/models.zig");
const q = @import("quilldoc");
const Allocator = std.mem.Allocator;

pub const Attempt = struct {
    stage: q.Hash,
    fence: u64,
    pub fn id(self: Attempt, a: Allocator) ![]const u8 {
        if (self.fence == 0 or std.mem.allEqual(u8, &self.stage, 0)) return error.InvalidAttempt;
        return std.fmt.allocPrint(a, "{s}_{d}", .{ std.fmt.bytesToHex(self.stage, .lower), self.fence });
    }
};

const Account = struct {
    limit: fs.Integer,
    held: fs.Integer,
    spent: fs.Integer,
};
const Record = struct {
    attempt: Attempt,
    window: u64,
    user: q.Hash,
    document: q.Id,
    model: []const u8,
    region: []const u8,
    rates: models.Rates,
    maximum: u64,
    escalation: bool,
    actual: ?models.Usage = null,

    fn accounts(self: Record, a: Allocator) ![]const []const u8 {
        const keys = try a.alloc([]const u8, if (self.escalation) 5 else 3);
        keys[0] = try std.fmt.allocPrint(a, "global_{d}", .{self.window});
        keys[1] = try std.fmt.allocPrint(a, "user_{d}_{s}", .{ self.window, std.fmt.bytesToHex(self.user, .lower) });
        keys[2] = try std.fmt.allocPrint(a, "document_{d}_{s}", .{ self.window, std.fmt.bytesToHex(self.document, .lower) });
        if (self.escalation) {
            keys[3] = try std.fmt.allocPrint(a, "helium_{d}", .{self.window});
            keys[4] = try std.fmt.allocPrint(a, "job_{s}", .{std.fmt.bytesToHex(self.attempt.stage, .lower)});
        }
        return keys;
    }
};
const Stored = struct { record: fs.Text };
const Write = struct {
    update: struct { name: []const u8, fields: Account },
};

pub const Ledger = struct {
    db: fs.Firestore,
    registry: []const models.Model,
    escalation: models.Escalation = .{},
    window: u64,

    pub fn reserve(self: Ledger, a: Allocator, attempt: Attempt, worker: q.Id, request: models.Request) !u64 {
        if (self.window == 0 or !q.validId(worker)) return error.InvalidScope;
        const quote = try models.quote(self.registry, request, self.escalation);
        const id = try attempt.id(a);
        var tx = try self.db.begin(a);
        defer tx.abort();
        if (try tx.get(Stored, "inference_reservations", id) != null) return error.AlreadyReserved;
        const runs = @import("jobs.zig").Jobs;
        const definition = try runs.definition(tx, attempt.stage);
        const member_key = (definition.billing_member orelse return error.Forbidden).stringValue;
        if (member_key.len != 64) return error.InvalidScope;
        var user: q.Hash = undefined;
        _ = try std.fmt.hexToBytes(&user, member_key);
        if (!std.mem.eql(u8, member_key, &std.fmt.bytesToHex(user, .lower))) return error.InvalidScope;
        const authorized = (definition.inference orelse return error.Forbidden).stringValue;
        if (!std.mem.eql(u8, authorized, try std.json.Stringify.valueAlloc(a, request, .{}))) return error.Forbidden;
        const member = (try tx.get(@import("catalog.zig").Member, "memberships", member_key)) orelse return error.Forbidden;
        const membership = try member.fields.decode();
        const job = (try runs.load(tx, attempt.stage)) orelse return error.NotFound;
        const now = std.time.timestamp();
        if (membership.state != .approved or (membership.expires_at != null and membership.expires_at.? <= now)) return error.Forbidden;
        try job.requireWorker(worker, attempt.fence, now);
        const required_stage: @import("../worker/jobs.zig").Stage = if (request.task == .solution) .solution else .extract;
        if (job.input.stage != required_stage) return error.InvalidScope;
        if (required_stage == .solution) {
            const serialized = (definition.solution_request orelse return error.Forbidden).stringValue;
            const solution = try std.json.parseFromSliceLeaky(@import("../solutions/request.zig").Request, a, serialized, .{});
            const bound = try (try solution.input()).key();
            if (!std.mem.eql(u8, &bound, &attempt.stage)) return error.InvalidScope;
            try runs.authorizeScope(tx, user, solution);
        }
        const record = Record{ .attempt = attempt, .window = self.window, .user = user, .document = job.input.document, .model = quote.model.id, .region = quote.model.region, .rates = quote.model.rates, .maximum = quote.maximum, .escalation = quote.model.family == .helium };
        try self.post(&tx, id, record);
        return quote.maximum;
    }

    /// Missing usage is deliberately a no-op. Known overages are accounted
    /// in full, preventing new reservations against exhausted accounts.
    pub fn reconcile(self: Ledger, a: Allocator, attempt: Attempt, usage: ?models.Usage) !void {
        const actual = usage orelse return;
        const id = try attempt.id(a);
        var tx = try self.db.begin(a);
        defer tx.abort();
        const doc = try tx.get(Stored, "inference_reservations", id) orelse return error.NotFound;
        var record = try std.json.parseFromSliceLeaky(Record, a, doc.fields.record.stringValue, .{});
        if (!std.meta.eql(attempt, record.attempt) or record.maximum == 0) return error.InvalidReservation;
        if (record.actual) |previous| {
            if (!std.meta.eql(previous, actual)) return error.UsageConflict;
            return;
        }
        record.actual = actual;
        try self.post(&tx, id, record);
    }

    fn post(self: Ledger, tx: *fs.Transaction, id: []const u8, record: Record) !void {
        const a = tx.arena;
        const keys = try record.accounts(a);
        var updates: [5]Write = undefined;
        for (keys, 0..) |key, i| {
            const doc = try tx.get(Account, "inference_budgets", key) orelse return error.BudgetUnavailable;
            var held = try doc.fields.held.as(u63);
            var spent = try doc.fields.spent.as(u63);
            const maximum = std.math.cast(u63, record.maximum) orelse return error.Overflow;
            if (record.actual) |usage| {
                held = try std.math.sub(u63, held, maximum);
                const cost = std.math.cast(u63, try record.rates.cost(usage)) orelse return error.Overflow;
                spent = try std.math.add(u63, spent, cost);
            } else {
                var limit = try doc.fields.limit.as(u63);
                if (i == 3) limit = @intCast(@min(limit, self.escalation.global_limit));
                if (i == 4) limit = @intCast(@min(limit, self.escalation.job_limit));
                if (maximum > (limit -| spent) -| held) return error.BudgetExhausted;
                held += maximum;
            }
            updates[i] = .{ .update = .{ .name = doc.name, .fields = .{ .limit = doc.fields.limit, .held = try fs.Integer.from(a, held), .spent = try fs.Integer.from(a, spent) } } };
        }
        const update = .{ .update = .{ .name = try self.db.name(a, "inference_reservations", id), .fields = Stored{ .record = fs.text(try std.json.Stringify.valueAlloc(a, record, .{})) } } };
        if (record.escalation) try tx.commit(.{ updates[0], updates[1], updates[2], updates[3], updates[4], update }) else try tx.commit(.{ updates[0], updates[1], updates[2], update });
    }
};
