const std = @import("std");
const q = @import("quilldoc");
const httpz = @import("httpz");
const notes = @import("../collaboration/annotations.zig");
const community = @import("../solutions/community.zig");
const parseId = @import("app.zig").parseId;
const View = struct {
    id: []const u8,
    mine: bool,
    created_ms: i64,
    body: community.Body,
    authorship: enum { community } = .community,
    automated: enum { not_run } = .not_run,
    human: []const u8,
    digest: []const u8,
    can_review: bool,
    can_moderate: bool,
    decision: ?community.Decision,
    reviewed_ms: ?i64,
};
pub fn serve(api: community.Api, store: @import("../storage/artifacts.zig").Store, uid: []const u8, publication: @import("../catalog/publication.zig").Publication, req: *httpz.Request, res: *httpz.Response) !void {
    const a = req.arena;
    const params = try req.query();
    const scope = notes.Scope{ .document = publication.document, .revision = publication.revision, .member = q.hash(uid), .visibility = std.meta.stringToEnum(notes.Visibility, params.get("visibility") orelse "private") orelse return error.BadRequest, .class_id = if (params.get("class")) |raw| try parseId(raw) else null };
    const problem = try parseId(req.param("problem"));
    var query = try @import("document.zig").open(a, store, publication);
    defer query.reader.deinit();
    const target = community.Target.resolve(&query, scope, problem, try a.alloc(@import("../solutions/request.zig").Reference, 128)) catch |err| switch (err) {
        error.ParentProblemRequired, error.InvalidFormat, error.UnresolvedReference => return error.BadRequest,
        else => return err,
    };
    if (req.method == .POST) {
        const raw = req.body() orelse return error.BadRequest;
        if (raw.len > 16384) return error.BadRequest;
        if (std.mem.endsWith(u8, req.url.path, "/vote")) {
            const data = std.json.parseFromSliceLeaky(struct { expected: []const u8 }, a, raw, .{}) catch return error.BadRequest;
            _ = try api.perform(api.context, a, target, .{ .vote = .{ .solution = try parseId(req.param("solution")), .expected = try expected(data.expected) } });
            res.status = 204;
            return;
        }
        if (std.mem.endsWith(u8, req.url.path, "/moderate")) {
            const InputCase = struct { report: []const u8, expected: []const u8, outcome: @FieldType(community.Moderation, "outcome"), reason: []const u8 };
            const data = std.json.parseFromSliceLeaky(InputCase, a, raw, .{}) catch return error.BadRequest;
            const input = community.Moderation{ .solution = try parseId(req.param("solution")), .report = try expected(data.report), .expected = try expected(data.expected), .outcome = data.outcome, .reason = data.reason };
            try input.check();
            _ = try api.perform(api.context, a, target, .{ .moderate = input });
            res.status = 204;
            return;
        }
        if (std.mem.endsWith(u8, req.url.path, "/report")) {
            const ReportInput = struct { expected: []const u8, category: @FieldType(community.Report, "category"), reason: []const u8 };
            const data = std.json.parseFromSliceLeaky(ReportInput, a, raw, .{}) catch return error.BadRequest;
            const report = community.Report{ .solution = try parseId(req.param("solution")), .expected = try expected(data.expected), .category = data.category, .reason = data.reason };
            try report.check();
            _ = try api.perform(api.context, a, target, .{ .report = report });
            res.status = 204;
            return;
        }
        const Input = struct { expected: []const u8, decision: community.Decision };
        const input = std.json.parseFromSliceLeaky(Input, a, raw, .{}) catch return error.BadRequest;
        const digest = try expected(input.expected);
        try input.decision.check();
        _ = try api.perform(api.context, a, target, .{ .review = .{ .solution = try parseId(req.param("solution")), .expected = digest, .decision = input.decision } });
        res.status = 204;
        return;
    }
    if (req.method == .PUT) {
        const raw = req.body() orelse return error.BadRequest;
        if (raw.len > 65536) return error.BadRequest;
        const body = std.json.parseFromSliceLeaky(community.Body, a, raw, .{}) catch return error.BadRequest;
        const item = try community.Revision.submit(target, try parseId(req.param("solution")), body, std.time.milliTimestamp());
        _ = try api.perform(api.context, a, target, .{ .put = item });
        res.status = 204;
        return;
    }
    if (std.mem.eql(u8, params.get("view") orelse "", "reports")) {
        const queue = api.queue orelse return error.Forbidden;
        const page = try queue(api.context, a, target, if (params.get("cursor")) |raw| try expected(raw) else null);
        const Case = struct { key: []const u8, solution: []const u8, digest: []const u8, submitted_ms: i64, category: []const u8, reason: []const u8, body: community.Body };
        const items = try a.alloc(Case, page.items.len);
        for (page.items, items) |row, *out| {
            out.* = .{ .key = try a.dupe(u8, &std.fmt.bytesToHex(row.key, .lower)), .solution = try a.dupe(u8, &std.fmt.bytesToHex(row.item.id, .lower)), .digest = try a.dupe(u8, &std.fmt.bytesToHex(row.issue.expected, .lower)), .submitted_ms = row.submitted_ms, .category = @tagName(row.issue.category), .reason = row.issue.reason, .body = row.item.body };
        }
        const next: ?[]const u8 = if (page.next) |id| try a.dupe(u8, &std.fmt.bytesToHex(id, .lower)) else null;
        return res.json(.{ .items = items, .next = next, .requires_original = publication.requiresOriginal() }, .{});
    }
    const cursor = if (params.get("cursor")) |raw| try parseId(raw) else null;
    const recommended = if (params.get("view")) |mode| blk: {
        if (!std.mem.eql(u8, mode, "recommended") or cursor != null or scope.visibility == .private) return error.BadRequest;
        break :blk true;
    } else false;
    const items = try api.perform(api.context, a, target, if (recommended) .recommended else .{ .list = cursor });
    if (items.len > community.page_size) return error.InvalidResponse;
    const views = try a.alloc(View, items.len);
    var shown: usize = 0;
    var last = cursor;
    for (items) |entry| {
        const item = entry.item;
        try item.check(target);
        if (!recommended) if (last) |id| if (std.mem.order(u8, &id, &item.id) != .lt) return error.InvalidResponse;
        last = item.id;
        if (entry.withdrawn) continue;
        const view = &views[shown];
        shown += 1;
        view.* = .{ .id = try a.dupe(u8, &std.fmt.bytesToHex(item.id, .lower)), .mine = std.mem.eql(u8, &scope.member, &item.author), .created_ms = item.created_ms, .body = item.body, .human = if (entry.review) |r| @tagName(r.decision.outcome) else "unreviewed", .digest = try a.dupe(u8, &std.fmt.bytesToHex(try item.digest(a), .lower)), .can_review = entry.can_review, .can_moderate = entry.can_moderate, .decision = if (entry.review) |r| r.decision else null, .reviewed_ms = if (entry.review) |r| r.reviewed_ms else null };
    }
    try res.json(.{ .items = views[0..shown], .next = if (!recommended and items.len == community.page_size) try a.dupe(u8, &std.fmt.bytesToHex(last.?, .lower)) else null, .requires_original = publication.requiresOriginal(), .problem_hash = &std.fmt.bytesToHex(target.problem.content, .lower) }, .{});
}

fn expected(raw: []const u8) !q.Hash {
    if (raw.len != 64) return error.BadRequest;
    var digest: q.Hash = undefined;
    _ = std.fmt.hexToBytes(&digest, raw) catch return error.BadRequest;
    return digest;
}
