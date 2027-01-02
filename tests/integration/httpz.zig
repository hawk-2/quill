const std = @import("std");
const httpz = @import("httpz");

test "create and release an httpz server without listening" {
    var server = try httpz.Server(void).init(std.testing.allocator, .{ .address = .localhost(0) }, {});
    defer server.deinit();
    _ = try server.router(.{});
}

fn echo(req: *httpz.Request, res: *httpz.Response) !void {
    const query = try req.query();
    res.body = query.get("value") orelse return error.MissingValue;
}

test "concurrent loopback connections preserve request-local query data" {
    // Zig 0.15.2 can panic unwinding allocator traces through the libc thread entry.
    var debug: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.testing.expect(debug.deinit() == .ok) catch @panic("httpz leaked memory");
    var server = try httpz.Server(void).init(debug.allocator(), .{
        .address = .localhost(0),
        .workers = .{ .count = 2, .min_conn = 2, .max_conn = 16 },
        .thread_pool = .{ .count = 2, .backlog = 16 },
    }, {});
    defer server.deinit();
    var router = try server.router(.{});
    router.get("/echo", echo, .{});
    const listener = try server.listenInNewThread();
    defer {
        server.stop();
        listener.join();
    }
    // The pinned httpz release does not expose a bound-port getter.
    var address: std.net.Address = undefined;
    var len: std.posix.socklen_t = @sizeOf(std.net.Address);
    try std.posix.getsockname(server._listener orelse return error.ListenFailed, &address.any, &len);
    const values = [_][]const u8{ "chapter", "verse", "page", "problem", "asset", "node", "section", "passage" };
    var clients: [values.len]std.net.Stream = undefined;
    var opened: usize = 0;
    defer for (clients[0..opened]) |client| client.close();
    for (&clients, values) |*client, value| {
        client.* = try std.net.tcpConnectToAddress(address);
        opened += 1;
        const timeout = std.posix.timeval{ .sec = 5, .usec = 0 };
        try std.posix.setsockopt(client.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&timeout));
        var request: [160]u8 = undefined;
        try client.writeAll(try std.fmt.bufPrint(&request, "GET /echo?value={s} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", .{value}));
    }
    for (clients, values) |client, value| {
        var response: [1024]u8 = undefined;
        var used: usize = 0;
        while (used < response.len) {
            const n = try client.read(response[used..]);
            if (n == 0) break;
            used += n;
            const start = std.mem.indexOf(u8, response[0..used], "\r\n\r\n") orelse continue;
            if (used >= start + 4 + value.len) break;
        }
        try std.testing.expect(std.mem.startsWith(u8, response[0..used], "HTTP/1.1 200 "));
        const start = std.mem.indexOf(u8, response[0..used], "\r\n\r\n") orelse return error.MissingHeaders;
        try std.testing.expectEqualStrings(value, response[start + 4 .. used]);
    }
}

const backend = @import("backend");
const Fixture = struct {
    withdraw_on_read: ?*bool = null,
    region_data: ?[]const u8 = null,
    book: std.atomic.Value(bool) = .init(false),
    revoked: std.atomic.Value(bool) = .init(false),
    stale: std.atomic.Value(bool) = .init(false),
    reads: std.atomic.Value(usize) = .init(0),

    fn get(ctx: *anyopaque) *Fixture {
        return @ptrCast(@alignCast(ctx));
    }
    fn verify(_: *anyopaque, _: std.mem.Allocator, token: []const u8) !backend.auth.Identity {
        if (!std.mem.eql(u8, token, "fixture")) return error.Unauthorized;
        return .{ .uid = "personal-account", .provider = .google, .expires_at = std.math.maxInt(i64) };
    }
    fn membership(ctx: *anyopaque, _: std.mem.Allocator, uid: []const u8) !?backend.auth.Membership {
        if (!std.mem.eql(u8, uid, "personal-account")) return null;
        return .{ .state = if (get(ctx).revoked.load(.acquire)) .revoked else .approved };
    }
    fn list(ctx: *anyopaque, a: std.mem.Allocator, uid: []const u8, _: u8, _: ?[]const u8) !backend.catalog.Page {
        const items = try a.alloc(backend.catalog.Publication, 1);
        items[0] = (try current(ctx, a, uid, .{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 })).?;
        return .{ .items = items, .next = null };
    }
    fn current(ctx: *anyopaque, _: std.mem.Allocator, _: []const u8, id: [16]u8) !?backend.catalog.Publication {
        if (id[15] != 1) return null;
        var revision = id;
        const use_book = get(ctx).book.load(.acquire);
        revision[15] = if (use_book) 23 else 2;
        const artifact = backend.catalog.Artifact{ .bucket = "local", .object = "fixture", .generation = 9, .bytes = if (use_book) @embedFile("book").len else 8, .digest = .{1} ** 32 };
        return .{ .document = id, .revision = revision, .title = "Study", .edition = "I", .artifact = artifact, .original = artifact, .search = artifact, .state = .unreviewed, .hunter_distribution = true, .original_display = true };
    }
    fn commit(_: *anyopaque, _: []const u8, _: ?backend.catalog.Expectation, _: backend.catalog.Publication) !void {
        return error.ReadOnly;
    }
    fn read(ctx: *anyopaque, artifact: backend.catalog.Artifact, offset: u64, dst: []u8) !backend.artifacts.Store.Receipt {
        const f = get(ctx);
        _ = f.reads.fetchAdd(1, .monotonic);
        if (f.withdraw_on_read) |flag| flag.* = true;
        const data: []const u8 = f.region_data orelse if (std.mem.eql(u8, artifact.object, "prior")) @embedFile("prior_book") else if (artifact.bytes == 8) "abcdefgh" else @embedFile("book");
        @memcpy(dst, data[offset..][0..dst.len]);
        return .{ .generation = if (f.stale.load(.acquire)) 10 else artifact.generation, .offset = offset, .total = artifact.bytes, .count = dst.len };
    }
};

fn expectResponse(address: std.net.Address, path: []const u8, headers: []const u8, code: u16, needle: []const u8) !void {
    return expectRequest(address, path, headers, null, code, needle);
}
fn expectRequest(address: std.net.Address, path: []const u8, headers: []const u8, body: ?[]const u8, code: u16, needle: []const u8) !void {
    return expectMethod(address, if (body == null) "GET" else "POST", path, headers, body, code, needle);
}
fn expectMethod(address: std.net.Address, method: []const u8, path: []const u8, headers: []const u8, body: ?[]const u8, code: u16, needle: []const u8) !void {
    const client = try std.net.tcpConnectToAddress(address);
    defer client.close();
    const timeout = std.posix.timeval{ .sec = 5, .usec = 0 };
    try std.posix.setsockopt(client.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&timeout));
    var req: [1024]u8 = undefined;
    const payload = body orelse "";
    try client.writeAll(try std.fmt.bufPrint(&req, "{s} {s} HTTP/1.1\r\nHost: localhost\r\n{s}Connection: close\r\nContent-Length: {d}\r\n\r\n{s}", .{ method, path, headers, payload.len, payload }));
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        const len = try client.read(buf[n..]);
        if (len == 0) break;
        n += len;
        if (std.mem.indexOf(u8, buf[0..n], needle) != null) break;
    }
    const result = buf[0..n];
    var status: [32]u8 = undefined;
    try std.testing.expect(std.mem.startsWith(u8, result, try std.fmt.bufPrint(&status, "HTTP/1.1 {d} ", .{code})));
    try std.testing.expect(std.mem.indexOf(u8, result, needle) != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "private, no-store, no-transform") != null);
}

test "authenticated catalog and revision ranges enforce revocation and object generation" {
    var debug: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.testing.expect(debug.deinit() == .ok) catch @panic("server leak");
    var f = Fixture{};
    var app = backend.App{
        .authority = .{ .context = &f, .verify = Fixture.verify, .membership = Fixture.membership },
        .publications = .{ .context = &f, .list = Fixture.list, .current = Fixture.current, .commit = Fixture.commit },
        .objects = .{ .context = &f, .read = Fixture.read },
        .max_range = 4,
    };
    var server = try httpz.Server(*backend.App).init(debug.allocator(), .{ .address = .localhost(0), .workers = .{ .count = 1, .min_conn = 1, .max_conn = 8 }, .thread_pool = .{ .count = 2, .backlog = 8 } }, &app);
    defer server.deinit();
    try backend.App.routes(&server);
    const listener = try server.listenInNewThread();
    defer {
        server.stop();
        listener.join();
    }
    var address: std.net.Address = undefined;
    var len: std.posix.socklen_t = @sizeOf(std.net.Address);
    try std.posix.getsockname(server._listener orelse return error.ListenFailed, &address.any, &len);
    const document = "/v1/documents/01900000000070008000000000000001";
    const path = document ++ "/revisions/01900000000070008000000000000002/content";
    const auth = "Authorization: Bearer fixture\r\n";
    const range = auth ++ "Range: bytes=2-5\r\n";
    try expectResponse(address, document, "", 401, "Unauthorized");
    try expectRequest(address, "/v1/reviewer-appointments", auth, "{}", 403, "Forbidden");
    try expectResponse(address, "/v1/documents?limit=1", auth, 200, "\"title\":\"Study\"");
    try expectResponse(address, "/v1/documents?limit=26", auth, 400, "BadRequest");
    try expectResponse(address, document, auth, 200, "\"requires_original\":true");
    try expectResponse(address, path, range, 206, "\r\n\r\ncdef");
    try expectResponse(address, path, auth ++ "Range: bytes=0-6\r\n", 416, "BadRange");
    try expectResponse(address, path, range ++ "If-Match: \"old\"\r\n", 412, "SourceChanged");
    f.stale.store(true, .release);
    try expectResponse(address, path, range, 412, "SourceChanged");
    f.revoked.store(true, .release);
    try expectResponse(address, path, range, 403, "Forbidden");
    try std.testing.expectEqual(2, f.reads.load(.monotonic));
    f.book.store(true, .release);
    f.revoked.store(false, .release);
    f.stale.store(false, .release);
    const search = document ++ "/revisions/01900000000070008000000000000017/search";
    try expectRequest(address, search, auth, "{\"query\":\"page 7 problem 1\",\"namespace\":\"body\"}", 200, "\"node\":\"01900000000070008000000000000006\"");
    try expectRequest(address, search, auth, "{\"query\":\"page 7\"}", 400, "BadRequest");
}

const MockGcs = struct {
    version: []const u8 = "9007199254740993",
    fn send(ctx: *anyopaque, _: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
        const self: *MockGcs = @ptrCast(@alignCast(ctx));
        try std.testing.expectEqual(.storage, r.service);
        if (r.method == .POST) {
            try std.testing.expectEqualStrings("/upload/storage/v1/b/private/o?uploadType=media&ifGenerationMatch=0&name=a%2Fb%20c", r.path);
            try std.testing.expectEqualStrings("test", r.body.?);
            const data =
                \\{"bucket":"private","name":"a/b c","generation":"9007199254740993","size":"4"}
            ;
            return .{ .status = 200, .body = data };
        }
        try std.testing.expectEqualStrings("/storage/v1/b/private/o/a%2Fb%20c?alt=media&generation=9007199254740993&ifGenerationMatch=9007199254740993", r.path);
        try std.testing.expectEqualStrings("bytes=1-2", r.range.?);
        return .{ .status = 206, .body = "es", .range = "bytes 1-2/4", .generation = self.version };
    }
    fn noToken(_: *anyopaque, _: std.mem.Allocator) ![]const u8 {
        return error.NoCredential;
    }
};

test "GCS REST preconditions and generation checks preserve u64 precision" {
    const a = std.testing.allocator;
    var fixture = MockGcs{};
    var adapter = backend.Gcs{ .allocator = a, .bucket = "private", .transport = .{ .context = &fixture, .send = MockGcs.send } };
    const artifact = try adapter.create("a/b c", "test");
    const store = adapter.store();
    var dst: [2]u8 = undefined;
    try store.range(artifact, 1, &dst);
    try std.testing.expectEqualStrings("es", &dst);
    fixture.version = "9007199254740994";
    try std.testing.expectError(error.SourceChanged, store.range(artifact, 1, &dst));
    try std.testing.expectError(error.BadRange, store.range(artifact, 3, &dst));
    var http = std.http.Client{ .allocator = a };
    defer http.deinit();
    var client = backend.google.Client{ .http = &http, .credentials = &fixture, .accessToken = MockGcs.noToken };
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try std.testing.expectError(error.NoCredential, client.transport().call(arena.allocator(), .{ .method = .GET, .service = .storage, .path = "/", .limit = 512 }));
}

