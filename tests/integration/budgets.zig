const std = @import("std");
const backend = @import("backend");
const fs = backend.firestore;
const t = std.testing;
const Fixture = struct {
    const Fields = struct { limit: fs.Integer, held: fs.Integer, spent: fs.Integer };
    const Update = struct { update: struct { name: []const u8, fields: Fields } };
    const Saved = struct { update: struct { name: []const u8, fields: struct { record: fs.Text } } };
    saved: ?Saved = null,
    job: backend.jobs.Job = undefined,
    approved_request: []const u8 = "",
    approved: bool = true,
    revoked: bool = false,
    accounts: [5]?Update = .{null} ** 5,
    count: usize = 3,
    restricted: ?usize = null,
    conflict: bool = false,
    commits: usize = 0,

    fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
        const self: *Fixture = @ptrCast(@alignCast(ctx));
        try t.expectEqual(.firestore, r.service);
        const prefix = "/v1/projects/quill/databases/(default)/documents";
        try t.expect(std.mem.startsWith(u8, r.path, prefix));
        const op = r.path[prefix.len..];
        if (std.mem.eql(u8, op, ":beginTransaction")) return .{ .status = 200, .body = "{\"transaction\":\"test\"}" };
        if (std.mem.eql(u8, op, ":rollback")) return .{ .status = 200, .body = "{}" };
        if (std.mem.eql(u8, op, ":commit")) {
            if (self.conflict) return .{ .status = 409, .body = "{}" };
            const data = try std.json.parseFromSliceLeaky(struct { transaction: []const u8, writes: []std.json.Value }, a, r.body.?, .{});
            try t.expectEqualStrings("test", data.transaction);
            try t.expectEqual(self.count + 1, data.writes.len);
            for (data.writes[0..self.count], 0..) |item, i| self.accounts[i] = try std.json.parseFromValueLeaky(Update, a, item, .{});
            self.saved = try std.json.parseFromValueLeaky(Saved, a, data.writes[self.count], .{});
            self.commits += 1;
            return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
        }
        const suffix = "?transaction=test";
        try t.expect(std.mem.endsWith(u8, op, suffix));
        const name = r.path[4 .. r.path.len - suffix.len];
        if (std.mem.startsWith(u8, op, "/ingestion_runs/")) return reply(a, name, .{ .approved = fs.flag(self.approved), .input = fs.text(try std.json.Stringify.valueAlloc(a, self.job.input, .{})), .max_attempts = try fs.Integer.from(a, 2), .billing_member = fs.text("1" ** 64), .inference = fs.text(self.approved_request) });
        if (std.mem.startsWith(u8, op, "/memberships/")) return reply(a, name, .{ .state = fs.text(if (self.revoked) "revoked" else "approved") });
        if (std.mem.startsWith(u8, op, "/region_jobs/")) return reply(a, name, .{ .record = fs.text(try std.json.Stringify.valueAlloc(a, self.job, .{})) });
        if (std.mem.startsWith(u8, op, "/inference_reservations/")) {
            const saved = self.saved orelse return .{ .status = 404, .body = "" };
            if (!std.mem.eql(u8, name, saved.update.name)) return .{ .status = 404, .body = "" };
            return reply(a, name, saved.update.fields);
        }
        const scopes = [_][]const u8{ "global_", "user_", "document_", "helium_", "job_" };
        for (scopes, 0..) |scope, i| {
            if (!std.mem.startsWith(u8, std.fs.path.basename(name), scope)) continue;
            if (self.accounts[i]) |account| {
                try t.expectEqualStrings(account.update.name, name);
                return reply(a, name, account.update.fields);
            }
            return reply(a, name, Fields{ .limit = try fs.Integer.from(a, if (self.restricted == i) @as(u64, 29) else 50), .held = try fs.Integer.from(a, 0), .spent = try fs.Integer.from(a, 0) });
        }
        return error.UnexpectedRequest;
    }
    fn reply(a: std.mem.Allocator, name: []const u8, fields: anytype) !backend.google.Reply {
        return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{ .name = name, .fields = fields, .updateTime = "v1" }, .{}) };
    }
};

test "reserve once per fence, hold unknown outcomes and charge actual usage once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    for ([_]bool{ false, true }) |helium| {
        var mock = Fixture{ .count = if (helium) 5 else 3 };
        const model = backend.models.Model{ .id = if (helium) "helium-test" else "gemini-test-flash-001", .family = if (helium) .helium else .flash, .lifecycle = .active, .region = "test", .evaluated = .initOne(.math), .vision = false, .batch = false, .max_input = 100, .max_output = 20, .rates = .{ .input = 1, .output = 2 } };
        const ledger = backend.budgets.Ledger{ .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = Fixture.send } }, .window = 1, .registry = &.{model}, .escalation = .{ .enabled = true, .global_limit = 50, .job_limit = 50 } };
        const request = backend.models.Request{ .id = model.id, .region = model.region, .task = .math, .ceiling = .{ .input = 10, .output = 10 }, .exceptional_failure = helium };
        var revision = doc;
        revision[15] = 2;
        mock.job = .{ .input = .{ .document = doc, .revision = revision, .stage = .extract, .source = .{1} ** 32, .region = .{2} ** 32, .configuration = .{3} ** 32, .parser_versions = "test", .schema_version = 1, .model_policy = "fixture" }, .max_attempts = 2 };
        try mock.job.apply(.{ .claim = .{ .worker = doc, .seconds = 90 } }, std.time.timestamp());
        mock.approved_request = try std.json.Stringify.valueAlloc(a, request, .{});
        const attempt = backend.budgets.Attempt{ .stage = try mock.job.input.key(), .fence = 1 };
        mock.approved = false;
        try t.expectError(error.Forbidden, ledger.reserve(a, attempt, doc, request));
        mock.approved = true;
        mock.revoked = true;
        try t.expectError(error.Forbidden, ledger.reserve(a, attempt, doc, request));
        mock.revoked = false;
        try t.expectError(error.StaleLease, ledger.reserve(a, attempt, revision, request));
        var changed = request;
        changed.ceiling.input = 9;
        try t.expectError(error.Forbidden, ledger.reserve(a, attempt, doc, changed));
        for (0..mock.count) |i| {
            mock.restricted = i;
            try t.expectError(error.BudgetExhausted, ledger.reserve(a, attempt, doc, request));
        }
        mock.restricted = null;
        mock.conflict = true;
        try t.expectError(error.Conflict, ledger.reserve(a, attempt, doc, request));
        try t.expectEqual(0, mock.commits);
        mock.conflict = false;
        try t.expectEqual(30, try ledger.reserve(a, attempt, doc, request));
        try t.expectError(error.AlreadyReserved, ledger.reserve(a, attempt, doc, request));
        try ledger.reconcile(a, attempt, null);
        mock.job.fence = 2;
        mock.job.lease.?.fence = 2;
        try t.expectError(error.BudgetExhausted, ledger.reserve(a, .{ .stage = attempt.stage, .fence = 2 }, doc, request));
        for (mock.accounts[0..mock.count]) |account| try t.expectEqual(30, try account.?.update.fields.held.as(u64));
        for (0..2) |_| try ledger.reconcile(a, attempt, .{ .input = 10, .output = 2 });
        try t.expectError(error.UsageConflict, ledger.reconcile(a, attempt, .{ .input = 9, .output = 2 }));
        try t.expectEqual(2, mock.commits);
        for (mock.accounts[0..mock.count]) |account| {
            try t.expectEqual(0, try account.?.update.fields.held.as(u64));
            try t.expectEqual(14, try account.?.update.fields.spent.as(u64));
        }
    }
}
