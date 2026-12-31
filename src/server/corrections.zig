const std = @import("std");
const q = @import("quilldoc");
const httpz = @import("httpz");
const catalog = @import("../catalog/publication.zig");
const Corrections = @import("../storage/corrections.zig").Corrections;
const Store = @import("../storage/artifacts.zig").Store;
const parseId = @import("app.zig").parseId;
const base64 = std.base64.standard;

const Input = struct {
    subject: []const u8,
    node: []const u8,
    before: []const u8,
    reason: []const u8,
    record: []const u8,
};

pub fn serve(api: Corrections, store: Store, uid: []const u8, publication: catalog.Publication, req: *httpz.Request, res: *httpz.Response) !void {
    if (!publication.original_display or publication.original == null) return error.Forbidden;
    const a = req.arena;
    const id = try parseId(req.param("correction"));
    const actor = q.hash(uid);
    var query = try @import("document.zig").open(a, store, publication);
    defer query.reader.deinit();
    if (req.method == .POST) {
        if (req.body()) |raw| if (raw.len != 0) return error.BadRequest;
        try api.approve(a, actor, id, &query);
    } else {
        const raw = req.body() orelse return error.BadRequest;
        if (raw.len > 128 << 10) return error.BadRequest;
        const input = std.json.parseFromSliceLeaky(Input, a, raw, .{}) catch return error.BadRequest;
        var before: q.Hash = undefined;
        if (input.before.len != 64) return error.BadRequest;
        _ = std.fmt.hexToBytes(&before, input.before) catch return error.BadRequest;
        const replacement = try a.alloc(u8, base64.Decoder.calcSizeForSlice(input.record) catch return error.BadRequest);
        base64.Decoder.decode(replacement, input.record) catch return error.BadRequest;
        _ = q.schema.Record.parse(replacement, try a.alloc(u32, 4096)) catch return error.BadRequest;
        try api.submit(a, actor, .{ .id = id, .document = publication.document, .revision = publication.revision, .subject = try parseId(input.subject), .node = try parseId(input.node), .before = before, .replacement = replacement, .reason = input.reason, .submitted_ms = std.time.milliTimestamp(), .author = actor }, &query);
    }
    res.status = 204;
}
