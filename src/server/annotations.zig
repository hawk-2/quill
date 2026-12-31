const std = @import("std");
const q = @import("quilldoc");
const httpz = @import("httpz");
const notes = @import("../collaboration/annotations.zig");
const Anchor = @import("../collaboration/anchors.zig").Anchor;
const parseId = @import("app.zig").parseId;
const Input = struct { node: []const u8, start: u32, end: u32, text: []const u8 = "" };
const View = struct { id: []const u8, mine: bool, text: []const u8, node: ?[]const u8, start: ?u32, end: ?u32, content_hash: ?[]const u8 };

pub fn serve(api: notes.Api, store: @import("../storage/artifacts.zig").Store, uid: []const u8, publication: @import("../catalog/publication.zig").Publication, req: *httpz.Request, res: *httpz.Response) !void {
    const a = req.arena;
    const params = try req.query();
    const scope = notes.Scope{ .document = publication.document, .revision = publication.revision, .member = q.hash(uid), .visibility = std.meta.stringToEnum(notes.Visibility, params.get("visibility") orelse "private") orelse return error.BadRequest, .class_id = if (params.get("class")) |id| try parseId(id) else null };
    const partition = try scope.partition();
    if (req.method == .DELETE) {
        _ = try api.perform(api.context, a, scope, .{ .remove = try parseId(req.param("annotation")) });
        res.status = 204;
        return;
    }
    var query = try @import("document.zig").open(a, store, publication);
    defer query.reader.deinit();
    if (req.method == .PUT) {
        const raw = req.body() orelse return error.BadRequest;
        if (raw.len > 16384) return error.BadRequest;
        const input = std.json.parseFromSliceLeaky(Input, a, raw, .{}) catch return error.BadRequest;
        const anchor = Anchor.capture(&query, try parseId(input.node), input.start, input.end) catch |err| switch (err) {
            error.UnresolvedReference => return error.BadRequest,
            else => return err,
        };
        const note = notes.Note{ .id = try parseId(req.param("annotation")), .author = scope.member, .partition = partition, .anchor = anchor, .text = input.text };
        try note.check(scope);
        _ = try api.perform(api.context, a, scope, .{ .put = note });
        res.status = 204;
        return;
    }
    const cursor = if (params.get("cursor")) |raw| try parseId(raw) else null;
    const items = try api.perform(api.context, a, scope, .{ .list = cursor });
    if (items.len > notes.page_size) return error.InvalidResponse;
    const views = try a.alloc(View, items.len);
    for (items, views) |item, *view| {
        try item.check(scope);
        const resolved = item.anchor.resolve(&query) catch |err| switch (err) {
            error.AmbiguousAnchor => null,
            else => return err,
        };
        view.* = .{ .id = try a.dupe(u8, &std.fmt.bytesToHex(item.id, .lower)), .mine = std.mem.eql(u8, &item.author, &scope.member), .text = item.text, .node = if (resolved) |r| try a.dupe(u8, &std.fmt.bytesToHex(r.node, .lower)) else null, .start = if (resolved) |r| r.start else null, .end = if (resolved) |r| r.end else null, .content_hash = if (resolved) |r| try a.dupe(u8, &std.fmt.bytesToHex(r.content, .lower)) else null };
    }
    try res.json(.{ .items = views, .next = if (views.len == notes.page_size) views[views.len - 1].id else null, .requires_original = publication.requiresOriginal() }, .{});
}