test "Identity Platform checks issuer, expiry, provider and revocation without email policy" {
    const TestLookup = struct {
        response: []const u8,
        status: u16 = 200,
        fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            try std.testing.expectEqual(.identity, r.service);
            try std.testing.expectEqualStrings("/v1/accounts:lookup?key=fixture", r.path);
            const payload = try std.json.parseFromSliceLeaky(struct { idToken: []const u8 }, a, r.body.?, .{});
            try std.testing.expect(std.mem.startsWith(u8, payload.idToken, "header."));
            return .{ .status = self.status, .body = self.response };
        }
    };
    const response =
        \\{"users":[{"localId":"student","validSince":"10"}]}
    ;
    var backend_mock = TestLookup{ .response = response };
    var provider = backend.IdentityPlatform{ .project = "quill", .api_key = "fixture", .transport = .{ .context = &backend_mock, .send = TestLookup.send } };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const claims =
        \\{"sub":"student","aud":"quill","iss":"https://securetoken.google.com/quill","exp":30,"iat":12,"auth_time":10,"firebase":{"sign_in_provider":"google.com"}}
    ;
    var encoded: [512]u8 = undefined;
    const token = try std.mem.concat(a, u8, &.{ "header.", std.base64.url_safe_no_pad.Encoder.encode(&encoded, claims), ".signature" });
    try std.testing.expectEqualStrings("student", (try provider.verify(a, token, 20)).uid);
    try std.testing.expectError(error.Unauthorized, provider.verify(a, token, 30));
    provider.project = "another";
    try std.testing.expectError(error.Unauthorized, provider.verify(a, token, 20));
    provider.project = "quill";
    backend_mock.response =
        \\{"users":[{"localId":"student","validSince":"11"}]}
    ;
    try std.testing.expectError(error.Unauthorized, provider.verify(a, token, 20));
    backend_mock.status = 400;
    try std.testing.expectError(error.Unauthorized, provider.verify(a, token, 20));
}

const FirestoreFixture = struct {
    const fs = backend.firestore;
    candidate: backend.catalog.Publication,
    revoked: bool = false,
    in_class: bool = false,
    withdrawn: bool = false,
    active: bool = false,
    aborted: usize = 0,
    commits: usize = 0,
    definition: ?backend.jobs.Input = null,
    previous: ?backend.jobs.Input = null,
    validation_plan: ?[]const u8 = null,
    durable: ?std.mem.Allocator = null,
    job: ?[]const u8 = null,

    fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
        const self: *FirestoreFixture = @ptrCast(@alignCast(ctx));
        try std.testing.expectEqual(.firestore, r.service);
        const prefix = "/v1/projects/quill/databases/(default)/documents";
        try std.testing.expect(std.mem.startsWith(u8, r.path, prefix));
        const op = r.path[prefix.len..];
        if (std.mem.eql(u8, op, ":runQuery")) {
            const query = (try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{})).object.get("structuredQuery").?.object;
            const filters = query.get("where").?.object.get("compositeFilter").?.object.get("filters").?.array.items;
            try std.testing.expectEqual(2, filters.len);
            try std.testing.expectEqualStrings("lease_expires", filters[0].object.get("fieldFilter").?.object.get("field").?.object.get("fieldPath").?.string);
            try std.testing.expectEqualStrings("0", filters[0].object.get("fieldFilter").?.object.get("value").?.object.get("integerValue").?.string);
            try std.testing.expectEqualStrings("LESS_THAN_OR_EQUAL", filters[1].object.get("fieldFilter").?.object.get("op").?.string);
            const name = try std.fmt.allocPrint(a, "{s}/region_jobs/{s}", .{ prefix[4..], std.fmt.bytesToHex(try self.definition.?.key(), .lower) });
            return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{.{ .document = .{ .name = name } }}, .{}) };
        }
        if (std.mem.eql(u8, op, ":beginTransaction")) {
            try std.testing.expectEqualStrings("{\"options\":{\"readWrite\":{}}}", r.body.?);
            return .{ .status = 200, .body = "{\"transaction\":\"a+/=\"}" };
        }
        if (std.mem.eql(u8, op, ":rollback")) {
            self.aborted += 1;
            return .{ .status = 200, .body = "{}" };
        }
        if (std.mem.eql(u8, op, ":commit")) {
            const value = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
            try std.testing.expectEqualStrings("a+/=", value.object.get("transaction").?.string);
            const writes = value.object.get("writes").?.array.items;
            if (self.definition != null) {
                try std.testing.expectEqual(1, writes.len);
                const update = writes[0].object.get("update").?.object;
                try std.testing.expect(std.mem.indexOf(u8, update.get("name").?.string, "/region_jobs/") != null);
                const fields = update.get("fields").?.object;
                self.job = fields.get("record").?.object.get("stringValue").?.string;
                if (self.durable) |allocator| self.job = try allocator.dupe(u8, self.job.?);
                self.commits += 1;
                return .{ .status = 200, .body = "{\"commitTime\":\"2026-01-01T00:00:00Z\"}" };
            }
            try std.testing.expectEqual(2, writes.len);
            try std.testing.expect(std.mem.indexOf(u8, r.body.?, "publication_events/") != null);
            try std.testing.expect(!writes[1].object.get("currentDocument").?.object.get("exists").?.bool);
            self.active = true;
            self.commits += 1;
            return .{ .status = 200, .body = "{\"commitTime\":\"2026-01-01T00:00:00Z\"}" };
        }
        const end = std.mem.indexOfScalar(u8, r.path, '?') orelse r.path.len;
        if (end != r.path.len) try std.testing.expectEqualStrings("?transaction=a%2B%2F%3D", r.path[end..]);
        const name = r.path[4..end];
        if (std.mem.startsWith(u8, op, "/region_jobs/")) {
            const record = self.job orelse return .{ .status = 404, .body = "" };
            return reply(a, name, .{ .record = fs.text(record) });
        }
        if (std.mem.startsWith(u8, op, "/ingestion_runs/")) {
            if (self.previous) |prior| {
                if (std.mem.endsWith(u8, name, &std.fmt.bytesToHex(try prior.key(), .lower))) return reply(a, name, .{ .approved = fs.flag(true), .input = fs.text(try std.json.Stringify.valueAlloc(a, prior, .{})), .max_attempts = try fs.Integer.from(a, 2) });
            }
            const input = try std.json.Stringify.valueAlloc(a, self.definition.?, .{});
            if (self.validation_plan) |plan| return reply(a, name, .{ .approved = fs.flag(!self.withdrawn), .input = fs.text(input), .max_attempts = try fs.Integer.from(a, 2), .validation_plan = fs.text(plan) });
            return reply(a, name, .{ .approved = fs.flag(!self.withdrawn), .input = fs.text(input), .max_attempts = try fs.Integer.from(a, 2) });
        }
        if (std.mem.startsWith(u8, op, "/class_memberships/")) return reply(a, name, .{ .state = fs.text(if (self.in_class) "approved" else "revoked") });
        if (std.mem.startsWith(u8, op, "/memberships/")) {
            return reply(a, name, .{ .state = fs.text(if (self.revoked) "revoked" else "approved"), .operator = fs.flag(true) });
        }
        if (std.mem.startsWith(u8, op, "/documents/")) {
            if (!self.active) return .{ .status = 404, .body = "" };
            return reply(a, name, .{ .revision = fs.text(&std.fmt.bytesToHex(self.candidate.revision, .lower)), .search = fs.text(&std.fmt.bytesToHex(self.candidate.search.digest, .lower)) });
        }
        if (std.mem.startsWith(u8, op, "/publication_generations/")) {
            const payload = try std.json.Stringify.valueAlloc(a, self.candidate, .{});
            return reply(a, name, .{ .validated = fs.flag(true), .withdrawn = fs.flag(self.withdrawn), .publication = fs.text(payload) });
        }
        return error.UnexpectedRequest;
    }
    fn reply(a: std.mem.Allocator, name: []const u8, fields: anytype) !backend.google.Reply {
        return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{ .name = name, .fields = fields, .updateTime = "v1" }, .{}) };
    }
};

test "Firestore publication checks roles and generation, commits audit and retries safely" {
    const a = std.testing.allocator;
    var fixture = Fixture{};
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "author", doc)).?;
    var backend_mock = FirestoreFixture{ .candidate = candidate };
    const db = backend.firestore.Firestore{ .project = "quill", .transport = .{ .context = &backend_mock, .send = FirestoreFixture.send } };
    var adapter = backend.cloud_catalog.Publications{ .allocator = a, .db = db };
    const catalog = adapter.catalogApi();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const temp = arena.allocator();
    var access = backend.cloud_catalog.Access{ .db = db, .identity = .{ .project = "quill", .api_key = "test", .transport = db.transport } };
    const authority = access.authority();
    try std.testing.expect((try authority.membership(authority.context, temp, "author")).?.operator);
    try std.testing.expectError(error.Conflict, catalog.commit(catalog.context, "author", .{ .revision = doc, .search = candidate.search.digest }, candidate));
    try catalog.commit(catalog.context, "author", null, candidate);
    try catalog.commit(catalog.context, "author", null, candidate);
    try std.testing.expectEqual(1, backend_mock.commits);
    const live = (try catalog.current(catalog.context, temp, "reader", doc)).?;
    try std.testing.expectEqual(candidate.revision, live.revision);
    backend_mock.revoked = true;
    try std.testing.expectError(error.Forbidden, catalog.commit(catalog.context, "author", null, candidate));
    backend_mock.withdrawn = true;
    try std.testing.expectError(error.NotFound, catalog.current(catalog.context, temp, "reader", doc));
    try std.testing.expectEqual(3, backend_mock.aborted);
}

test "stage identity, lease fencing, completion receipts and unknown inference outcomes" {
    const jobs = backend.jobs;
    const worker = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    var revision = worker;
    revision[15] = 2;
    var job = jobs.Job{ .max_attempts = 2, .input = .{
        .document = worker,
        .revision = revision,
        .source = .{1} ** 32,
        .configuration = .{2} ** 32,
        .region = .{3} ** 32,
        .stage = .preprocess,
        .parser_versions = "fixture",
        .schema_version = 1,
        .model_policy = "off",
    } };
    const key = try job.input.key();
    var other = job;
    other.input.stage = .extract;
    try std.testing.expect(!std.mem.eql(u8, &key, &try other.input.key()));
    const claim = jobs.Command{ .claim = .{ .worker = worker, .seconds = 10 } };
    try job.apply(claim, 1);
    const old = job.lease.?;
    try std.testing.expectError(error.Busy, job.apply(claim, 10));
    try job.apply(claim, 11);
    try std.testing.expectError(error.StaleLease, job.apply(.{ .fail = .{ .lease = old, .reason = .transient } }, 12));
    const valid = job.lease.?;
    try job.apply(.{ .renew = .{ .lease = valid, .seconds = 60 } }, 12);
    var artifact = backend.catalog.Artifact{ .bucket = "private", .object = "result", .generation = 0, .bytes = 40, .digest = .{4} ** 32 };
    try std.testing.expectError(error.InvalidArtifact, job.apply(.{ .complete = .{ .lease = valid, .receipt = artifact } }, 22));
    artifact.generation = 3;
    try job.apply(.{ .complete = .{ .lease = valid, .receipt = artifact } }, 22);
    try std.testing.expectEqual(.completed, job.state);
    try std.testing.expectError(error.Conflict, job.apply(.cancel, 23));
    try other.apply(claim, 1);
    try other.apply(claim, 11);
    try std.testing.expectEqual(.unknown_outcome, other.failure.?);
    try std.testing.expect(!other.dispatch_pending);
}

test "Firestore job creation is idempotent and stale worker writes never commit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "author", doc)).?;
    const input = backend.jobs.Input{ .document = doc, .revision = candidate.revision, .source = .{1} ** 32, .configuration = .{2} ** 32, .region = .{3} ** 32, .stage = .validate, .parser_versions = "local", .schema_version = 1, .model_policy = "off" };
    const key = try input.key();
    var mock = FirestoreFixture{ .candidate = candidate, .definition = input };
    var store = backend.JobStore{ .objects = .{ .context = &fixture, .read = Fixture.read }, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = FirestoreFixture.send } } };
    const api = store.api();
    const first = try api.perform(api.context, a, "author", key, .enqueue);
    try std.testing.expect(first.dispatch_pending);
    _ = try api.perform(api.context, a, "author", key, .enqueue);
    try std.testing.expectEqual(1, mock.commits);
    const current = try store.transition(a, key, .{ .claim = .{ .worker = doc, .seconds = 90 } });
    try std.testing.expect(!current.dispatch_pending);
    try std.testing.expectError(error.Integrity, store.transition(a, key, .{ .complete = .{ .lease = current.lease.?, .receipt = candidate.artifact } }));
    try std.testing.expectEqual(2, mock.commits);
    var receipt = candidate.artifact;
    std.crypto.hash.Blake3.hash("abcdefgh", &receipt.digest, .{});
    fixture.withdraw_on_read = &mock.withdrawn;
    try std.testing.expectError(error.Forbidden, store.transition(a, key, .{ .complete = .{ .lease = current.lease.?, .receipt = receipt } }));
    try std.testing.expect(mock.withdrawn);
    try std.testing.expectEqual(2, mock.commits);
    fixture.withdraw_on_read = null;
    mock.withdrawn = false;
    var success = mock;
    var writer = store;
    writer.db.transport.context = &success;
    const completed = try writer.transition(a, key, .{ .complete = .{ .lease = current.lease.?, .receipt = receipt } });
    try std.testing.expectEqual(.completed, completed.state);
    try std.testing.expectEqual(3, success.commits);
    const persisted = try writer.api().perform(&writer, a, "author", key, .status);
    try std.testing.expectEqualSlices(u8, &receipt.digest, &persisted.receipt.?.digest);
    const cancelled = try api.perform(api.context, a, "author", key, .cancel);
    try std.testing.expectEqual(.cancelled, cancelled.state);
    try std.testing.expectError(error.StaleLease, store.transition(a, key, .{ .complete = .{ .lease = current.lease.?, .receipt = candidate.artifact } }));
    try std.testing.expectEqual(3, mock.commits);
    mock.withdrawn = true;
    try std.testing.expectError(error.Forbidden, store.transition(a, key, .{ .claim = .{ .worker = doc, .seconds = 90 } }));
}

