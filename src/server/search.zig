const std = @import("std");
const q = @import("quilldoc");
const httpz = @import("httpz");
const assignment = @import("assignment");
const catalog = @import("../catalog/publication.zig");
const storage = @import("../storage/artifacts.zig");

const Source = struct {
    store: storage.Store,
    artifact: catalog.Artifact,
    budget: usize = 128,
    bytes: usize = 32 << 20,

    fn read(ptr: *const anyopaque, offset: u64, dst: []u8) q.reader.Source.Error!usize {
        const self: *Source = @ptrCast(@alignCast(@constCast(ptr)));
        if (self.budget == 0 or dst.len > self.bytes) return error.Io;
        self.budget -= 1;
        self.bytes -= dst.len;
        self.store.range(self.artifact, offset, dst) catch |err| switch (err) {
            error.SourceChanged => return error.RevisionChanged,
            else => return error.Io,
        };
        return dst.len;
    }
};

const Request = struct { query: []const u8, namespace: ?[]const u8 = null, scope: ?[]const u8 = null };
const Result = struct { node: []const u8, scope: ?[]const u8, start: u32, end: u32 };

pub fn resolve(store: storage.Store, publication: catalog.Publication, req: *httpz.Request, res: *httpz.Response) !void {
    const body = req.body() orelse return error.BadRequest;
    if (body.len > 16384) return error.BadRequest;
    const params = std.json.parseFromSliceLeaky(Request, req.arena, body, .{}) catch return error.BadRequest;
    const parsed = assignment.parse(params.query) catch return error.BadRequest;
    if (parsed == .text) return error.NotStructural;
    const namespace = params.namespace orelse "";
    if ((parsed == .page or (parsed == .problems and parsed.problems.page != null)) and namespace.len == 0) return error.BadRequest;
    q.index.checkLabel(namespace) catch return error.BadRequest;
    var scope: ?q.Id = null;
    if (params.scope) |value| {
        if (value.len != 32 or parsed != .problems or parsed.problems.page != null) return error.BadRequest;
        var id: q.Id = undefined;
        _ = std.fmt.hexToBytes(&id, value) catch return error.BadRequest;
        if (!q.validId(id)) return error.BadRequest;
        scope = id;
    }
    const a = req.arena;
    var source = Source{ .store = store, .artifact = publication.artifact };
    var reader = try q.reader.Reader.open(a, .{ .size = source.artifact.bytes, .context = &source, .readFn = Source.read }, .{}, &.{});
    defer reader.deinit();
    const arena = try a.alloc(u8, 16 << 20);
    const scratch = try a.alloc(u8, (4 << 20) + (64 << 10));
    var query = try q.query.Query.init(&reader, arena, scratch, .{ .references = 8192, .nodes = 2048 });
    var hits: [256]assignment.Hit = undefined;
    const records = try assignment.resolve(&query, .{ .document = publication.document, .revision = publication.revision, .namespace = namespace, .scope = scope, .scenes = publication.scenes }, parsed, &hits);
    const results = try a.alloc(Result, records.len);
    for (records, results) |hit, *result| {
        result.* = .{ .node = try a.dupe(u8, &std.fmt.bytesToHex(hit.node, .lower)), .start = hit.start, .end = hit.end, .scope = if (hit.scope) |parent| try a.dupe(u8, &std.fmt.bytesToHex(parent, .lower)) else null };
    }
    try res.json(.{ .document = &std.fmt.bytesToHex(publication.document, .lower), .revision = &std.fmt.bytesToHex(publication.revision, .lower), .requires_original = publication.requiresOriginal(), .matches = results }, .{});
}
