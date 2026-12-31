//! Request-local responses and a shared pooled HTTPS client. Fixed service
//! origins prevent artifact metadata and model output from selecting hosts.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Service = enum {
    identity,
    firestore,
    tasks,
    storage,
    vertex,
    fn origin(self: Service) []const u8 {
        return switch (self) {
            .identity => "https://identitytoolkit.googleapis.com",
            .firestore => "https://firestore.googleapis.com",
            .tasks => "https://cloudtasks.googleapis.com",
            .storage => "https://storage.googleapis.com",
            .vertex => unreachable,
        };
    }
};
pub const Request = struct {
    service: Service,
    region: ?[]const u8 = null,
    method: std.http.Method,
    path: []const u8,
    body: ?[]const u8 = null,
    content_type: []const u8 = "application/json",
    range: ?[]const u8 = null,
    limit: usize,
};
pub const Reply = struct {
    status: u16,
    body: []const u8,
    range: ?[]const u8 = null,
    generation: ?[]const u8 = null,
};

pub const Transport = struct {
    context: *anyopaque,
    send: *const fn (*anyopaque, Allocator, Request) anyerror!Reply,
    pub fn call(self: Transport, a: Allocator, req: Request) !Reply {
        if (req.path.len == 0 or req.path[0] != '/' or req.path.len > 16384 or std.mem.indexOfAny(u8, req.path, "\r\n# ") != null) return error.InvalidPath;
        const reply = try self.send(self.context, a, req);
        if (reply.body.len > req.limit) return error.ResponseLimit;
        return reply;
    }
};

pub const Client = struct {
    http: *std.http.Client,
    credentials: *anyopaque,
    accessToken: *const fn (*anyopaque, Allocator) anyerror![]const u8,

    pub fn transport(self: *Client) Transport {
        return .{ .context = self, .send = send };
    }
    fn send(ctx: *anyopaque, a: Allocator, req: Request) !Reply {
        const self: *Client = @ptrCast(@alignCast(ctx));
        const origin = if (req.service == .vertex) try vertexOrigin(a, req.region orelse return error.InvalidRegion) else req.service.origin();
        const uri = try std.Uri.parse(try std.mem.concat(a, u8, &.{ origin, req.path }));
        var headers = std.http.Client.Request.Headers{ .accept_encoding = .{ .override = "identity" } };
        if (req.service != .identity) {
            const token = try self.accessToken(self.credentials, a);
            if (token.len == 0 or token.len > 16384 or std.mem.indexOfAny(u8, token, " \r\n") != null) return error.InvalidCredential;
            headers.authorization = .{ .override = try std.mem.concat(a, u8, &.{ "Bearer ", token }) };
        }
        if (req.body != null) headers.content_type = .{ .override = req.content_type };
        var extra: [1]std.http.Header = undefined;
        if (req.range) |range| extra[0] = .{ .name = "Range", .value = range };
        var r = try self.http.request(req.method, uri, .{ .headers = headers, .extra_headers = extra[0..@intFromBool(req.range != null)], .redirect_behavior = .unhandled });
        defer r.deinit();
        if (req.body) |bytes| {
            r.transfer_encoding = .{ .content_length = bytes.len };
            var body = try r.sendBodyUnflushed(&.{});
            try body.writer.writeAll(bytes);
            try body.end();
            try r.connection.?.flush();
        } else try r.sendBodiless();
        var response = try r.receiveHead(&.{});
        if (response.head.content_encoding != .identity) return error.UnexpectedEncoding;
        var reply = Reply{ .status = @intFromEnum(response.head.status), .body = "" };
        var it = response.head.iterateHeaders();
        while (it.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "content-range")) {
                if (reply.range != null) return error.InvalidResponse;
                reply.range = try a.dupe(u8, header.value);
            }
            if (std.ascii.eqlIgnoreCase(header.name, "x-goog-generation")) {
                if (reply.generation != null) return error.InvalidResponse;
                reply.generation = try a.dupe(u8, header.value);
            }
        }
        var buf: [8192]u8 = undefined;
        reply.body = try response.reader(&buf).allocRemaining(a, .limited(req.limit));
        return reply;
    }
};

/// Encode one URI segment, including slashes in GCS object names.
pub fn segment(a: Allocator, value: []const u8) ![]const u8 {
    if (value.len == 0 or value.len > 4096 or std.mem.eql(u8, value, ".") or std.mem.eql(u8, value, "..")) return error.InvalidPath;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const digits = "0123456789ABCDEF";
    for (value) |ch| {
        if (std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "-._~", ch) != null) try out.append(a, ch) else try out.appendSlice(a, &.{ '%', digits[ch >> 4], digits[ch & 15] });
    }
    return out.toOwnedSlice(a);
}

pub fn vertexOrigin(a: Allocator, region: []const u8) ![]const u8 {
    if (std.mem.eql(u8, region, "global")) return "https://aiplatform.googleapis.com";
    if (region.len < 2 or region.len > 63 or !std.ascii.isLower(region[0]) or !std.ascii.isDigit(region[region.len - 1])) return error.InvalidRegion;
    for (region) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return error.InvalidRegion;
    return std.fmt.allocPrint(a, "https://{s}-aiplatform.googleapis.com", .{region});
}