test "checkpoint verification hashes every pinned range including a short tail" {
    var fixture = Fixture{};
    const store = backend.artifacts.Store{ .context = &fixture, .read = Fixture.read };
    var artifact = backend.catalog.Artifact{ .bucket = "local", .object = "fixture", .generation = 9, .bytes = 8, .digest = undefined };
    std.crypto.hash.Blake3.hash("abcdefgh", &artifact.digest, .{});
    var scratch: [3]u8 = undefined;
    try std.testing.expectError(error.ArtifactLimit, store.verify(artifact, &scratch, 7));
    try store.verify(artifact, &scratch, 8);
    try std.testing.expectEqual(3, fixture.reads.load(.monotonic));
    fixture.stale.store(true, .release);
    try std.testing.expectError(error.SourceChanged, store.verify(artifact, &scratch, 8));
}

test {
    _ = @import("budgets.zig");
    _ = @import("accounts.zig");
}

test "solution request identity and Firestore coalescing respect scope, dependencies and withdrawals" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "member", doc)).?;
    var node = doc;
    node[15] = 3;
    var dep = node;
    dep[15] = 4;
    var refs = [_]backend.solutions.Reference{.{ .node = dep, .content = .{6} ** 32 }};
    var request = backend.solutions.Request{ .document = doc, .revision = candidate.revision, .problem = .{ .node = node, .content = .{5} ** 32 }, .dependencies = &refs, .policy = .{7} ** 32, .scope = .hunter };
    const input = try request.input();
    const key = try input.key();
    var mock = FirestoreFixture{ .candidate = candidate, .definition = input, .active = true };
    const store = backend.JobStore{ .objects = .{ .context = &fixture, .read = Fixture.read }, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = FirestoreFixture.send } } };
    try t.expectEqual(.queued, std.meta.activeTag(try store.solution(a, "member", request)));
    try t.expectEqual(.queued, (try store.solution(a, "peer", request)).pending);
    try t.expectEqual(1, mock.commits);
    const job = try store.transition(a, key, .{ .claim = .{ .worker = doc, .seconds = 60 } });
    var receipt = candidate.artifact;
    std.crypto.hash.Blake3.hash("abcdefgh", &receipt.digest, .{});
    _ = try store.transition(a, key, .{ .complete = .{ .lease = job.lease.?, .receipt = receipt } });
    try t.expectEqualSlices(u8, &receipt.digest, &(try store.solution(a, "peer", request)).candidate.digest);
    try t.expectEqual(3, mock.commits);
    mock.withdrawn = true;
    try t.expectError(error.NotFound, store.solution(a, "peer", request));
    mock.withdrawn = false;
    mock.revoked = true;
    try t.expectError(error.Forbidden, store.solution(a, "peer", request));
    mock.revoked = false;
    request.revision = node;
    try t.expectError(error.SourceChanged, store.solution(a, "peer", request));
    request.revision = candidate.revision;
    refs[0].content[0] += 1;
    try t.expect(!std.meta.eql(key, try (try request.input()).key()));
    refs[0].content[0] -= 1;
    request.policy[0] += 1;
    try t.expect(!std.meta.eql(key, try (try request.input()).key()));
    request.policy[0] -= 1;
    var owner: [32]u8 = undefined;
    std.crypto.hash.Blake3.hash("member", &owner, .{});
    request.scope = .{ .private = owner };
    try t.expect(!std.meta.eql(key, try (try request.input()).key()));
    try t.expectError(error.Forbidden, store.solution(a, "peer", request));
    request.scope = .{ .class = dep };
    try t.expectError(error.Forbidden, store.solution(a, "member", request));
    mock.in_class = true;
    mock.definition = try request.input();
    mock.job = null;
    try t.expectEqual(.queued, std.meta.activeTag(try store.solution(a, "member", request)));
    mock.in_class = false;
    try t.expectError(error.Forbidden, store.solution(a, "member", request));
}

test "region checkpoints keep overlap read-only and resolve source evidence" {
    const t = std.testing;
    const e = backend.extraction;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = e.Region{ .key = .{1} ** 32, .target = .{ .start = 0, .end = 2 }, .context = .{ .start = 0, .end = 3 }, .continuation = false };
    const second = e.Region{ .key = .{2} ** 32, .target = .{ .start = 2, .end = 3 }, .context = .{ .start = 0, .end = 3 }, .continuation = true };
    var cache = e.Cache{ .source = .{3} ** 32, .context = .{4} ** 32, .parser = .{5} ** 32, .schema = .{6} ** 32, .prompt = .{7} ** 32, .configuration = .{8} ** 32, .model = "fixture" };
    const id = try cache.key(first);
    cache.context[0] += 1;
    try t.expect(!std.meta.eql(id, try cache.key(first)));
    const left = try e.Checkpoint.parse(a, first,
        \\{"nodes":[{"kind":"shared_instructions","start":0,"end":1,"text":"Evaluate"},{"kind":"problem","label":"1","start":1,"end":2,"text":"2 +"}],"continues_previous":false,"continues_next":true}
    );
    var right = try e.Checkpoint.parse(a, second,
        \\{"nodes":[{"kind":"problem","label":"1","start":2,"end":3,"text":"2","references":[0]}],"continues_previous":true,"continues_next":false}
    );
    const merged = try e.merge(a, &.{ left, right }, 3);
    try t.expectEqual(3, merged.len);
    try t.expectEqual(1, merged[2].previous.?);
    try t.expectEqual(0, merged[2].references[0]);
    try t.expectError(error.NotOwned, e.Checkpoint.parse(a, second,
        \\{"nodes":[{"kind":"problem","start":1,"end":3,"text":"2 + 2"}],"continues_previous":true,"continues_next":false}
    ));
    try t.expectError(error.UnknownField, e.Checkpoint.parse(a, second,
        \\{"nodes":[{"kind":"problem","start":2,"end":3,"text":"2","url":"external"}],"continues_previous":true,"continues_next":false}
    ));
    try t.expectError(error.TranscriptionConflict, e.Checkpoint.parse(a, second,
        \\{"nodes":[{"kind":"problem","start":2,"end":3,"text":"2"},{"kind":"problem","start":2,"end":3,"text":"3"}],"continues_previous":true,"continues_next":false}
    ));
    const nested = try e.Checkpoint.parse(a, first,
        \\{"nodes":[{"kind":"problem","start":0,"end":2,"text":"2 +"},{"kind":"subproblem","start":1,"end":2,"text":"Part A","parent":0}],"continues_previous":false,"continues_next":true}
    );
    const continued = try e.merge(a, &.{ nested, right }, 3);
    try t.expectEqual(0, continued[2].previous.?);
    right.output.continues_previous = false;
    try t.expectError(error.BoundaryConflict, e.merge(a, &.{ left, right }, 3));
    try t.expectError(error.Coverage, e.merge(a, &.{ left, left }, 3));
}

test "checkpoint reuse pins source, configuration, approval and actual bytes across revisions" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data =
        \\{"nodes":[{"kind":"paragraph","start":0,"end":1,"text":"Study"}],"continues_previous":false,"continues_next":false}
    ;
    var fixture = Fixture{ .region_data = data };
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "member", doc)).?;
    var revision = doc;
    revision[15] = 3;
    var plan = backend.extraction.Plan{
        .region = .{ .key = .{1} ** 32, .target = .{ .start = 0, .end = 1 }, .context = .{ .start = 0, .end = 1 }, .continuation = false },
        .cache = .{ .source = .{3} ** 32, .context = .{4} ** 32, .parser = .{5} ** 32, .schema = .{6} ** 32, .prompt = .{7} ** 32, .configuration = .{8} ** 32, .model = "fixture" },
    };
    const prior = try plan.input(doc, candidate.revision);
    var mock = FirestoreFixture{ .candidate = candidate, .definition = try plan.input(doc, revision), .previous = prior };
    const store = backend.JobStore{ .objects = .{ .context = &fixture, .read = Fixture.read }, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = FirestoreFixture.send } } };
    try t.expect(try store.checkpoint(a, plan, doc, revision, candidate.revision) == null);
    var record = backend.jobs.Job{ .input = prior, .max_attempts = 2 };
    mock.job = try std.json.Stringify.valueAlloc(a, record, .{});
    try t.expect(try store.checkpoint(a, plan, doc, revision, candidate.revision) == null);
    try t.expectEqual(0, fixture.reads.load(.monotonic));
    var receipt = candidate.artifact;
    receipt.bytes = data.len;
    std.crypto.hash.Blake3.hash(data, &receipt.digest, .{});
    record.state = .completed;
    record.receipt = receipt;
    mock.job = try std.json.Stringify.valueAlloc(a, record, .{});
    const hit = (try store.checkpoint(a, plan, doc, revision, candidate.revision)).?;
    try t.expectEqualStrings("Study", hit.checkpoint.output.nodes[0].text);
    try t.expect((try store.checkpoint(a, plan, doc, candidate.revision, candidate.revision)) != null);
    plan.cache.prompt[0] += 1;
    try t.expectError(error.InvalidJob, store.checkpoint(a, plan, doc, revision, candidate.revision));
    plan.cache.prompt[0] -= 1;
    fixture.stale.store(true, .release);
    try t.expectError(error.SourceChanged, store.checkpoint(a, plan, doc, revision, candidate.revision));
    fixture.stale.store(false, .release);
    record.receipt.?.digest[0] ^= 1;
    mock.job = try std.json.Stringify.valueAlloc(a, record, .{});
    try t.expectError(error.Integrity, store.checkpoint(a, plan, doc, revision, candidate.revision));
    record.receipt = receipt;
    mock.job = try std.json.Stringify.valueAlloc(a, record, .{});
    fixture.withdraw_on_read = &mock.withdrawn;
    try t.expectError(error.Forbidden, store.checkpoint(a, plan, doc, revision, candidate.revision));
    try t.expectEqual(0, mock.commits);
    fixture.withdraw_on_read = null;
    mock.withdrawn = false;
    mock.previous = null;
    mock.definition = prior;
    record = .{ .input = prior, .max_attempts = 2 };
    try record.apply(.{ .claim = .{ .worker = doc, .seconds = 90 } }, std.time.timestamp());
    mock.job = try std.json.Stringify.valueAlloc(a, record, .{});
    const lease = record.lease.?;
    try t.expectError(error.MissingPlan, store.transition(a, try prior.key(), .{ .complete = .{ .lease = lease, .receipt = receipt } }));
    const flagged =
        \\{"nodes":[{"kind":"paragraph","start":0,"end":1,"text":"St?dy","warnings":["unreadable"]}],"continues_previous":false,"continues_next":false}
    ;
    fixture.region_data = flagged;
    var flagged_receipt = receipt;
    flagged_receipt.bytes = flagged.len;
    std.crypto.hash.Blake3.hash(flagged, &flagged_receipt.digest, .{});
    try t.expectError(error.ReviewRequired, store.finishExtraction(a, prior, lease, plan, flagged_receipt));
    try t.expectEqual(0, mock.commits);
    fixture.region_data = data;
    const completed = try store.finishExtraction(a, prior, lease, plan, receipt);
    try t.expectEqual(.completed, completed.state);
    try t.expectEqual(1, mock.commits);
    const reused = (try store.checkpoint(a, plan, doc, candidate.revision, candidate.revision)).?;
    try t.expectEqualStrings("Study", reused.checkpoint.output.nodes[0].text);
}

