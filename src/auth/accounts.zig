//! Only an administrator can link a confirmed Hunter member. There is no
//! automatic enrollment or identity assignment on the sign-in path.
const std = @import("std");
const q = @import("quilldoc");
const Allocator = std.mem.Allocator;

pub const Approval = struct { subject: []const u8, confirmed: bool };
pub const Revocation = struct { user_id: []const u8, reason: enum { membership_ended, account_compromised, moderation, approval_error } };
pub const Api = struct {
    context: *anyopaque,
    approve: *const fn (*anyopaque, Allocator, []const u8, Approval) anyerror![]const u8,
    revoke: *const fn (*anyopaque, Allocator, []const u8, Revocation) anyerror!void,
};

pub fn id(now_ms: i64) !q.Id {
    const timestamp = std.math.cast(u48, now_ms) orelse return error.InvalidTime;
    var bytes: q.Id = undefined;
    std.crypto.random.bytes(&bytes);
    std.mem.writeInt(u48, bytes[0..6], timestamp, .big);
    bytes[6] = (bytes[6] & 15) | 0x70;
    bytes[8] = (bytes[8] & 63) | 0x80;
    return bytes;
}
