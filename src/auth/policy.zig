//! Token verification and Hunter membership are independent decisions. Invoke
//! both per request so removing membership invalidates subsequent range reads.
const std = @import("std");

pub const Identity = struct {
    uid: []const u8,
    provider: enum { google, local, other },
    expires_at: i64,
    disabled: bool = false,
};

pub const Membership = struct {
    state: enum { pending, approved, suspended, revoked },
    expires_at: ?i64 = null,
    administrator: bool = false,
    operator: bool = false,
    moderator: bool = false,
};

pub const Principal = struct {
    uid: []const u8,
    membership: Membership,
};

pub const Authority = struct {
    local_only: bool = false,
    context: *anyopaque,
    verify: *const fn (*anyopaque, std.mem.Allocator, []const u8) anyerror!Identity,
    membership: *const fn (*anyopaque, std.mem.Allocator, []const u8) anyerror!?Membership,

    pub fn authenticate(self: Authority, a: std.mem.Allocator, authorization: ?[]const u8, now: i64) !Principal {
        const value = authorization orelse return error.Unauthorized;
        if (value.len <= 7 or value.len > 8192 or !std.ascii.eqlIgnoreCase(value[0..7], "Bearer ")) return error.Unauthorized;
        const token = value[7..];
        for (token) |b| if (b <= 32 or b >= 127 or b == ',') return error.Unauthorized;
        const identity = try self.verify(self.context, a, token);
        const provider: @FieldType(Identity, "provider") = if (self.local_only) .local else .google;
        if (identity.provider != provider or identity.disabled or identity.expires_at <= now or identity.uid.len == 0 or identity.uid.len > 128 or !std.unicode.utf8ValidateSlice(identity.uid)) return error.Unauthorized;
        const member = (try self.membership(self.context, a, identity.uid)) orelse return error.Forbidden;
        if (member.state != .approved or (member.expires_at != null and member.expires_at.? <= now)) return error.Forbidden;
        return .{ .uid = identity.uid, .membership = member };
    }
};