test "retry deadline survives persistence, caps delay and never retries unknown usage" {
    const t = std.testing;
    const jobs = backend.jobs;
    const worker = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    var revision = worker;
    revision[15] = 2;
    var job = jobs.Job{ .max_attempts = 9, .input = .{ .document = worker, .revision = revision, .source = .{1} ** 32, .configuration = .{2} ** 32, .region = .{3} ** 32, .stage = .extract, .parser_versions = "test", .schema_version = 1, .model_policy = "fixture" } };
    const claim = jobs.Command{ .claim = .{ .worker = worker, .seconds = 20 } };
    var now: i64 = 100;
    for ([_]i64{ 5, 10, 20, 40, 80, 160, 300, 300 }) |delay| {
        try job.apply(claim, now);
        const lease = job.lease.?;
        var uncertain = job;
        try uncertain.apply(.{ .fail = .{ .lease = lease, .reason = .unknown_outcome } }, now);
        try t.expectEqual(.blocked, uncertain.state);
        try t.expect(!uncertain.dispatch_pending);
        try job.apply(.{ .fail = .{ .lease = lease, .reason = .transient } }, now);
        now += delay;
        const raw = try std.json.Stringify.valueAlloc(t.allocator, job, .{});
        defer t.allocator.free(raw);
        const parsed = try std.json.parseFromSlice(jobs.Job, t.allocator, raw, .{});
        defer parsed.deinit();
        var restored = parsed.value;
        try t.expectEqual(now, restored.retry_at);
        try t.expectError(error.RetryLater, restored.apply(claim, now - 1));
        try t.expect(restored.dispatch_pending);
        try restored.apply(.cancel, now - 1);
        try t.expectEqual(0, restored.retry_at);
        try t.expect(!restored.dispatch_pending);
    }
    try job.apply(claim, now);
    try job.apply(.{ .fail = .{ .lease = job.lease.?, .reason = .model } }, now);
    try t.expectEqual(.review, job.failure.?);
    try t.expectEqual(.blocked, job.state);
    try t.expect(!job.dispatch_pending);
}

test "Cloud Tasks resubmission keeps intent until the expected delivery claims its fence" {
    const t = std.testing;
    const TaskMock = struct {
        delivery: ?backend.tasks.Delivery = null,
        status: u16 = 200,
        scheduled: bool = false,
        fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            try t.expectEqual(.tasks, r.service);
            try t.expectEqual(.POST, r.method);
            try t.expectEqualStrings("/v2/projects/quill/locations/us-east1/queues/ingest/tasks", r.path);
            const value = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
            const task = value.object.get("task").?.object;
            const http = task.get("httpRequest").?.object;
            try t.expectEqualStrings("https://worker.example/internal/stages", http.get("url").?.string);
            try t.expectEqualStrings("https://worker.example", http.get("oidcToken").?.object.get("audience").?.string);
            const encoded = http.get("body").?.string;
            const decoder = std.base64.standard.Decoder;
            const raw = try a.alloc(u8, try decoder.calcSizeForSlice(encoded));
            try decoder.decode(raw, encoded);
            self.delivery = try backend.tasks.Delivery.decode(a, raw);
            const name = task.get("name").?.string;
            try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/{s}-{d}", .{ r.path[4..], std.fmt.bytesToHex(self.delivery.?.key, .lower), self.delivery.?.next_fence }), name);
            if (self.scheduled) try t.expectEqualStrings("2024-02-29T00:00:00Z", task.get("scheduleTime").?.string) else try t.expect(task.get("scheduleTime") == null);
            return .{ .status = self.status, .body = try std.json.Stringify.valueAlloc(a, .{ .name = name }, .{}) };
        }
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "operator", doc)).?;
    const input = backend.jobs.Input{ .document = doc, .revision = candidate.revision, .source = .{1} ** 32, .configuration = .{2} ** 32, .region = .{3} ** 32, .stage = .validate, .parser_versions = "fixture", .schema_version = 1, .model_policy = "off" };
    const key = try input.key();
    var mock = FirestoreFixture{ .candidate = candidate, .definition = input };
    var store = backend.JobStore{ .objects = .{ .context = &fixture, .read = Fixture.read }, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = FirestoreFixture.send } } };
    const api = store.api();
    _ = try api.perform(api.context, a, "operator", key, .enqueue);
    var tasks = TaskMock{};
    const queue = backend.tasks.Queue{ .transport = .{ .context = &tasks, .send = TaskMock.send }, .project = "quill", .location = "us-east1", .queue = "ingest", .worker_origin = "https://worker.example", .service_account = "dispatch@quill.iam.gserviceaccount.com" };
    try t.expectEqual(.created, try store.dispatch(a, key, queue));
    const first = tasks.delivery.?;
    try t.expectEqualSlices(u8, &key, &first.key);
    tasks.status = 409;
    try t.expectEqual(.duplicate, try store.dispatch(a, key, queue));
    try t.expectEqual(1, mock.commits);
    mock.withdrawn = true;
    try t.expectError(error.Forbidden, store.claimDelivery(a, first, doc, 60));
    mock.withdrawn = false;
    const running = try store.claimDelivery(a, first, doc, 60);
    try t.expectEqual(1, running.fence);
    try t.expectError(error.ObsoleteDelivery, store.claimDelivery(a, first, doc, 60));
    try t.expectError(error.NotPending, store.dispatch(a, key, queue));
    var retry = try store.transition(a, key, .{ .fail = .{ .lease = running.lease.?, .reason = .transient } });
    try t.expectError(error.ObsoleteDelivery, store.claimDelivery(a, first, doc, 60));
    retry.retry_at = 1709164800;
    tasks.status = 200;
    tasks.scheduled = true;
    try t.expectEqual(.created, try queue.submit(a, retry));
    try t.expectEqual(2, tasks.delivery.?.next_fence);
    try t.expectError(error.InvalidDelivery, backend.tasks.Delivery.decode(a, ""));
}

test "dispatch scan paginates by document name and rejects stale or foreign cursors" {
    const t = std.testing;
    const Mock = struct {
        resumed: bool = false,
        foreign: bool = false,
        repeat: bool = false,
        fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            try t.expectEqualStrings("/v1/projects/quill/databases/(default)/documents:runQuery", r.path);
            const value = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
            const query = value.object.get("structuredQuery").?.object;
            const filter = query.get("where").?.object.get("fieldFilter").?.object;
            try t.expectEqualStrings("dispatch_pending", filter.get("field").?.object.get("fieldPath").?.string);
            try t.expect(filter.get("value").?.object.get("booleanValue").?.bool);
            const first = "projects/quill/databases/(default)/documents/region_jobs/" ++ ("1" ** 64);
            if (self.resumed) {
                const cursor = query.get("startAt").?.object;
                try t.expect(!cursor.get("before").?.bool);
                try t.expectEqualStrings(first, cursor.get("values").?.array.items[0].object.get("referenceValue").?.string);
                if (!self.repeat) return .{ .status = 200, .body = "[{\"readTime\":\"now\"}]" };
            } else try t.expect(query.get("startAt") == null);
            const name: []const u8 = if (self.foreign) "projects/other/databases/(default)/documents/region_jobs/" ++ ("1" ** 64) else first;
            return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{.{ .document = .{ .name = name } }}, .{}) };
        }
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    var mock = Mock{};
    const store = backend.JobStore{ .objects = .{ .context = &fixture, .read = Fixture.read }, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = Mock.send } } };
    try t.expectError(error.BadRequest, store.pending(a, null, 101));
    const keys = try store.pending(a, null, 1);
    try t.expectEqual(1, keys.len);
    mock.resumed = true;
    try t.expectEqual(0, (try store.pending(a, keys[0], 1)).len);
    mock.repeat = true;
    try t.expectError(error.InvalidResponse, store.pending(a, keys[0], 1));
    mock.resumed = false;
    mock.foreign = true;
    try t.expectError(error.InvalidResponse, store.pending(a, null, 1));
}

test "expired lease scan rechecks renewals, withdrawal, retry limits and unknown usage" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "operator", doc)).?;
    for ([_]backend.jobs.Stage{ .validate, .extract, .solution, .preprocess, .index }, 0..) |stage, i| {
        const input = backend.jobs.Input{ .document = doc, .revision = candidate.revision, .source = .{1} ** 32, .configuration = .{2} ** 32, .region = .{3} ** 32, .stage = stage, .parser_versions = "fixture", .schema_version = 1, .model_policy = "test" };
        var mock = FirestoreFixture{ .candidate = candidate, .definition = input, .withdrawn = stage == .index };
        const store = backend.JobStore{ .objects = .{ .context = &fixture, .read = Fixture.read }, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = FirestoreFixture.send } } };
        var job = backend.jobs.Job{ .input = input, .max_attempts = if (i == 3) 1 else 2 };
        const now = std.time.timestamp();
        try job.apply(.{ .claim = .{ .worker = doc, .seconds = 60 } }, now);
        const keys = try store.expired(a, now);
        try t.expectEqual(1, keys.len);
        mock.job = try std.json.Stringify.valueAlloc(a, job, .{});
        try t.expect(!try store.recover(a, keys[0]));
        job.lease.?.expires = now - 1;
        mock.job = try std.json.Stringify.valueAlloc(a, job, .{});
        try t.expect(try store.recover(a, keys[0]));
        try t.expect(!try store.recover(a, keys[0]));
        const recovered = try std.json.parseFromSliceLeaky(backend.jobs.Job, a, mock.job.?, .{});
        try t.expectEqual(1, mock.commits);
        try t.expectEqual(stage == .validate, recovered.dispatch_pending);
        try t.expect(recovered.lease == null);
        switch (stage) {
            .extract, .solution => try t.expectEqual(.unknown_outcome, recovered.failure.?),
            .index => try t.expectEqual(.permission, recovered.failure.?),
            .preprocess => try t.expectEqual(.blocked, recovered.state),
            else => try t.expectEqual(.retryable_failure, recovered.state),
        }
    }
}

test "validation worker binds the registered source, revision and predecessor before completion" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    fixture.book.store(true, .release);
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "operator", doc)).?;
    var plan = backend.validation.Plan{ .candidate = candidate.artifact, .previous = candidate.artifact };
    std.crypto.hash.Blake3.hash(@embedFile("book"), &plan.candidate.digest, .{});
    plan.previous.?.object = "prior";
    plan.previous.?.bytes = @embedFile("prior_book").len;
    std.crypto.hash.Blake3.hash(@embedFile("prior_book"), &plan.previous.?.digest, .{});
    var input = backend.jobs.Input{ .document = doc, .revision = candidate.revision, .source = undefined, .configuration = try plan.digest(a), .region = .{3} ** 32, .stage = .validate, .parser_versions = "fixture", .schema_version = 1, .model_policy = "off" };
    std.crypto.hash.Blake3.hash("synthetic original", &input.source, .{});
    const key = try input.key();
    var mock = FirestoreFixture{ .candidate = candidate, .definition = input, .validation_plan = try std.json.Stringify.valueAlloc(a, plan, .{}), .durable = a };
    const objects = backend.artifacts.Store{ .context = &fixture, .read = Fixture.read };
    var store = backend.JobStore{ .objects = objects, .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = FirestoreFixture.send } } };
    try t.expectError(error.SourceChanged, backend.validation.validate(objects, .{ .candidate = plan.candidate }, input));
    const legacy = try std.json.Stringify.valueAlloc(a, .{ .candidate = plan.candidate, .previous = plan.previous }, .{});
    try t.expectEqual(@import("quilldoc").hash(legacy), input.configuration);
    var pinned = plan;
    pinned.correction_batch = .{7} ** 32;
    try t.expect(!std.mem.eql(u8, &input.configuration, &try pinned.digest(a)));
    try t.expectError(error.ReconciliationRequired, backend.validation.validate(objects, pinned, input));
    input.source[0] ^= 1;
    try t.expectError(error.SourceChanged, backend.validation.validate(objects, plan, input));
    input.source[0] ^= 1;
    input.revision[15] += 1;
    try t.expectError(error.SourceChanged, backend.validation.validate(objects, plan, input));
    const api = store.api();
    _ = try api.perform(api.context, a, "operator", key, .enqueue);
    const Worker = backend.validation.Worker;
    var worker = Worker{ .store = store, .worker = doc };
    {
        var debug: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
        defer t.expect(debug.deinit() == .ok) catch @panic("worker leak");
        var server = try httpz.Server(*Worker).init(debug.allocator(), .{ .address = .localhost(0), .workers = .{ .count = 1, .min_conn = 1, .max_conn = 4 }, .thread_pool = .{ .count = 1, .backlog = 2 }, .request = .{ .max_body_size = 64 } }, &worker);
        defer server.deinit();
        try Worker.routes(&server);
        const listener = try server.listenInNewThread();
        defer {
            server.stop();
            listener.join();
        }
        var address: std.net.Address = undefined;
        var len: std.posix.socklen_t = @sizeOf(std.net.Address);
        try std.posix.getsockname(server._listener orelse return error.ListenFailed, &address.any, &len);
        const path = "/internal/stages";
        const headers = "Content-Type: application/x-protobuf\r\n";
        const payload = [_]u8{ 10, 32 } ++ key ++ [_]u8{ 16, 1 };
        try expectRequest(address, path, "", &payload, 415, "no-transform");
        try expectRequest(address, path, headers, "bad", 400, "no-transform");
        for (0..2) |_| try expectRequest(address, path, headers, &payload, 204, "no-transform");
    }
    try t.expectEqual(3, mock.commits);
    const completed = try api.perform(api.context, a, "operator", key, .status);
    try t.expectEqual(.completed, completed.state);
    try t.expectEqualSlices(u8, &plan.candidate.digest, &completed.receipt.?.digest);
}

