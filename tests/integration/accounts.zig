const std = @import("std");
const t = std.testing;
const backend = @import("backend");
const fs = backend.firestore;

const Fixture = struct {
    admin: bool = false,
    revoked: bool = false,
    uid: ?[]const u8 = null,
    link: ?[]const u8 = null,
    commits: u32 = 0,
    fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
        const self: *Fixture = @ptrCast(@alignCast(ctx));
        if (r.service == .identity) return .{ .status = 200, .body = "{\"users\":[{\"localId\":\"student\"}]}" };
        try t.expectEqual(.firestore, r.service);
        const prefix = "/v1/projects/quill/databases/(default)/documents";
        try t.expect(std.mem.startsWith(u8, r.path, prefix));
        const op = r.path[prefix.len..];
        if (std.mem.eql(u8, op, ":beginTransaction")) return .{ .status = 200, .body = "{\"transaction\":\"test\"}" };
        if (std.mem.eql(u8, op, ":rollback")) return .{ .status = 200, .body = "{}" };
        if (std.mem.eql(u8, op, ":commit")) {
            try t.expect(std.mem.indexOf(u8, r.body.?, "student") == null);
            const value = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
            const writes = value.object.get("writes").?.array.items;
            if (writes.len == 2) {
                const record = writes[0].object;
                try t.expectEqualStrings("v1", record.get("currentDocument").?.object.get("updateTime").?.string);
                try t.expectEqual(4, record.get("updateMask").?.object.get("fieldPaths").?.array.items.len);
                const fields = record.get("update").?.object.get("fields").?.object;
                try t.expectEqualStrings("revoked", fields.get("state").?.object.get("stringValue").?.string);
                for ([_][]const u8{ "administrator", "operator", "moderator" }) |role| try t.expect(!fields.get(role).?.object.get("booleanValue").?.bool);
                try t.expect(!writes[1].object.get("currentDocument").?.object.get("exists").?.bool);
                try t.expectEqualStrings("membership_ended", writes[1].object.get("update").?.object.get("fields").?.object.get("reason").?.object.get("stringValue").?.string);
                self.revoked = true;
                self.commits += 1;
                return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
            }
            try t.expectEqual(3, writes.len);
            for (writes) |item| try t.expect(!item.object.get("currentDocument").?.object.get("exists").?.bool);
            const link = writes[0].object.get("update").?.object;
            self.link = link.get("name").?.string;
            self.uid = link.get("fields").?.object.get("user_id").?.object.get("stringValue").?.string;
            const member = writes[1].object.get("update").?.object;
            try t.expect(std.mem.endsWith(u8, member.get("name").?.string, &backend.cloud_catalog.memberKey(self.uid.?)));
            const fields = member.get("fields").?.object;
            for ([_][]const u8{ "administrator", "operator", "moderator" }) |role| try t.expect(!fields.get(role).?.object.get("booleanValue").?.bool);
            try t.expect(std.mem.indexOf(u8, writes[2].object.get("update").?.object.get("name").?.string, "/membership_events/") != null);
            self.commits += 1;
            return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
        }
        const end = std.mem.indexOfScalar(u8, r.path, '?') orelse r.path.len;
        const name = r.path[4..end];
        if (std.mem.startsWith(u8, op, "/identity_links/")) {
            if (self.link == null or !std.mem.eql(u8, self.link.?, name)) return .{ .status = 404, .body = "" };
            return reply(a, name, .{ .user_id = fs.text(self.uid.?) });
        }
        if (std.mem.startsWith(u8, op, "/memberships/")) {
            if (std.mem.endsWith(u8, name, &backend.cloud_catalog.memberKey("admin"))) return reply(a, name, .{ .state = fs.text("approved"), .administrator = fs.flag(self.admin) });
            try t.expect(std.mem.endsWith(u8, name, &backend.cloud_catalog.memberKey(self.uid.?)));
            return reply(a, name, .{ .state = fs.text(if (self.revoked) "revoked" else "approved") });
        }
        return error.UnexpectedRequest;
    }
    fn reply(a: std.mem.Allocator, name: []const u8, fields: anytype) !backend.google.Reply {
        return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{ .name = name, .fields = fields, .updateTime = "v1" }, .{}) };
    }
};

