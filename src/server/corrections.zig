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
    const actor = q.hash(uid);
    var query = try @import("document.zig").open(a, store, publication);
    defer query.reader.deinit();
    if (req.method == .GET) {
        const params = try req.query();
        const subject = try parseId(params.get("subject"));
        const after = if (params.get("cursor")) |cursor| try parseId(cursor) else null;
        const page = try api.pending(a, actor, publication.document, publication.revision, subject, after);
        const View = struct { id: []const u8, node: []const u8, reason: []const u8, record: []const u8, before: []const u8, source_ordinal: ?u32, submitted_ms: i64 };
        const views = try a.alloc(View, page.items.len);
        const ends = try a.alloc(u32, 4096);
        for (page.items, views) |p, *view| {
            try p.validateBase(&query, ends);
            const dst = try a.alloc(u8, base64.Encoder.calcSize(p.replacement.len));
            view.* = .{ .id = try a.dupe(u8, &std.fmt.bytesToHex(p.id, .lower)), .node = try a.dupe(u8, &std.fmt.bytesToHex(p.node, .lower)), .reason = p.reason, .record = base64.Encoder.encode(dst, p.replacement), .before = try a.dupe(u8, &std.fmt.bytesToHex(p.before, .lower)), .source_ordinal = try query.sourceOrdinal(p.node, publication.original.?.digest), .submitted_ms = p.submitted_ms };
        }
        const next: ?[]const u8 = if (page.next) |cursor| try a.dupe(u8, &std.fmt.bytesToHex(cursor, .lower)) else null;
        return res.json(.{ .items = views, .next = next, .requires_original = true }, .{});
    }
    const id = try parseId(req.param("correction"));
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