test "annotation anchors resolve exact text across validated revision mappings only" {
    const q = @import("quilldoc");
    const Anchor = backend.anchors.Anchor;
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var old = try q.reader.Reader.open(a, q.reader.Source.bytes(@embedFile("prior_book")), .{}, &.{});
    defer old.deinit();
    var new = try q.reader.Reader.open(a, q.reader.Source.bytes(@embedFile("book")), .{}, &.{});
    defer new.deinit();
    const scratch = try a.alloc(u8, 1 << 20);
    var before = try q.query.Query.init(&old, try a.alloc(u8, 1 << 20), scratch, .{});
    var after = try q.query.Query.init(&new, try a.alloc(u8, 1 << 20), scratch, .{});
    var id = old.header.document;
    id[15] = 5;
    const unchanged = try Anchor.capture(&before, id, 1, 5);
    const direct = (try unchanged.resolve(&after)).?;
    try t.expectEqualStrings("xpla", direct.exact);
    try t.expectEqualSlices(u8, &new.header.revision, &direct.revision);
    id[15] = 19;
    const merged = try Anchor.capture(&before, id, 0, 3);
    const moved = (try merged.resolve(&after)).?;
    try t.expectEqual(21, moved.node[15]);
    try t.expectEqual(6, moved.start);
    try t.expectEqualStrings("end", moved.exact);
    id[15] = 20;
    const deleted = try Anchor.capture(&before, id, 0, 7);
    try t.expect(try deleted.resolve(&after) == null);
    id[15] = 17;
    const split = try Anchor.capture(&before, id, 0, 2);
    try t.expect(try split.resolve(&after) == null);
    var forged = unchanged;
    forged.exact = "fake";
    try t.expectError(error.InvalidAnchor, forged.resolve(&after));
    var buf: [128]u8 = undefined;
    var ends: [4]u32 = undefined;
    const bytes = try q.schema.writeRecord(&buf, id, .paragraph, "\xa2\x01\x80\x02\x63\xc3\xa9!", &ends);
    const record = try q.schema.Record.parse(bytes, &ends);
    try t.expectError(error.InvalidAnchor, Anchor.fromRecord(old.header.document, old.header.revision, record, 1, 2));
    const accent = try Anchor.fromRecord(old.header.document, old.header.revision, record, 0, 2);
    try t.expectEqualStrings("é", accent.exact);
    id[15] = 18;
    const repeated = try q.schema.writeRecord(&buf, id, .paragraph, "\xa2\x01\x80\x02\x61t", &ends);
    const ambiguous = try Anchor.fromRecord(old.header.document, old.header.revision, try q.schema.Record.parse(repeated, &ends), 0, 1);
    try t.expectError(error.AmbiguousAnchor, ambiguous.resolve(&after));
}