test "administrative membership binds one internal identity, never restores revocation on retry" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mock = Fixture{};
    const transport = backend.google.Transport{ .context = &mock, .send = Fixture.send };
    var access = backend.cloud_catalog.Access{ .db = .{ .project = "quill", .transport = transport }, .identity = .{ .project = "quill", .api_key = "test", .transport = transport } };
    const api = access.accountsApi();
    const auth = access.authority();
    const now = std.time.timestamp();
    const claims = try std.json.Stringify.valueAlloc(a, .{ .sub = "student", .aud = "quill", .iss = "https://securetoken.google.com/quill", .exp = now + 3600, .iat = now, .auth_time = now, .firebase = .{ .sign_in_provider = "google.com" } }, .{});
    var encoded: [512]u8 = undefined;
    const token = try std.mem.concat(a, u8, &.{ "Bearer header.", std.base64.url_safe_no_pad.Encoder.encode(&encoded, claims), ".signature" });
    try t.expectError(error.Forbidden, auth.authenticate(a, token, now));
    const approval = backend.accounts.Approval{ .subject = "student", .confirmed = true };
    try t.expectError(error.Forbidden, api.approve(api.context, a, "admin", approval));
    mock.admin = true;
    try t.expectError(error.BadRequest, api.approve(api.context, a, "admin", .{ .subject = "student", .confirmed = false }));
    const uid = try api.approve(api.context, a, "admin", approval);
    try t.expectEqual(32, uid.len);
    try t.expectEqualStrings(uid, try api.approve(api.context, a, "admin", approval));
    const principal = try auth.authenticate(a, token, now);
    try t.expectEqualStrings(uid, principal.uid);
    try t.expect(!principal.membership.administrator);
    const revocation = backend.accounts.Revocation{ .user_id = uid, .reason = .membership_ended };
    mock.admin = false;
    try t.expectError(error.Forbidden, api.revoke(api.context, a, "admin", revocation));
    mock.admin = true;
    try api.revoke(api.context, a, "admin", revocation);
    try api.revoke(api.context, a, "admin", revocation);
    try t.expectError(error.Forbidden, auth.authenticate(a, token, now));
    try t.expectError(error.Conflict, api.approve(api.context, a, "admin", approval));
    try t.expectEqual(2, mock.commits);
    mock.uid = "invalid";
    try t.expectError(error.InvalidMembership, auth.authenticate(a, token, now));
}

test "administrator appointment is subject scoped, versioned and revocable across retries" {
    const Roles = struct {
        base: Fixture,
        role: ?[]const u8 = null,
        events: std.StringHashMapUnmanaged([]const u8) = .empty,
        fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const name = r.path[4 .. std.mem.indexOfScalar(u8, r.path, '?') orelse r.path.len];
            if (std.mem.endsWith(u8, r.path, ":commit")) {
                const body = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
                const writes = body.object.get("writes").?.array.items;
                try t.expectEqual(2, writes.len);
                const guard = writes[0].object.get("currentDocument").?.object;
                if (self.role == null) {
                    try t.expect(!guard.get("exists").?.bool);
                } else {
                    try t.expectEqualStrings("v1", guard.get("updateTime").?.string);
                }
                try t.expect(!writes[1].object.get("currentDocument").?.object.get("exists").?.bool);
                const update = writes[0].object.get("update").?.object;
                const path = update.get("name").?.string;
                try t.expect(std.mem.endsWith(u8, path, &backend.cloud_catalog.memberKey(self.base.uid.?)));
                const event = writes[1].object.get("update").?.object;
                const key = event.get("name").?.string;
                try t.expect(std.mem.endsWith(u8, key, update.get("fields").?.object.get("event").?.object.get("stringValue").?.string));
                try t.expect(!self.events.contains(key));
                try self.events.put(a, key, (try Fixture.reply(a, key, event.get("fields").?)).body);
                self.role = (try Fixture.reply(a, path, update.get("fields").?)).body;
                return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
            }
            if (std.mem.indexOf(u8, name, "/reviewer_events/") != null) {
                const body = self.events.get(name) orelse return .{ .status = 404, .body = "" };
                return .{ .status = 200, .body = body };
            }
            if (std.mem.indexOf(u8, name, "/reviewer_appointments/") != null) {
                const body = self.role orelse return .{ .status = 404, .body = "" };
                return .{ .status = 200, .body = body };
            }
            return Fixture.send(&self.base, a, r);
        }
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const target = "01900000000070008000000000000003";
    var mock = Roles{ .base = .{ .uid = target } };
    const transport = backend.google.Transport{ .context = &mock, .send = Roles.send };
    var access = backend.cloud_catalog.Access{ .db = .{ .project = "quill", .transport = transport }, .identity = .{ .project = "quill", .api_key = "test", .transport = transport } };
    const api = access.accountsApi();
    const grant = backend.accounts.Reviewer{ .user_id = target, .subject = "01900000000070008000000000000001", .event = "01900000000070008000000000000002", .previous = null, .expires_ms = std.time.milliTimestamp() + 60000, .reason = "Curriculum review" };
    try t.expectError(error.Forbidden, api.reviewer(api.context, a, "admin", grant));
    mock.base.admin = true;
    try t.expectError(error.Forbidden, api.reviewer(api.context, a, target, grant));
    mock.base.revoked = true;
    try t.expectError(error.Forbidden, api.reviewer(api.context, a, "admin", grant));
    mock.base.revoked = false;
    var expired = grant;
    expired.expires_ms = 1;
    try t.expectError(error.BadRequest, api.reviewer(api.context, a, "admin", expired));
    try api.reviewer(api.context, a, "admin", grant);
    try api.reviewer(api.context, a, "admin", grant);
    try t.expectEqual(1, mock.events.count());
    var removal = grant;
    removal.expires_ms = null;
    try t.expectError(error.Conflict, api.reviewer(api.context, a, "admin", removal));
    removal.event = "01900000000070008000000000000004";
    try t.expectError(error.Conflict, api.reviewer(api.context, a, "admin", removal));
    removal.previous = grant.event;
    try api.reviewer(api.context, a, "admin", removal);
    try api.reviewer(api.context, a, "admin", grant);
    try t.expectEqual(2, mock.events.count());
    const role = try std.json.parseFromSliceLeaky(std.json.Value, a, mock.role.?, .{});
    try t.expect(role.object.get("fields").?.object.get("revoked").?.object.get("booleanValue").?.bool);
}
