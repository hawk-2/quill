const edits = @import("../collaboration/corrections.zig");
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
    record: ?[]const u8 = null,
    text: ?[]const u8 = null,
};

pub fn serve(api: Corrections, store: Store, uid: []const u8, publication: catalog.Publication, req: *httpz.Request, res: *httpz.Response) !void {
    if (!publication.original_display or publication.original == null) return error.Forbidden;
    const a = req.arena;
    const actor = q.hash(uid);
    var query = try @import("document.zig").open(a, store, publication);
    defer query.reader.deinit();
    if (req.method == .GET) {
        const params = try req.query();
        if (params.get("access")) |flag| {
            if (!std.mem.eql(u8, flag, "1") or params.get("subject") != null or params.get("cursor") != null) return error.BadRequest;
            const access = try api.access(a, actor, publication.document, publication.revision);
            const Edit = struct { node: []const u8, before: []const u8, text: []const u8, source_ordinal: u32 };
            var edit: ?Edit = null;
            if (params.get("node")) |raw| {
                const node = try parseId(raw);
                const base = try query.node(node);
                if (try edits.editable(base)) {
                    if (try query.sourceOrdinal(node, publication.original.?.digest)) |ordinal| {
                        edit = .{ .node = raw, .before = try a.dupe(u8, &std.fmt.bytesToHex(base.contentHash(), .lower)), .text = base.text, .source_ordinal = ordinal };
                    }
                }
            }
            return res.json(.{ .subject = &std.fmt.bytesToHex(access.subject, .lower), .reviewer = access.reviewer, .edit = edit, .requires_original = true }, .{});
        }
        const subject = try parseId(params.get("subject"));
        const after = if (params.get("cursor")) |cursor| try parseId(cursor) else null;
        const page = try api.pending(a, actor, publication.document, publication.revision, subject, after);
        const View = struct { preview: ?edits.Preview, id: []const u8, node: []const u8, reason: []const u8, record: []const u8, before: []const u8, source_ordinal: ?u32, submitted_ms: i64 };
        const views = try a.alloc(View, page.items.len);
        const ends = try a.alloc(u32, 4096);
        for (page.items, views) |p, *view| {
            const base = try p.checkedBase(&query, ends);
            const comparison = try edits.preview(base, try p.check(ends));
            const ordinal = try query.sourceOrdinal(p.node, publication.original.?.digest);
            const dst = try a.alloc(u8, base64.Encoder.calcSize(p.replacement.len));
            view.* = .{ .id = try a.dupe(u8, &std.fmt.bytesToHex(p.id, .lower)), .node = try a.dupe(u8, &std.fmt.bytesToHex(p.node, .lower)), .reason = p.reason, .record = base64.Encoder.encode(dst, p.replacement), .before = try a.dupe(u8, &std.fmt.bytesToHex(p.before, .lower)), .source_ordinal = ordinal, .preview = if (ordinal != null) comparison else null, .submitted_ms = p.submitted_ms };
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
        const node = try parseId(input.node);
        const replacement = if (input.text) |text| blk: {
            if (input.record != null) return error.BadRequest;
            break :blk try edits.replaceText(a, try query.node(node), text);
        } else blk: {
            const encoded = input.record orelse return error.BadRequest;
            const bytes = try a.alloc(u8, base64.Decoder.calcSizeForSlice(encoded) catch return error.BadRequest);
            base64.Decoder.decode(bytes, encoded) catch return error.BadRequest;
            break :blk bytes;
        };
        _ = q.schema.Record.parse(replacement, try a.alloc(u32, 4096)) catch return error.BadRequest;
        try api.submit(a, actor, .{ .id = id, .document = publication.document, .revision = publication.revision, .subject = try parseId(input.subject), .node = node, .before = before, .replacement = replacement, .reason = input.reason, .submitted_ms = std.time.milliTimestamp(), .author = actor }, &query);
    }
    res.status = 204;
}