fn checkAward(writes: []const std.json.Value, kind: []const u8) !void {
    const t = std.testing;
    try t.expectEqual(3, writes.len);
    const event = writes[0].object;
    try t.expect(!event.get("currentDocument").?.object.get("exists").?.bool);
    const update = event.get("update").?.object;
    const fields = update.get("fields").?.object;
    const receiver = fields.get("beneficiary").?.object.get("stringValue").?.string;
    const subject = fields.get("subject").?.object.get("stringValue").?.string;
    try t.expect(!std.mem.eql(u8, receiver, fields.get("actor").?.object.get("stringValue").?.string));
    try t.expectEqualStrings(kind, fields.get("action").?.object.get("stringValue").?.string);
    var buf: [256]u8 = undefined;
    try t.expect(std.mem.endsWith(u8, update.get("name").?.string, try std.fmt.bufPrint(&buf, "/reputation_events/{s}_{s}", .{ kind, fields.get("source").?.object.get("stringValue").?.string })));
    for (writes[1..], 0..) |write, i| {
        const transform = write.object.get("transform").?.object;
        const suffix = try std.fmt.bufPrint(&buf, "/reputation_counts/{s}{s}{s}", .{ receiver, if (i == 0) "" else "_", if (i == 0) "" else subject });
        try t.expect(std.mem.endsWith(u8, transform.get("document").?.string, suffix));
        const field = transform.get("fieldTransforms").?.array.items[0].object;
        try t.expectEqualStrings(kind, field.get("fieldPath").?.string);
        try t.expectEqualStrings("1", field.get("increment").?.object.get("integerValue").?.string);
    }
}
test "annotation partitions prevent private leakage and enforce active class membership and author deletion" {
    const t = std.testing;
    const notes = backend.annotations;
    const fs = backend.firestore;
    const Mock = struct {
        base: FirestoreFixture,
        saved: ?fs.Document(struct { record: fs.Text, partition: fs.Text }) = null,
        rank: ?fs.Document(struct { record: fs.Text, partition: fs.Text }) = null,
        report_doc: ?[]const u8 = null,
        reverse: bool = false,
        ballots: [2]?[]const u8 = .{ null, null },
        audit: ?[]const u8 = null,
        withdrawn: bool = false,
        award: ?[]const u8 = null,
        moderator: bool = false,
        wrong_partition: bool = false,
        review: ?[]const u8 = null,
        revoked: bool = false,
        fn send(ctx: *anyopaque, a: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (r.method == .GET) {
                const name = r.path[4..std.mem.indexOfScalar(u8, r.path, '?').?];
                if (std.mem.indexOf(u8, name, "/vote_pairs/") != null) {
                    if (self.reverse) return FirestoreFixture.reply(a, name, .{ .voter = fs.text(&std.fmt.bytesToHex([_]u8{1} ** 32, .lower)), .created_ms = try fs.Integer.from(a, std.time.milliTimestamp()) });
                    return .{ .status = 404, .body = "" };
                }
                for ([_][]const u8{ "/votes/", "/solution_votes/" }, 0..) |table, i| if (std.mem.indexOf(u8, name, table) != null) {
                    if (self.ballots[i]) |data| return .{ .status = 200, .body = data };
                    return .{ .status = 404, .body = "" };
                };
                if (std.mem.indexOf(u8, name, "/moderation_events/") != null) return if (self.audit) |data| FirestoreFixture.reply(a, name, .{ .record = fs.text(data) }) else .{ .status = 404, .body = "" };
                if (std.mem.indexOf(u8, name, "/solution_withdrawals/") != null) return if (self.withdrawn) FirestoreFixture.reply(a, name, .{ .event = fs.text("removed") }) else .{ .status = 404, .body = "" };
                if (std.mem.indexOf(u8, name, "/reputation_events/") != null) return if (self.award) |data| .{ .status = 200, .body = data } else .{ .status = 404, .body = "" };
                if (std.mem.indexOf(u8, name, "/memberships/") != null and self.moderator) return FirestoreFixture.reply(a, name, .{ .state = fs.text("approved"), .moderator = fs.flag(true) });
                if (std.mem.indexOf(u8, name, "/reports/") != null) return if (self.report_doc) |data| .{ .status = 200, .body = data } else .{ .status = 404, .body = "" };
                if (std.mem.indexOf(u8, name, "/document_subjects/") != null) return FirestoreFixture.reply(a, name, .{ .subject = fs.text("01900000000070008000000000000015") });
                if (std.mem.indexOf(u8, name, "/reviewer_appointments/") != null) return FirestoreFixture.reply(a, name, .{ .expires_ms = try fs.Integer.from(a, 4102444800000), .revoked = fs.flag(self.revoked) });
                if (std.mem.indexOf(u8, name, "/verification_records/") != null) {
                    if (self.review) |record| return FirestoreFixture.reply(a, name, .{ .record = fs.text(record) });
                    return .{ .status = 404, .body = "" };
                }
            }
            if (std.mem.endsWith(u8, r.path, ":commit")) {
                const value = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
                const writes = value.object.get("writes").?.array.items;
                const first = if (writes[0].object.get("update")) |update| update.object.get("name").?.string else "";
                if (std.mem.indexOf(u8, first, "/votes/") != null) {
                    try t.expectEqual(6, writes.len);
                    try t.expect(!writes[0].object.get("currentDocument").?.object.get("exists").?.bool);
                    try t.expect(std.mem.indexOf(u8, writes[1].object.get("update").?.object.get("name").?.string, "/vote_pairs/") != null);
                    try checkAward(writes[3..], "useful_vote");
                    for ([_]usize{ 0, 2 }, 0..) |n, i| {
                        const update = writes[n].object.get("update").?.object;
                        self.ballots[i] = try std.json.Stringify.valueAlloc(a, .{ .name = update.get("name").?.string, .fields = update.get("fields").?, .updateTime = "v1" }, .{});
                    }
                    self.base.commits += 1;
                    return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
                }
                if (std.mem.indexOf(u8, first, "/moderation_events/") != null) {
                    try t.expect(!writes[0].object.get("currentDocument").?.object.get("exists").?.bool);
                    self.audit = writes[0].object.get("update").?.object.get("fields").?.object.get("record").?.object.get("stringValue").?.string;
                    if (writes.len > 1) {
                        try t.expectEqual(12, writes.len);
                        try t.expect(!writes[1].object.get("currentDocument").?.object.get("exists").?.bool);
                        self.withdrawn = true;
                        try t.expectEqualStrings(self.rank.?.name, writes[2].object.get("delete").?.string);
                        self.rank = null;
                        try t.expect(std.mem.indexOf(u8, writes[3].object.get("update").?.object.get("name").?.string, "/reputation_events/reversed_verified_solution_") != null);
                        for (writes[4..6]) |change| try t.expectEqualStrings("-1", change.object.get("transform").?.object.get("fieldTransforms").?.array.items[0].object.get("increment").?.object.get("integerValue").?.string);
                        try t.expect(std.mem.indexOf(u8, writes[6].object.get("update").?.object.get("name").?.string, "/reputation_events/reversed_useful_vote_") != null);
                        for (writes[7..9]) |change| try t.expectEqualStrings("-1", change.object.get("transform").?.object.get("fieldTransforms").?.array.items[0].object.get("increment").?.object.get("integerValue").?.string);
                        try checkAward(writes[9..], "confirmed_report");
                    }
                    self.base.commits += 1;
                    return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
                }
                if (std.mem.indexOf(u8, first, "/reports/") != null) {
                    try t.expectEqual(1, writes.len);
                    try t.expect(!writes[0].object.get("currentDocument").?.object.get("exists").?.bool);
                    self.report_doc = try std.json.Stringify.valueAlloc(a, .{ .name = first, .fields = writes[0].object.get("update").?.object.get("fields").?, .updateTime = "v1" }, .{});
                    self.base.commits += 1;
                    return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
                }
                const grading = std.mem.indexOf(u8, first, "/verification_records/") != null;
                const creating = std.mem.indexOf(u8, first, "/solution_revisions/") != null;
                if (grading) {
                    try t.expect(writes.len == 2 or writes.len == 6);
                    try t.expectEqualStrings(self.rank.?.name, writes[1].object.get("delete").?.string);
                    try t.expect(writes[1].object.get("currentDocument").?.object.get("exists").?.bool);
                    self.rank = null;
                } else try t.expectEqual(@as(usize, if (creating) 2 else 1), writes.len);
                if (grading and writes.len == 6) try checkAward(writes[3..], "verified_solution");
                if (grading and writes.len == 6) {
                    const update = writes[3].object.get("update").?.object;
                    self.award = try std.json.Stringify.valueAlloc(a, .{ .name = update.get("name").?.string, .fields = update.get("fields").?, .updateTime = "v1" }, .{});
                }
                if (creating or writes.len == 6) {
                    const added = writes[if (creating) @as(usize, 1) else 2].object;
                    try t.expect(!added.get("currentDocument").?.object.get("exists").?.bool);
                    const update = added.get("update").?.object;
                    const fields = update.get("fields").?.object;
                    self.rank = .{ .name = update.get("name").?.string, .fields = .{ .partition = fs.text(fields.get("partition").?.object.get("stringValue").?.string), .record = fs.text(fields.get("record").?.object.get("stringValue").?.string) }, .updateTime = "v1" };
                }
                const write = writes[0].object;
                const precondition = write.get("currentDocument").?.object;
                if (write.get("update")) |doc| {
                    try t.expect(!precondition.get("exists").?.bool);
                    const fields = doc.object.get("fields").?.object;
                    if (std.mem.indexOf(u8, doc.object.get("name").?.string, "/verification_records/") != null) {
                        self.review = fields.get("record").?.object.get("stringValue").?.string;
                        self.base.commits += 1;
                        return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
                    }
                    self.saved = .{ .name = doc.object.get("name").?.string, .fields = .{ .record = fs.text(fields.get("record").?.object.get("stringValue").?.string), .partition = fs.text(fields.get("partition").?.object.get("stringValue").?.string) }, .updateTime = "v1" };
                } else {
                    try t.expectEqualStrings(self.saved.?.name, write.get("delete").?.string);
                    try t.expectEqualStrings("v1", precondition.get("updateTime").?.string);
                    self.saved = null;
                }
                self.base.commits += 1;
                return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
            }
            if (std.mem.endsWith(u8, r.path, ":runQuery")) {
                const value = try std.json.parseFromSliceLeaky(std.json.Value, a, r.body.?, .{});
                try t.expectEqualStrings("a+/=", value.object.get("transaction").?.string);
                const query = value.object.get("structuredQuery").?.object;
                const p = query.get("where").?.object.get("fieldFilter").?.object.get("value").?.object.get("stringValue").?.string;
                if (std.mem.eql(u8, query.get("from").?.array.items[0].object.get("collectionId").?.string, "reports")) {
                    const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, self.report_doc.?, .{});
                    return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{.{ .document = doc }}, .{}) };
                }
                if (std.mem.eql(u8, query.get("from").?.array.items[0].object.get("collectionId").?.string, "solution_recommendations")) {
                    try t.expectEqualStrings("__name__", query.get("orderBy").?.array.items[0].object.get("field").?.object.get("fieldPath").?.string);
                    if (self.rank) |doc| if (std.mem.eql(u8, p, doc.fields.partition.stringValue)) return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{.{ .document = doc }}, .{}) };
                    return .{ .status = 200, .body = "[]" };
                }
                if (self.saved) |doc| if (self.wrong_partition or std.mem.eql(u8, p, doc.fields.partition.stringValue)) return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, .{.{ .document = doc }}, .{}) };
                return .{ .status = 200, .body = "[]" };
            }
            if (std.mem.indexOf(u8, r.path, "/annotations/") != null or std.mem.indexOf(u8, r.path, "/solution_revisions/") != null) {
                if (self.saved) |doc| if (std.mem.startsWith(u8, r.path[4..], doc.name)) return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(a, doc, .{}) };
                return .{ .status = 404, .body = "" };
            }
            return FirestoreFixture.send(&self.base, a, r);
        }
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fixture = Fixture{};
    const doc = [_]u8{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1 };
    const candidate = (try Fixture.current(&fixture, a, "member", doc)).?;
    var mock = Mock{ .base = .{ .candidate = candidate, .active = true } };
    var adapter = backend.Annotations{ .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = Mock.send } } };
    const api = adapter.api();
    var author = notes.Scope{ .document = doc, .revision = candidate.revision, .member = .{1} ** 32 };
    var peer = author;
    peer.member = .{2} ** 32;
    var note = notes.Note{ .id = doc, .author = author.member, .partition = try author.partition(), .anchor = .{ .document = doc, .revision = candidate.revision, .node = doc, .content = .{3} ** 32, .start = 0, .end = 1, .exact = "a", .prefix = "", .suffix = "" }, .text = "personal" };
    _ = try api.perform(api.context, a, author, .{ .put = note });
    _ = try api.perform(api.context, a, author, .{ .put = note });
    try t.expectEqual(1, mock.base.commits);
    try t.expectEqual(0, (try api.perform(api.context, a, peer, .{ .list = null })).len);
    mock.wrong_partition = true;
    try t.expectError(error.InvalidAnnotation, api.perform(api.context, a, peer, .{ .list = null }));
    mock.wrong_partition = false;
    _ = try api.perform(api.context, a, author, .{ .remove = note.id });
    for ([_]notes.Visibility{ .class, .hunter }) |visibility| {
        author.visibility = visibility;
        author.class_id = if (visibility == .class) doc else null;
        peer.visibility = visibility;
        peer.class_id = author.class_id;
        note.partition = try author.partition();
        if (visibility == .class) try t.expectError(error.Forbidden, api.perform(api.context, a, author, .{ .put = note }));
        mock.base.in_class = true;
        _ = try api.perform(api.context, a, author, .{ .put = note });
        try t.expectEqual(1, (try api.perform(api.context, a, peer, .{ .list = null })).len);
        try t.expectError(error.Forbidden, api.perform(api.context, a, peer, .{ .remove = note.id }));
        mock.base.in_class = false;
        if (visibility == .class) try t.expectError(error.Forbidden, api.perform(api.context, a, peer, .{ .list = null }));
        mock.base.in_class = true;
        mock.base.withdrawn = true;
        try t.expectError(error.NotFound, api.perform(api.context, a, peer, .{ .list = null }));
        mock.base.withdrawn = false;
        _ = try api.perform(api.context, a, author, .{ .remove = note.id });
        mock.base.in_class = false;
    }
    // The same scope and membership checks protect immutable solution revisions.
    var solutions = backend.Solutions{ .db = adapter.db };
    const service = solutions.api();
    const community = backend.community;
    var target = community.Target{ .scope = author, .problem = .{ .node = doc, .content = .{3} ** 32 }, .dependencies = &.{} };
    target.scope.visibility = .class;
    target.scope.class_id = doc;
    const submission = try community.Revision.submit(target, doc, .{ .steps = &.{.{ .explanation = "Count", .justification = "Disjoint sets" }}, .assumptions = "Finite", .answer = "Two" }, 42);
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .put = submission }));
    mock.base.in_class = true;
    const prior = mock.base.commits;
    _ = try service.perform(service.context, a, target, .{ .put = submission });
    var retry = submission;
    retry.created_ms = 43;
    _ = try service.perform(service.context, a, target, .{ .put = retry });
    try t.expectEqual(prior + 1, mock.base.commits);
    retry.body.answer = "Changed";
    try t.expectError(error.Conflict, service.perform(service.context, a, target, .{ .put = retry }));
    target.scope.member = peer.member;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .put = submission }));
    const page = try service.perform(service.context, a, target, .{ .list = null });
    try t.expectEqual(1, page.len);
    try t.expectEqual(42, page[0].item.created_ms);
    try t.expectEqualStrings("Two", page[0].item.body.answer);
    try t.expect(page[0].can_review);
    const report = community.Report{ .solution = doc, .expected = try submission.digest(a), .category = .incorrect, .reason = "Check the count" };
    const before_report = mock.base.commits;
    target.scope.member = author.member;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .report = report }));
    target.scope.member = peer.member;
    _ = try service.perform(service.context, a, target, .{ .report = report });
    _ = try service.perform(service.context, a, target, .{ .report = report });
    try t.expectEqual(before_report + 1, mock.base.commits);
    const queue = service.queue.?;
    try t.expectError(error.Forbidden, queue(service.context, a, target, null));
    mock.moderator = true;
    try t.expectEqual(0, (try queue(service.context, a, target, null)).items.len);
    target.scope.member = author.member;
    try t.expectEqual(0, (try queue(service.context, a, target, null)).items.len);
    target.scope.member = .{8} ** 32;
    const pending = try queue(service.context, a, target, null);
    try t.expectEqual(1, pending.items.len);
    try t.expectEqualStrings(report.reason, pending.items[0].issue.reason);
    try t.expectEqualStrings("Two", pending.items[0].item.body.answer);
    try t.expectError(error.InvalidResponse, queue(service.context, a, target, pending.items[0].key));
    mock.base.in_class = false;
    try t.expectError(error.Forbidden, queue(service.context, a, target, null));
    mock.base.in_class = true;
    mock.moderator = false;
    target.scope.member = peer.member;
    var conflict = report;
    conflict.reason = "Changed";
    try t.expectError(error.Conflict, service.perform(service.context, a, target, .{ .report = conflict }));
    conflict.expected[0] ^= 1;
    try t.expectError(error.SourceChanged, service.perform(service.context, a, target, .{ .report = conflict }));
    const initial = mock.rank.?;
    try t.expect((try service.perform(service.context, a, target, .recommended))[0].review == null);
    var judgment = community.Judgment{ .solution = doc, .expected = try submission.digest(a), .decision = .{ .outcome = .verified, .reasoning = "The steps cover both parts.", .answer = "The count is two." } };
    target.scope.member = author.member;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .review = judgment }));
    target.scope.member = peer.member;
    judgment.expected[0] ^= 1;
    try t.expectError(error.SourceChanged, service.perform(service.context, a, target, .{ .review = judgment }));
    judgment.expected[0] ^= 1;
    _ = try service.perform(service.context, a, target, .{ .review = judgment });
    _ = try service.perform(service.context, a, target, .{ .review = judgment });
    try t.expectEqual(prior + 3, mock.base.commits);
    const reviewed = (try service.perform(service.context, a, target, .{ .list = null }))[0];
    try t.expect(!reviewed.can_review);
    try t.expectEqual(.verified, reviewed.review.?.decision.outcome);
    try t.expectEqual(peer.member, reviewed.review.?.reviewer);
    const promoted = mock.rank.?;
    try t.expect(std.mem.order(u8, promoted.name, initial.name) == .lt);
    try t.expectEqual(.verified, (try service.perform(service.context, a, target, .recommended))[0].review.?.decision.outcome);
    mock.rank = initial;
    try t.expectError(error.InvalidResponse, service.perform(service.context, a, target, .recommended));
    mock.rank = promoted;
    const vote = community.Action{ .vote = .{ .solution = doc, .expected = report.expected } };
    target.scope.member = author.member;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, vote));
    target.scope.member = .{5} ** 32;
    var stale_vote = vote;
    stale_vote.vote.expected[0] ^= 1;
    try t.expectError(error.SourceChanged, service.perform(service.context, a, target, stale_vote));
    mock.reverse = true;
    try t.expectError(error.Conflict, service.perform(service.context, a, target, vote));
    mock.reverse = false;
    const before_vote = mock.base.commits;
    // Hold a second transaction after its reads. Let the winner commit
    // first, then simulate Firestore rejecting the stale create-only write.
    const Race = struct {
        fixture: *Mock,
        ready: std.Thread.ResetEvent = .{},
        release: std.Thread.ResetEvent = .{},
        outcome: ?anyerror = null,
        fn send(ctx: *anyopaque, alloc: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (!std.mem.endsWith(u8, r.path, ":commit")) return Mock.send(self.fixture, alloc, r);
            const body = try std.json.parseFromSliceLeaky(std.json.Value, alloc, r.body.?, .{});
            const first = body.object.get("writes").?.array.items[0].object;
            try t.expect(!first.get("currentDocument").?.object.get("exists").?.bool);
            self.ready.set();
            try self.release.timedWait(10 * std.time.ns_per_s);
            const stored = try std.json.parseFromSliceLeaky(std.json.Value, alloc, self.fixture.ballots[0] orelse return error.MissingWinner, .{});
            try t.expectEqualStrings(stored.object.get("name").?.string, first.get("update").?.object.get("name").?.string);
            return .{ .status = 409, .body = "" };
        }
        fn run(self: *@This(), scope: community.Target, action: community.Action) void {
            var local = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer local.deinit();
            var contender = backend.Solutions{ .db = .{ .project = "quill", .transport = .{ .context = self, .send = send } } };
            const remote = contender.api();
            _ = remote.perform(remote.context, local.allocator(), scope, action) catch |err| {
                self.outcome = err;
                return;
            };
        }
    };
    var race = Race{ .fixture = &mock };
    {
        const thread = try std.Thread.spawn(.{}, Race.run, .{ &race, target, vote });
        defer thread.join();
        defer race.release.set();
        try race.ready.timedWait(10 * std.time.ns_per_s);
        _ = try service.perform(service.context, a, target, vote);
    }
    try t.expectEqual(@as(anyerror, error.Conflict), race.outcome orelse return error.MissingConflict);
    _ = try service.perform(service.context, a, target, vote);
    try t.expectEqual(before_vote + 1, mock.base.commits);
    target.scope.member = peer.member;
    const decision = community.Moderation{ .report = pending.items[0].key, .solution = doc, .expected = report.expected, .outcome = .withdraw, .reason = "The submission requires removal" };
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .moderate = decision }));
    mock.moderator = true;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .moderate = decision }));
    target.scope.member = .{8} ** 32;
    var modified = decision;
    modified.expected[0] ^= 1;
    try t.expectError(error.SourceChanged, service.perform(service.context, a, target, .{ .moderate = modified }));
    var dismissal = decision;
    dismissal.outcome = .dismiss;
    _ = try service.perform(service.context, a, target, .{ .moderate = dismissal });
    try t.expectEqual(0, (try queue(service.context, a, target, null)).items.len);
    try t.expect(!mock.withdrawn);
    try t.expectError(error.Conflict, service.perform(service.context, a, target, .{ .moderate = decision }));
    mock.audit = null;
    const before_removal = mock.base.commits;
    _ = try service.perform(service.context, a, target, .{ .moderate = decision });
    _ = try service.perform(service.context, a, target, .{ .moderate = decision });
    try t.expectEqual(before_removal + 1, mock.base.commits);
    try t.expect((try service.perform(service.context, a, target, .{ .list = null }))[0].withdrawn);
    try t.expectError(error.NotFound, service.perform(service.context, a, target, vote));
    try t.expectEqual(0, (try service.perform(service.context, a, target, .recommended)).len);
    try t.expectError(error.NotFound, service.perform(service.context, a, target, .{ .review = judgment }));
    mock.audit = null;
    mock.withdrawn = false;
    mock.rank = promoted;
    target.scope.member = peer.member;
    mock.moderator = false;
    judgment.decision.outcome = .disputed;
    try t.expectError(error.Conflict, service.perform(service.context, a, target, .{ .review = judgment }));
    mock.revoked = true;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .review = judgment }));
    mock.revoked = false;
    // Replay the pre-review snapshot for both non-recommended outcomes.
    inline for (.{ .rejected, .disputed }) |outcome| {
        mock.review = null;
        mock.rank = initial;
        judgment.decision.outcome = outcome;
        _ = try service.perform(service.context, a, target, .{ .review = judgment });
        try t.expect(mock.rank == null);
        try t.expectEqual(0, (try service.perform(service.context, a, target, .recommended)).len);
        const alternative = (try service.perform(service.context, a, target, .{ .list = null }))[0];
        try t.expectEqual(outcome, alternative.review.?.decision.outcome);
        mock.rank = initial;
        try t.expectError(error.InvalidResponse, service.perform(service.context, a, target, .recommended));
    }
    mock.base.in_class = false;
    try t.expectError(error.Forbidden, service.perform(service.context, a, target, .{ .list = null }));
    target.scope.visibility = .hunter;
    target.scope.class_id = null;
    try t.expectEqual(0, (try service.perform(service.context, a, target, .{ .list = null })).len);
    mock.wrong_partition = true;
    try t.expectError(error.SourceChanged, service.perform(service.context, a, target, .{ .list = null }));
}

