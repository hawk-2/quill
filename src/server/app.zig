const std = @import("std");
const httpz = @import("httpz");
const q = @import("quilldoc");
const auth = @import("../auth/policy.zig");
const catalog = @import("../catalog/publication.zig");
const storage = @import("../storage/artifacts.zig");

pub const App = struct {
    authority: auth.Authority,
    publications: catalog.Catalog,
    objects: storage.Store,
    max_range: usize,

    pub fn routes(server: *httpz.Server(*App)) !void {
        var router = try server.router(.{});
        router.get("/v1/documents/:document", describe, .{});
        router.get("/v1/documents/:document/revisions/:revision/content", content, .{});
        router.get("/v1/documents/:document/revisions/:revision/original", original, .{});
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

    fn serve(self: *App, req: *httpz.Request, res: *httpz.Response, kind: enum { metadata, content, original }) !void {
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

fn parseId(input: ?[]const u8) !q.Id {
    const s = input orelse return error.BadRequest;
    if (s.len != 32) return error.BadRequest;
    var id: q.Id = undefined;
    _ = std.fmt.hexToBytes(&id, s) catch return error.BadRequest;
    if (!q.validId(id)) return error.BadRequest;
    return id;
}

fn failure(res: *httpz.Response, err: anyerror) !void {
    const status: u16 = switch (err) {
        error.BadRequest => 400,
        error.Unauthorized => 401,
        error.Forbidden => 403,
        error.NotFound => 404,
        error.SourceChanged => 412,
        error.BadRange => 416,
        else => 503,
    };
    res.status = status;
    if (status == 401) res.header("WWW-Authenticate", "Bearer");
    try res.json(.{ .code = if (status == 503) "Unavailable" else @errorName(err) }, .{});
}
