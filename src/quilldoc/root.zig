const std = @import("std");

pub const Hash = [32]u8;
pub const Id = [16]u8;

pub fn hash(bytes: []const u8) Hash {
    var digest: Hash = undefined;
    std.crypto.hash.Blake3.hash(bytes, &digest, .{});
    return digest;
}