test "approved corrections survive retries and require reconciliation after divergent extraction" {
    const q = @import("quilldoc");
    const c = backend.corrections;
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(@embedFile("book")), .{}, &.{});
    defer reader.deinit();
    var query = try q.query.Query.init(&reader, try a.alloc(u8, 1 << 20), try a.alloc(u8, 1 << 20), .{});
    var id = reader.header.document;
    id[15] = 5;
    const base = try query.node(id);
    try t.expectEqualStrings("Explain.", base.text);
    var buf: [128]u8 = undefined;
    var ends: [16]u32 = undefined;
    const record = try q.schema.writeRecord(&buf, id, base.kind, "\xa2\x01\x80\x02\x65Prove", &ends);
    const edit = try c.replaceText(a, base, "Prove");
    const comparison = (try c.preview(base, try q.schema.Record.parse(edit, &ends))).?;
    try t.expectEqualStrings("Explain.", comparison.current);
    try t.expectEqualStrings("Prove", comparison.proposed);
    var hidden: [128]u8 = undefined;
    const extra = try q.schema.writeRecord(&hidden, id, base.kind, "\xa3\x01\x80\x02\x65Prove\x18\x80\xf6", &ends);
    try t.expect(try c.preview(base, try q.schema.Record.parse(extra, &ends)) == null);
    const long = try c.replaceText(a, try q.schema.Record.parse(extra, &ends), "é" ** 128);
    const changed = try q.schema.Record.parse(long, &ends);
    try t.expect(std.mem.endsWith(u8, changed.payload, "\x18\x80\xf6"));
    try t.expectEqualStrings("é" ** 128, changed.text);
    try t.expectError(error.BadRequest, c.replaceText(a, base, "Explain."));
    try t.expectError(error.BadRequest, c.replaceText(a, base, "x" ** 8193));
    var subject = id;
    subject[15] = 21;
    var proposal_id = id;
    proposal_id[15] = 22;
    const author = q.hash("personal-account");
    const actor = q.hash("reviewer");
    const p = c.Proposal{ .id = proposal_id, .subject = subject, .author = author, .document = reader.header.document, .revision = reader.header.revision, .node = id, .submitted_ms = 1, .reason = "Match the source verb", .before = base.contentHash(), .replacement = record };
    var appointment = c.Appointment{ .subject = subject, .reviewer = actor, .expires_ms = 10, .revoked = false };
    const approved = try c.Approval.approve(p, &query, &ends, appointment, actor, 2);
    const applied = try approved.apply(p.document, base, &ends);
    try t.expectEqualStrings("Prove", applied.text);
    try t.expectEqual(base.id, applied.id);
    try t.expectEqual(applied.contentHash(), (try approved.apply(p.document, applied, &ends)).contentHash());
    var other: [128]u8 = undefined;
    const divergent = try q.schema.Record.parse(try q.schema.writeRecord(&other, id, base.kind, "\xa2\x01\x80\x02\x63Why", &ends), &ends);
    try t.expectError(error.ReconciliationRequired, approved.apply(p.document, divergent, &ends));
    var stale = p;
    stale.revision[15] ^= 1;
    try t.expectError(error.SourceChanged, c.Approval.approve(stale, &query, &ends, appointment, actor, 2));
    stale = p;
    stale.before = q.hash("changed");
    try t.expectError(error.SourceChanged, c.Approval.approve(stale, &query, &ends, appointment, actor, 2));
    try t.expectError(error.Forbidden, c.Approval.approve(p, &query, &ends, appointment, actor, 10));
    appointment.revoked = true;
    try t.expectError(error.Forbidden, c.Approval.approve(p, &query, &ends, appointment, actor, 2));
    appointment.revoked = false;
    appointment.subject = id;
    try t.expectError(error.Forbidden, c.Approval.approve(p, &query, &ends, appointment, actor, 2));
    appointment.subject = subject;
    appointment.reviewer = author;
    try t.expectError(error.Forbidden, c.Approval.approve(p, &query, &ends, appointment, author, 2));
    const Mock = struct {
        base: FirestoreFixture,
        subject_id: q.Id,
        proposal: ?[]const u8 = null,
        decision: ?[]const u8 = null,
        staged: ?backend.catalog.Publication = null,
        digest: q.Hash = .{0} ** 32,
        revoked: bool = false,
        fn send(ctx: *anyopaque, alloc: std.mem.Allocator, r: backend.google.Request) !backend.google.Reply {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const fs = backend.firestore;
            const name = r.path[4 .. std.mem.indexOfScalar(u8, r.path, '?') orelse r.path.len];
            if (std.mem.indexOf(u8, name, "/reputation_counts/") != null) {
                const key = std.fmt.bytesToHex(q.hash("personal-account"), .lower);
                if (std.mem.endsWith(u8, name, &key)) return FirestoreFixture.reply(alloc, name, .{ .accepted_correction = try fs.Integer.from(alloc, 2), .verified_solution = try fs.Integer.from(alloc, 3) });
                if (std.mem.endsWith(u8, name, &key ++ "_01900000000070008000000000000015")) return FirestoreFixture.reply(alloc, name, .{ .verified_solution = try fs.Integer.from(alloc, 1) });
                return .{ .status = 404, .body = "" };
            }
            if (std.mem.endsWith(u8, r.path, ":runQuery")) {
                const payload = try std.json.parseFromSliceLeaky(std.json.Value, alloc, r.body.?, .{});
                const request = payload.object.get("structuredQuery").?.object;
                if (std.mem.eql(u8, request.get("from").?.array.items[0].object.get("collectionId").?.string, "corrections")) {
                    try t.expectEqualStrings("a+/=", payload.object.get("transaction").?.string);
                    try t.expectEqual(4, request.get("limit").?.integer);
                    const item = try std.json.parseFromSliceLeaky(std.json.Value, alloc, self.proposal.?, .{});
                    const selected = request.get("where").?.object.get("fieldFilter").?.object.get("value").?.object.get("stringValue").?.string;
                    try t.expectEqualStrings(item.object.get("fields").?.object.get("partition").?.object.get("stringValue").?.string, selected);
                    if (request.get("startAt")) |cursor| {
                        try t.expect(!cursor.object.get("before").?.bool);
                        try t.expectEqualStrings(item.object.get("name").?.string, cursor.object.get("values").?.array.items[0].object.get("referenceValue").?.string);
                        return .{ .status = 200, .body = "[]" };
                    }
                    return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(alloc, .{.{ .document = item }}, .{}) };
                }
                try t.expectEqualStrings("correction_approvals", request.get("from").?.array.items[0].object.get("collectionId").?.string);
                try t.expectEqual(257, request.get("limit").?.integer);
                try t.expect(request.get("startAt").?.object.get("before").?.bool);
                try t.expect(!request.get("endAt").?.object.get("before").?.bool);
                if (self.staged != null) try t.expectEqualStrings("a+/=", payload.object.get("transaction").?.string);
                const decision = self.decision orelse return .{ .status = 200, .body = "[]" };
                const item = try std.json.parseFromSliceLeaky(std.json.Value, alloc, decision, .{});
                return .{ .status = 200, .body = try std.json.Stringify.valueAlloc(alloc, .{.{ .document = item }}, .{}) };
            }
            if (self.staged) |target| {
                if (std.mem.indexOf(u8, name, "/publication_generations/") != null) return FirestoreFixture.reply(alloc, name, .{ .validated = fs.flag(true), .withdrawn = fs.flag(false), .publication = fs.text(try std.json.Stringify.valueAlloc(alloc, target, .{})), .correction_batch = fs.text(&std.fmt.bytesToHex(self.digest, .lower)) });
                if (std.mem.endsWith(u8, r.path, ":commit")) return FirestoreFixture.send(&self.base, alloc, r);
            }
            if (std.mem.indexOf(u8, name, "/document_subjects/") != null) return FirestoreFixture.reply(alloc, name, .{ .subject = fs.text(&std.fmt.bytesToHex(self.subject_id, .lower)) });
            if (std.mem.indexOf(u8, name, "/reviewer_appointments/") != null) return FirestoreFixture.reply(alloc, name, .{ .expires_ms = try fs.Integer.from(alloc, 4102444800000), .revoked = fs.flag(self.revoked) });
            if (std.mem.endsWith(u8, r.path, ":commit")) {
                const body = try std.json.parseFromSliceLeaky(std.json.Value, alloc, r.body.?, .{});
                const writes = body.object.get("writes").?.array.items;
                const is_approval = std.mem.indexOf(u8, writes[0].object.get("update").?.object.get("name").?.string, "/correction_approvals/") != null;
                if (is_approval) try checkAward(writes[1..], "accepted_correction") else try t.expectEqual(1, writes.len);
                try t.expect(!writes[0].object.get("currentDocument").?.object.get("exists").?.bool);
                const update = writes[0].object.get("update").?.object;
                const path = update.get("name").?.string;
                const target = if (std.mem.indexOf(u8, path, "/corrections/") != null) &self.proposal else &self.decision;
                try t.expect(target.* == null);
                target.* = try std.json.Stringify.valueAlloc(alloc, .{ .name = path, .fields = update.get("fields").?, .updateTime = "v1" }, .{});
                self.base.commits += 1;
                return .{ .status = 200, .body = "{\"commitTime\":\"ok\"}" };
            }
            if (std.mem.indexOf(u8, name, "/corrections/") != null or std.mem.indexOf(u8, name, "/correction_approvals/") != null) {
                const saved_doc = if (std.mem.indexOf(u8, name, "/corrections/") != null) self.proposal else self.decision;
                return if (saved_doc) |body| .{ .status = 200, .body = body } else .{ .status = 404, .body = "" };
            }
            return FirestoreFixture.send(&self.base, alloc, r);
        }
    };
    var fixture = Fixture{};
    fixture.book.store(true, .release);
    const publication = (try Fixture.current(&fixture, a, "member", p.document)).?;
    var mock = Mock{ .base = .{ .candidate = publication, .active = true }, .subject_id = subject };
    const store = backend.Corrections{ .db = .{ .project = "quill", .transport = .{ .context = &mock, .send = Mock.send } } };
    try store.submit(a, author, p, &query);
    try store.submit(a, author, p, &query);
    const waiting = try store.pending(a, actor, p.document, p.revision, p.subject, null);
    try t.expectEqual(1, waiting.items.len);
    try t.expectEqualSlices(u8, p.replacement, waiting.items[0].replacement);
    try t.expectEqual(0, (try store.pending(a, author, p.document, p.revision, p.subject, null)).items.len);
    try t.expectEqual(0, (try store.pending(a, actor, p.document, p.revision, p.subject, p.id)).items.len);
    try t.expectError(error.Forbidden, store.pending(a, actor, p.document, p.revision, id, null));
    mock.revoked = true;
    try t.expectError(error.Forbidden, store.pending(a, actor, p.document, p.revision, p.subject, null));
    mock.revoked = false;
    var edited = p;
    edited.reason = "different";
    try t.expectError(error.Conflict, store.submit(a, author, edited, &query));
    try t.expectError(error.Forbidden, store.approve(a, author, p.id, &query));
    mock.revoked = true;
    try t.expectError(error.Forbidden, store.approve(a, actor, p.id, &query));
    mock.revoked = false;
    mock.base.revoked = true;
    try t.expectError(error.Forbidden, store.approve(a, actor, p.id, &query));
    mock.base.revoked = false;
    mock.subject_id = id;
    try t.expectError(error.Forbidden, store.approve(a, actor, p.id, &query));
    mock.subject_id = subject;
    try store.approve(a, actor, p.id, &query);
    try store.approve(a, actor, p.id, &query);
    try t.expectError(error.Conflict, store.approve(a, q.hash("second reviewer"), p.id, &query));
    try t.expectEqual(2, mock.base.commits);
    const saved = (try store.approved(a, p.document, p.revision, id)).?;
    try t.expectEqualStrings("Prove", (try saved.apply(p.document, base, &ends)).text);
    try t.expectEqual(0, (try store.pending(a, actor, p.document, p.revision, p.subject, null)).items.len);
    const batch = (try store.batch(a, p.document, p.revision)).?;
    try t.expectEqual(1, batch.decisions.len);
    try t.expectEqualSlices(u8, p.replacement, batch.decisions[0].proposal.replacement);
    try t.expectError(error.InvalidResponse, store.batch(a, p.document, subject));
    var staged = publication;
    staged.revision = subject;
    staged.state = .corrected;
    staged.artifact.digest = q.hash("corrected artifact");
    staged.search.digest = q.hash("corrected search");
    mock.staged = staged;
    var publications = backend.cloud_catalog.Publications{ .allocator = t.allocator, .db = store.db };
    const api = publications.catalogApi();
    const expected = backend.catalog.Expectation{ .revision = p.revision, .search = publication.search.digest };
    try t.expectError(error.ReconciliationRequired, api.commit(api.context, "operator", expected, staged));
    try t.expectEqual(2, mock.base.commits);
    mock.digest = batch.digest;
    try api.commit(api.context, "operator", expected, staged);
    try t.expectEqual(3, mock.base.commits);
    mock.staged = null;
    // Exercise transport decoding and authentication against the same durable
    // proposal. A retry receives a fresh server time but must not alter it.
    var app = backend.App{
        .authority = .{ .context = &fixture, .verify = Fixture.verify, .membership = Fixture.membership },
        .publications = .{ .context = &fixture, .list = Fixture.list, .current = Fixture.current, .commit = Fixture.commit },
        .objects = .{ .context = &fixture, .read = Fixture.read },
        .max_range = 16 << 20,
        .corrections = store,
        .reputation = .{ .db = store.db, .weights = .{ .accepted_correction = 3, .verified_solution = 5 } },
    };
    var debug: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer t.expect(debug.deinit() == .ok) catch @panic("correction server leak");
    var server = try httpz.Server(*backend.App).init(debug.allocator(), .{ .address = .localhost(0), .workers = .{ .count = 1, .min_conn = 1, .max_conn = 4 }, .thread_pool = .{ .count = 1, .backlog = 4 } }, &app);
    defer server.deinit();
    try backend.App.routes(&server);
    const listener = try server.listenInNewThread();
    defer {
        server.stop();
        listener.join();
    }
    var address: std.net.Address = undefined;
    var len: std.posix.socklen_t = @sizeOf(std.net.Address);
    try std.posix.getsockname(server._listener orelse return error.ListenFailed, &address.any, &len);
    const path = "/v1/documents/01900000000070008000000000000001/revisions/01900000000070008000000000000017/corrections/01900000000070008000000000000016";
    const auth = "Authorization: Bearer fixture\r\n";
    try expectResponse(address, "/v1/reputation", "", 401, "Unauthorized");
    try expectResponse(address, "/v1/reputation", auth, 200, "\"points\":21");
    try expectResponse(address, "/v1/reputation?subject=01900000000070008000000000000015", auth, 200, "\"points\":5");
    try expectResponse(address, "/v1/reputation?subject=01900000000070008000000000000016", auth, 200, "\"points\":0");
    try expectResponse(address, "/v1/reputation?subject=invalid", auth, 400, "BadRequest");
    const hex = std.fmt.bytesToHex;
    var encoded: [256]u8 = undefined;
    const body = try std.json.Stringify.valueAlloc(a, .{ .subject = &hex(subject, .lower), .node = &hex(id, .lower), .reason = p.reason, .before = &hex(p.before, .lower), .record = std.base64.standard.Encoder.encode(&encoded, record) }, .{});
    try expectMethod(address, "PUT", path, "", body, 401, "Unauthorized");
    try expectMethod(address, "PUT", path, auth, "{}", 400, "BadRequest");
    try expectMethod(address, "PUT", path, auth, body, 204, "no-store");
    const plain = try std.json.Stringify.valueAlloc(a, .{ .subject = &hex(subject, .lower), .node = &hex(id, .lower), .reason = p.reason, .before = &hex(p.before, .lower), .text = "Prove" }, .{});
    try expectMethod(address, "PUT", path, auth, plain, 204, "no-store");
    const mixed = try std.fmt.allocPrint(a, "{s},\"record\":\"\"}}", .{plain[0 .. plain.len - 1]});
    try expectMethod(address, "PUT", path, auth, mixed, 400, "BadRequest");
    const queue = "/v1/documents/01900000000070008000000000000001/revisions/01900000000070008000000000000017/corrections?subject=01900000000070008000000000000015";
    const access = "/v1/documents/01900000000070008000000000000001/revisions/01900000000070008000000000000017/corrections?access=1";
    try expectResponse(address, access, auth, 200, "\"subject\":\"01900000000070008000000000000015\"");
    try expectResponse(address, access ++ "&node=01900000000070008000000000000005", auth, 200, "\"reviewer\":true");
    try expectResponse(address, access ++ "&cursor=1", auth, 400, "BadRequest");
    try expectResponse(address, queue, auth, 200, "\"items\":[]");
    try expectRequest(address, path ++ "/approve", auth, "", 403, "Forbidden");
}

