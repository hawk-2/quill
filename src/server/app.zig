const jobs_api = @import("../worker/jobs.zig");
const std = @import("std");
const httpz = @import("httpz");
const q = @import("quilldoc");
const auth = @import("../auth/policy.zig");
const catalog = @import("../catalog/publication.zig");
const storage = @import("../storage/artifacts.zig");

pub const App = struct {
    pub fn listen(self: *App, a: std.mem.Allocator, address: httpz.Config.AddressConfig) !void {
        var server = try httpz.Server(*App).init(a, .{
            .address = address,
            .workers = .{ .count = 2, .min_conn = 2, .max_conn = 32, .retain_allocated_bytes = 65536 },
            .thread_pool = .{ .count = 4, .backlog = 32 },
            .request = .{ .buffer_size = 16384, .max_body_size = 128 << 10, .max_header_count = 48, .max_query_count = 16 },
            .timeout = .{ .request = 30, .keepalive = 10, .request_count = 128 },
        }, self);
        defer server.deinit();
        try App.routes(&server);
        try server.listen();
    }
    authority: auth.Authority,
    publications: catalog.Catalog,
    objects: storage.Store,
    max_range: usize,
    jobs: ?jobs_api.Api = null,
    accounts: ?@import("../auth/accounts.zig").Api = null,
    reputation: ?@import("../storage/reputation.zig").Ledger = null,
    solutions: ?@import("../solutions/community.zig").Api = null,
    annotations: ?@import("../collaboration/annotations.zig").Api = null,
    corrections: ?@import("../storage/corrections.zig").Corrections = null,

    fn approveRequest(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.membership(req, res, .approve) catch |err| try failure(res, err);
    }
    fn revokeRequest(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.membership(req, res, .revoke) catch |err| try failure(res, err);
    }
    fn reviewerRequest(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.membership(req, res, .reviewer) catch |err| try failure(res, err);
    }
    fn reputationRequest(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.reputationSummary(req, res) catch |err| try failure(res, err);
    }
    fn reputationSummary(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        res.header("Cache-Control", "private, no-store, no-transform");
        const principal = try self.authority.authenticate(req.arena, req.header("authorization"), std.time.timestamp());
        const ledger = self.reputation orelse return error.NotFound;
        const params = try req.query();
        const subject = if (params.get("subject")) |raw| try parseId(raw) else null;
        try res.json(try ledger.summary(req.arena, q.hash(principal.uid), subject), .{});
    }
    fn membership(self: *App, req: *httpz.Request, res: *httpz.Response, comptime action: enum { approve, revoke, reviewer }) !void {
        res.header("Cache-Control", "private, no-store, no-transform");
        const principal = try self.authority.authenticate(req.arena, req.header("authorization"), std.time.timestamp());
        if (!principal.membership.administrator) return error.Forbidden;
        const api = self.accounts orelse return error.NotFound;
        const raw = req.body() orelse return error.BadRequest;
        if (raw.len > 1024) return error.BadRequest;
        const accounts_api = @import("../auth/accounts.zig");
        const Input = switch (action) {
            .approve => accounts_api.Approval,
            .revoke => accounts_api.Revocation,
            .reviewer => accounts_api.Reviewer,
        };
        const input = std.json.parseFromSliceLeaky(Input, req.arena, raw, .{}) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.BadRequest,
        };
        if (action == .reviewer) {
            try api.reviewer(api.context, req.arena, principal.uid, input);
            res.status = 204;
            return;
        }
        if (action == .revoke) {
            try api.revoke(api.context, req.arena, principal.uid, input);
            res.status = 204;
            return;
        }
        const id = try api.approve(api.context, req.arena, principal.uid, input);
        try res.json(.{ .user_id = id }, .{});
    }
    fn jobRequest(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.job(req, res) catch |err| try failure(res, err);
    }
    fn job(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        res.header("Cache-Control", "private, no-store, no-transform");
        const principal = try self.authority.authenticate(req.arena, req.header("authorization"), std.time.timestamp());
        if (!principal.membership.operator and !principal.membership.administrator) return error.Forbidden;
        const api = self.jobs orelse return error.Unavailable;
        const raw = req.param("job") orelse return error.BadRequest;
        if (raw.len != 64 or (req.body() orelse "").len != 0) return error.BadRequest;
        var key: q.Hash = undefined;
        _ = std.fmt.hexToBytes(&key, raw) catch return error.BadRequest;
        const action: jobs_api.Action = switch (req.method) {
            .GET => .status,
            .PUT => .enqueue,
            .DELETE => .cancel,
            else => return error.BadRequest,
        };
        const record = try api.perform(api.context, req.arena, principal.uid, key, action);
        try res.json(.{ .id = &std.fmt.bytesToHex(key, .lower), .state = @tagName(record.state), .stage = @tagName(record.input.stage), .attempts = record.attempts, .failure = if (record.failure) |f| @tagName(f) else null }, .{});
    }
    fn list(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.listPage(req, res) catch |err| try failure(res, err);
    }
    fn listPage(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        res.header("Cache-Control", "private, no-store, no-transform");
        const principal = try self.authority.authenticate(req.arena, req.header("authorization"), std.time.timestamp());
        const params = try req.query();
        const limit = std.fmt.parseInt(u8, params.get("limit") orelse "10", 10) catch return error.BadRequest;
        if (limit == 0 or limit > 25) return error.BadRequest;
        const cursor = params.get("cursor");
        if (cursor) |s| if (s.len == 0 or s.len > 2048) return error.BadRequest;
        const page = try self.publications.list(self.publications.context, req.arena, principal.uid, limit, cursor);
        if (page.items.len > limit) return error.InvalidResponse;
        const Summary = struct { document: []const u8, revision: []const u8, title: []const u8, edition: []const u8, verification: []const u8, requires_original: bool, original_available: bool };
        const out = try req.arena.alloc(Summary, page.items.len);
        for (page.items, out) |p, *item| {
            try p.readable();
            item.* = .{ .document = try req.arena.dupe(u8, &std.fmt.bytesToHex(p.document, .lower)), .revision = try req.arena.dupe(u8, &std.fmt.bytesToHex(p.revision, .lower)), .title = p.title, .edition = p.edition, .verification = @tagName(p.state), .requires_original = p.requiresOriginal(), .original_available = p.original_display and p.original != null };
        }
        return res.json(.{ .items = out, .next = page.next }, .{});
    }

    pub fn routes(server: *httpz.Server(*App)) !void {
        var router = try server.router(.{});
        router.post("/v1/memberships/revoke", revokeRequest, .{});
        router.post("/v1/reviewer-appointments", reviewerRequest, .{});
        router.post("/v1/memberships/approve", approveRequest, .{});
        router.get("/v1/jobs/:job", jobRequest, .{});
        router.put("/v1/jobs/:job", jobRequest, .{});
        router.delete("/v1/jobs/:job", jobRequest, .{});
        router.get("/v1/reputation", reputationRequest, .{});
        router.get("/v1/documents", list, .{});
        router.get("/v1/documents/:document", describe, .{});
        router.get("/v1/documents/:document/revisions/:revision/corrections", correction, .{});
        const changes = "/v1/documents/:document/revisions/:revision/corrections/:correction";
        router.put(changes, correction, .{});
        router.post(changes ++ "/approve", correction, .{});
        const answers = "/v1/documents/:document/revisions/:revision/problems/:problem/solutions";
        router.get(answers, solution, .{});
        router.put(answers ++ "/:solution", solution, .{});
        router.post(answers ++ "/:solution/review", solution, .{});
        router.post(answers ++ "/:solution/report", solution, .{});
        router.post(answers ++ "/:solution/vote", solution, .{});
        router.post(answers ++ "/:solution/moderate", solution, .{});
        const notes = "/v1/documents/:document/revisions/:revision/annotations";
        router.get(notes, annotation, .{});
        router.put(notes ++ "/:annotation", annotation, .{});
        router.delete(notes ++ "/:annotation", annotation, .{});
        router.post("/v1/documents/:document/revisions/:revision/search", search, .{});
        router.get("/v1/documents/:document/revisions/:revision/content", content, .{});
        router.get("/v1/documents/:document/revisions/:revision/original", original, .{});
    }

    fn correction(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .corrections) catch |err| try failure(res, err);
    }
    fn solution(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .solutions) catch |err| try failure(res, err);
    }
    fn annotation(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .annotations) catch |err| try failure(res, err);
    }
    fn search(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .search) catch |err| try failure(res, err);
    }
    fn describe(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .metadata) catch |err| try failure(res, err);
    }
    fn content(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .content) catch |err| try failure(res, err);
    }
    fn original(self: *App, req: *httpz.Request, res: *httpz.Response) !void {
        self.serve(req, res, .original) catch |err| try failure(res, err);
    }

    fn serve(self: *App, req: *httpz.Request, res: *httpz.Response, kind: enum { metadata, content, original, search, annotations, solutions, corrections }) !void {
        res.header("Cache-Control", "private, no-store, no-transform");
        res.header("X-Content-Type-Options", "nosniff");
        const principal = try self.authority.authenticate(req.arena, req.header("authorization"), std.time.timestamp());
        const document = try parseId(req.param("document"));
        const publication = (try self.publications.current(self.publications.context, req.arena, principal.uid, document)) orelse return error.NotFound;
        if (!std.mem.eql(u8, &document, &publication.document)) return error.InvalidArtifact;
        try publication.readable();
        if (kind == .metadata) {
            return res.json(.{
                .document = &std.fmt.bytesToHex(document, .lower),
                .revision = &std.fmt.bytesToHex(publication.revision, .lower),
                .title = publication.title,
                .edition = publication.edition,
                .verification = @tagName(publication.state),
                .requires_original = publication.requiresOriginal(),
                .original_available = publication.original_display and publication.original != null,
                .blake3 = &std.fmt.bytesToHex(publication.artifact.digest, .lower),
                .search_generation = &std.fmt.bytesToHex(publication.search.digest, .lower),
            }, .{});
        }
        const revision = try parseId(req.param("revision"));
        if (!std.mem.eql(u8, &revision, &publication.revision)) return error.SourceChanged;
        if (kind == .corrections) return @import("corrections.zig").serve(self.corrections orelse return error.NotFound, self.objects, principal.uid, publication, req, res);
        if (kind == .solutions) return @import("solutions.zig").serve(self.solutions orelse return error.NotFound, self.objects, principal.uid, publication, req, res);
        if (kind == .annotations) return @import("annotations.zig").serve(self.annotations orelse return error.NotFound, self.objects, principal.uid, publication, req, res);
        if (kind == .search) return @import("search.zig").resolve(self.objects, publication, req, res);
        const artifact = if (kind == .original) blk: {
            if (!publication.original_display) return error.NotFound;
            break :blk publication.original orelse return error.NotFound;
        } else publication.artifact;
        try artifact.check();
        const etag = try std.fmt.allocPrint(req.arena, "\"{s}-{d}\"", .{ std.fmt.bytesToHex(artifact.digest, .lower), artifact.generation });
        if (req.header("if-match")) |expected| if (!std.mem.eql(u8, etag, expected)) return error.SourceChanged;
        const range = storage.Range.parse(req.header("range"), artifact.bytes, self.max_range) catch |err| {
            res.header("Content-Range", try std.fmt.allocPrint(req.arena, "bytes */{d}", .{artifact.bytes}));
            return err;
        };
        const bytes = try req.arena.alloc(u8, @intCast(range.last - range.first + 1));
        try self.objects.range(artifact, range.first, bytes);
        const description = try std.fmt.allocPrint(req.arena, "bytes {d}-{d}/{d}", .{ range.first, range.last, artifact.bytes });
        res.status = 206;
        res.header("Content-Range", description);
        res.header("Accept-Ranges", "bytes");
        res.header("ETag", etag);
        res.header("Content-Type", "application/octet-stream");
        res.body = bytes;
    }
};

pub fn parseId(input: ?[]const u8) !q.Id {
    const s = input orelse return error.BadRequest;
    if (s.len != 32) return error.BadRequest;
    var id: q.Id = undefined;
    _ = std.fmt.hexToBytes(&id, s) catch return error.BadRequest;
    if (!q.validId(id)) return error.BadRequest;
    return id;
}

fn failure(res: *httpz.Response, err: anyerror) !void {
    const status: u16 = switch (err) {
        error.BadRequest, error.InvalidSolution, error.InvalidAnchor, error.InvalidAnnotation, error.InvalidCorrection, error.StructuralEdit => 400,
        error.Unauthorized => 401,
        error.Forbidden => 403,
        error.NotFound => 404,
        error.Conflict => 409,
        error.SourceChanged, error.RevisionChanged, error.RevisionMismatch => 412,
        error.BadRange => 416,
        error.NotStructural, error.ResourceLimit, error.QueryLimit => 422,
        else => 503,
    };
    res.status = status;
    if (status == 401) res.header("WWW-Authenticate", "Bearer");
    try res.json(.{ .code = if (status == 503) "Unavailable" else @errorName(err) }, .{});
}
