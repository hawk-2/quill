//! Identity Platform validates the ID token online. Claims below are consumed
//! only after accounts:lookup accepts that exact token for this project.
const std = @import("std");
const google = @import("../storage/google.zig");
const policy = @import("policy.zig");

const Lookup = struct {
    users: []const struct {
        localId: []const u8,
        disabled: bool = false,
        validSince: ?[]const u8 = null,
    },
};
const Claims = struct {
    aud: []const u8,
    iss: []const u8,
    sub: []const u8,
    exp: i64,
    iat: i64,
    auth_time: i64,
    firebase: struct { sign_in_provider: []const u8 },
};

pub const IdentityPlatform = struct {
    project: []const u8,
    api_key: []const u8,
    transport: google.Transport,

    /// All returned strings borrow the supplied request arena.
    pub fn verify(self: IdentityPlatform, a: std.mem.Allocator, token: []const u8, now: i64) !policy.Identity {
        if (token.len == 0 or token.len > 8185) return error.Unauthorized;
        var parts = std.mem.splitScalar(u8, token, '.');
        if ((parts.next() orelse return error.Unauthorized).len == 0) return error.Unauthorized;
        const payload = parts.next() orelse return error.Unauthorized;
        if (payload.len == 0 or (parts.next() orelse return error.Unauthorized).len == 0 or parts.next() != null) return error.Unauthorized;
        const body = try std.json.Stringify.valueAlloc(a, .{ .idToken = token }, .{});
        const path = try std.fmt.allocPrint(a, "/v1/accounts:lookup?key={s}", .{try google.segment(a, self.api_key)});
        const reply = try self.transport.call(a, .{ .service = .identity, .method = .POST, .path = path, .body = body, .limit = 65536 });
        if (reply.status == 400 or reply.status == 401) return error.Unauthorized;
        if (reply.status != 200) return error.IdentityUnavailable;
        const lookup = try std.json.parseFromSliceLeaky(Lookup, a, reply.body, .{ .ignore_unknown_fields = true });
        if (lookup.users.len != 1 or lookup.users[0].disabled) return error.Unauthorized;
        const user = lookup.users[0];
        const decoder = std.base64.url_safe_no_pad.Decoder;
        const buf = try a.alloc(u8, decoder.calcSizeForSlice(payload) catch return error.Unauthorized);
        decoder.decode(buf, payload) catch return error.Unauthorized;
        const claims = std.json.parseFromSliceLeaky(Claims, a, buf, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.Unauthorized,
        };
        const issuer = try std.mem.concat(a, u8, &.{ "https://securetoken.google.com/", self.project });
        if (!std.mem.eql(u8, self.project, claims.aud) or !std.mem.eql(u8, issuer, claims.iss) or !std.mem.eql(u8, user.localId, claims.sub) or !std.mem.eql(u8, claims.firebase.sign_in_provider, "google.com")) return error.Unauthorized;
        if (claims.exp <= now or claims.iat > now or claims.auth_time > claims.iat or claims.auth_time <= 0) return error.Unauthorized;
        if (user.validSince) |since| if (claims.auth_time < try std.fmt.parseInt(i64, since, 10)) return error.Unauthorized;
        return .{ .uid = user.localId, .provider = .google, .expires_at = claims.exp };
    }
};