test "approved replacements rebuild deterministic immutable revisions with fresh indexes" {
    const q = @import("quilldoc");
    const rebuild = backend.rebuild;
    const pack = rebuild.pack;
    const c = backend.corrections;
    const t = std.testing;
    const a = t.allocator;
    const ids = comptime blk: {
        var values: [10]q.Id = undefined;
        for (&values, 0..) |*id, i| id.* = .{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, i + 1 };
        break :blk values;
    };
    const metadata = q.writer.Metadata{ .root = ids[2], .title = "Arithmetic", .authors = &.{}, .edition = "1", .language = "en", .rights = "Synthetic", .indexes = undefined, .sources = &.{.{ .id = 1, .digest = q.hash("source"), .media_type = "application/pdf", .label = "Math", .uri = null }} };
    var root: [128]u8 = undefined;
    var problem: [128]u8 = undefined;
    var other: [128]u8 = undefined;
    var patch: [128]u8 = undefined;
    var patch2: [128]u8 = undefined;
    const inputs = [_]pack.Input{
        .{ .record = try pack.record(a, &root, ids[2], .document, &.{ ids[3], ids[4] }, "", &.{}) },
        .{ .record = try q.schema.writeRecord(&problem, ids[3], .problem, "\xa4\x01\x80\x02\x63Add\x03\x61" ++ "7" ++ "\x10\x80", &.{}), .scopes = &.{ids[2]}, .anchors = &.{.{ .page = .{ .source = 1, .ordinal = 3 } }} },
        .{ .record = try pack.record(a, &other, ids[4], .paragraph, &.{}, "See page 1", &.{}), .passage = "chapter/note" },
    };
    defer a.free(inputs[0].record);
    defer a.free(inputs[2].record);
    const replacements = [_][]const u8{
        try q.schema.writeRecord(&patch, ids[3], .problem, "\xa4\x01\x80\x02\x68Subtract\x03\x61" ++ "8" ++ "\x10\x80", &.{}),
        try pack.record(a, &patch2, ids[4], .paragraph, &.{}, "See page 2", &.{}),
    };
    var dir: [4096]u8 = undefined;
    defer a.free(replacements[1]);
    var original: [8192]u8 = undefined;
    var output: [8192]u8 = undefined;
    var retry: [8192]u8 = undefined;
    const scratch = try a.alloc(u8, 8 << 20);
    defer a.free(scratch);
    var writer = q.writer.Writer{ .allocator = a, .document = ids[0], .revision = ids[1], .output = &original, .directory = &dir };
    const previous = try pack.initial(&writer, metadata, &inputs, scratch, .{});
    const saved = q.hash(previous);
    var decisions: [2]c.Approval = undefined;
    for (&decisions, 0..) |*approval, i| {
        const base = try q.schema.Record.parse(inputs[1 + i].record, &.{});
        approval.* = .{ .reviewer = q.hash("reviewer"), .reviewed_ms = 2, .proposal = .{ .id = ids[5 + i], .document = ids[0], .revision = ids[1], .author = q.hash("author"), .subject = ids[7], .node = base.id, .before = base.contentHash(), .submitted_ms = 1, .reason = "Source check", .replacement = replacements[i] } };
    }
    const draft = q.writer.Writer{ .allocator = a, .document = ids[0], .revision = ids[8], .output = &output, .directory = &dir };
    writer = draft;
    const bytes = try rebuild.corrected(&writer, metadata, &inputs, previous, &decisions, scratch, .{});
    try rebuild.verify(a, previous, bytes, &.{ decisions[1], decisions[0] }, scratch, .{});
    try t.expectError(error.ReconciliationRequired, rebuild.verify(a, previous, bytes, decisions[0..1], scratch, .{}));
    try t.expectEqual(saved, q.hash(previous));
    try q.validate.bound(bytes, previous, .{ .document = ids[0], .revision = ids[8], .source = q.hash("source") }, scratch, .{});
    writer = draft;
    writer.output = &retry;
    try t.expectEqualSlices(u8, bytes, try rebuild.corrected(&writer, metadata, &inputs, previous, &.{ decisions[1], decisions[0] }, scratch, .{}));
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(bytes), .{}, &.{});
    defer reader.deinit();
    const memory = try a.alloc(u8, 1 << 20);
    defer a.free(memory);
    var query = try q.query.Query.init(&reader, memory, scratch, .{});
    try t.expectEqual(0, (try query.problems(ids[2], "7")).len);
    try t.expectEqualStrings("Subtract", (try query.problems(ids[2], "8"))[0].text);
    try t.expectEqualStrings("See page 2", (try query.passage("chapter/note"))[0].text());
    try t.expectEqual(@as(?u32, 3), try query.sourceOrdinal(ids[3], q.hash("source")));
    const mapping = (try query.mapping(ids[1], ids[3])).?;
    try t.expectEqual(.replaced, mapping.kind);
    var targets = mapping.replacements.children();
    try t.expectEqualSlices(u8, &ids[3], (try targets.next()).body);
    try t.expect(try query.mapping(ids[1], ids[2]) == null);
    writer = draft;
    writer.output = &retry;
    try t.expectError(error.Conflict, rebuild.corrected(&writer, metadata, &inputs, previous, &.{ decisions[0], decisions[0] }, scratch, .{}));
    var drift = inputs;
    drift[2].record = replacements[1];
    try t.expectError(error.ReconciliationRequired, rebuild.corrected(&writer, metadata, &drift, previous, decisions[0..1], scratch, .{}));
    writer = draft;
    writer.output = &retry;
    drift = inputs;
    drift[1].anchors = &.{.{ .page = .{ .source = 1, .ordinal = 4 } }};
    try t.expectError(error.ReconciliationRequired, rebuild.corrected(&writer, metadata, &drift, previous, &decisions, scratch, .{}));
    writer = draft;
    writer.output = &retry;
    var changed_metadata = metadata;
    changed_metadata.rights = "different";
    try t.expectError(error.SourceChanged, rebuild.corrected(&writer, changed_metadata, &inputs, previous, &decisions, scratch, .{}));
}

test "solution keys capture shared instructions, both parts and the figure from a pinned edition" {
    const q = @import("quilldoc");
    const s = backend.solutions;
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var reader = try q.reader.Reader.open(a, q.reader.Source.bytes(@embedFile("exercise")), .{}, &.{});
    defer reader.deinit();
    var query = try q.query.Query.init(&reader, try a.alloc(u8, 1 << 20), try a.alloc(u8, 1 << 20), .{});
    var id = reader.header.document;
    id[15] = 6;
    var refs: [4]s.Reference = undefined;
    const policy = q.hash("policy");
    try t.expectError(error.ResourceLimit, s.resolve(&query, id, .hunter, policy, refs[0..3]));
    const req = try s.resolve(&query, id, .hunter, policy, &refs);
    try t.expectEqual(4, req.dependencies.len);
    const exercise = try query.exercise(id);
    try t.expectEqual(exercise.statement.contentHash(), req.problem.content);
    try t.expectEqual(exercise.instructions[0].contentHash(), refs[0].content);
    for (exercise.descendants, refs[1..]) |record, ref| {
        try t.expectEqual(record.id, ref.node);
        try t.expectEqual(record.contentHash(), ref.content);
    }
    try t.expectError(error.ParentProblemRequired, s.resolve(&query, refs[1].node, .hunter, policy, &refs));
    const key = try (try req.input()).key();
    for (&refs) |*ref| {
        ref.content[0] ^= 1;
        try t.expect(!std.mem.eql(u8, &key, &try (try req.input()).key()));
        ref.content[0] ^= 1;
    }
}
